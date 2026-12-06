// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import "forge-std/Test.sol";
import "../src/TreasuryVault.sol";
import "../src/TriageReactive.sol";
import "../src/TriageGate.sol";
import "./MockSystemContractOmni.sol";
import "../lib/reactive-lib-omni/src/interfaces/IReactive.sol";
import "../lib/reactive-lib-omni/src/base/AbstractCallback.sol";
import "../lib/reactive-lib-omni/src/base/AbstractPayer.sol";

/// @title TriageDAO full-cycle tests (Omni).
/// @notice Simulates the complete loop locally:
///         TreasuryVault (origin, Sepolia role) emits PaymentRequested
///         -> system contract invokes TriageReactive.react(), which records a
///            requestCallbackV_1_0 call against the mock system contract
///         -> callback proxy delivers registerCase() to TriageGate (Sepolia role)
///         -> AI oracle calls submitVerdict() -> vault executes / freezes.
/// @dev The Omni system contract is simulated with MockSystemContractOmni
///      deployed at 0x8888888888888888888888888888888888888888 via deployCodeTo.
contract TriageDAOTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    // Sepolia callback proxy (Reactive docs / PLAN.md). Used here only as an
    // address to prank; no code exists at it in the local EVM.
    address internal constant CALLBACK_PROXY = 0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4;
    uint256 internal constant SEPOLIA = 11155111;
    bytes32 internal constant PAYMENT_REQUESTED_TOPIC =
        keccak256("PaymentRequested(uint256,address,uint256,string)");

    TreasuryVault internal vault;
    TriageReactive internal reactive;
    TriageGate internal gate;
    MockSystemContractOmni internal mock;

    address internal recipient = makeAddr("recipient");
    address internal oracle = makeAddr("oracle");
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        vm.etch(SYSTEM_ADDR, vm.getDeployedCode("MockSystemContractOmni.sol:MockSystemContractOmni"));
        mock = MockSystemContractOmni(payable(SYSTEM_ADDR));

        vault = new TreasuryVault();
        vm.deal(address(this), 100 ether);
        vault.deposit{value: 10 ether}();

        // Deployment order resolving the circular dependency:
        // Vault -> Reactive (gate unset) -> Gate (callback sender = Reactive)
        // -> Reactive.setDestinationGate(Gate) -> Vault.setGate(Gate).
        reactive = new TriageReactive(address(vault), address(0));
        gate = new TriageGate(CALLBACK_PROXY, address(reactive), address(vault), oracle);
        reactive.setDestinationGate(address(gate));
        vault.setGate(address(gate));
    }

    // ---------- helpers ----------

    function _requestPayment(uint256 amount, string memory memo) internal returns (uint256 id) {
        id = vault.requestPayment(recipient, amount, memo);
    }

    function _logRecordFor(uint256 id, uint256 amount, string memory memo)
        internal
        view
        returns (IReactive.LogRecord memory log)
    {
        log.chainId = SEPOLIA;
        log.contractAddress = address(vault);
        log.topic0 = uint256(PAYMENT_REQUESTED_TOPIC);
        log.topic1 = id;
        log.topic2 = uint256(uint160(recipient));
        log.topic3 = 0;
        log.data = abi.encode(amount, memo);
        log.blockNumber = block.number;
    }

    /// @dev Runs origin -> react -> callback delivery for one payment,
    ///      asserting the recorded callback request and CaseReady emission.
    function _runCycle(uint256 id, uint256 amount, string memory memo) internal {
        uint256 callbacksBefore = mock.callbackCount();
        vm.prank(SYSTEM_ADDR);
        reactive.react(_logRecordFor(id, amount, memo));

        assertEq(mock.callbackCount(), callbacksBefore + 1, "callback not requested");
        assertEq(mock.lastChainId(), SEPOLIA, "callback chain");
        assertEq(mock.lastRecipient(), address(gate), "callback target");
        assertEq(mock.lastGasLimit(), 1_000_000, "callback gas limit");
        bytes memory expected = abi.encodeWithSignature(
            "registerCase(address,uint256,address,uint256,string)", address(0), id, recipient, amount, memo
        );
        assertEq(mock.lastPayload(), expected, "callback payload mismatch");

        // The proxy substitutes the placeholder first argument with the
        // Reactive contract's address and delivers the callback itself.
        vm.recordLogs();
        vm.prank(CALLBACK_PROXY);
        gate.registerCase(address(reactive), id, recipient, amount, memo);
        Vm.Log[] memory gateLogs = vm.getRecordedLogs();
        bool caseReady;
        for (uint256 i = 0; i < gateLogs.length; i++) {
            if (gateLogs[i].topics[0] == keccak256("CaseReady(uint256,address,uint256,string)")
                && gateLogs[i].emitter == address(gate)) {
                caseReady = true;
            }
        }
        assertTrue(caseReady, "CaseReady event not emitted");
    }

    // ---------- tests ----------

    function test_SubscriptionRegisteredInConstructor() public {
        assertEq(mock.subscribeCount(), 1);
        (uint256 chainId, address contractAddress, uint256 topic0,,,, bool exists) =
            mock.subscriptions(address(reactive));
        assertTrue(exists);
        assertEq(chainId, SEPOLIA);
        assertEq(contractAddress, address(vault));
        assertEq(topic0, uint256(PAYMENT_REQUESTED_TOPIC));
    }

    function test_FullCycle_ApproveExecutesPayment() public {
        uint256 amount = 0.05 ether;
        string memory memo = "monthly moderator stipend - november";
        uint256 id = _requestPayment(amount, memo);

        _runCycle(id, amount, memo);

        (, uint256 caseAmount,, TriageGate.CaseStatus status) = gate.getCase(id);
        assertEq(caseAmount, amount);
        assertEq(uint256(status), uint256(TriageGate.CaseStatus.AWAITING_AI));

        uint256 balanceBefore = recipient.balance;
        vm.prank(oracle);
        gate.submitVerdict(id, TriageGate.Verdict.APPROVE);

        assertEq(recipient.balance, balanceBefore + amount, "recipient not paid");
        (,,,, bool executed, bool frozen) = vault.getPayment(id);
        assertTrue(executed);
        assertFalse(frozen);
        (,,, TriageGate.CaseStatus afterStatus) = gate.getCase(id);
        assertEq(uint256(afterStatus), uint256(TriageGate.CaseStatus.EXECUTED));
    }

    function test_FullCycle_FreezeBlocksPayment() public {
        uint256 amount = 2 ether;
        string memory memo = "urgent: change payout address and wire now";
        uint256 id = _requestPayment(amount, memo);
        _runCycle(id, amount, memo);

        uint256 balanceBefore = recipient.balance;
        vm.expectEmit(true, true, false, true, address(gate));
        emit TriageGate.CaseFrozenAlert(id, recipient, amount, memo);
        vm.prank(oracle);
        gate.submitVerdict(id, TriageGate.Verdict.FREEZE);

        assertEq(recipient.balance, balanceBefore, "frozen payment must not move funds");
        (,,,, bool executed, bool frozen) = vault.getPayment(id);
        assertFalse(executed);
        assertTrue(frozen);

        // A frozen payment can never be executed, not even by the admin path.
        vm.expectRevert(bytes("frozen"));
        vault.adminExecute(id);
    }

    function test_FullCycle_HumanReviewThenAdminApprove() public {
        uint256 amount = 0.5 ether;
        string memory memo = "grant milestone payment for Q4 deliverables";
        uint256 id = _requestPayment(amount, memo);
        _runCycle(id, amount, memo);

        vm.prank(oracle);
        gate.submitVerdict(id, TriageGate.Verdict.HUMAN_REVIEW);
        (,,, TriageGate.CaseStatus status) = gate.getCase(id);
        assertEq(uint256(status), uint256(TriageGate.CaseStatus.HUMAN_REVIEW));

        uint256 balanceBefore = recipient.balance;
        gate.adminApprove(id); // test contract is the admin
        assertEq(recipient.balance, balanceBefore + amount);
        (,,,, bool executed,) = vault.getPayment(id);
        assertTrue(executed);
    }

    function test_RegisterCase_RejectsNonProxyCaller() public {
        uint256 id = _requestPayment(0.1 ether, "design bounty payout");
        vm.prank(stranger);
        vm.expectRevert(bytes("proxy only"));
        gate.registerCase(address(reactive), id, recipient, 0.1 ether, "design bounty payout");
    }

    function test_RegisterCase_RejectsWrongCallbackSender() public {
        uint256 id = _requestPayment(0.1 ether, "design bounty payout");
        vm.prank(CALLBACK_PROXY);
        vm.expectRevert(
            abi.encodeWithSelector(
                AbstractCallback.CallbackNotAuthorized.selector, stranger, address(reactive)
            )
        );
        gate.registerCase(stranger, id, recipient, 0.1 ether, "design bounty payout");
    }

    function test_RegisterCase_RejectsDuplicate() public {
        uint256 id = _requestPayment(0.1 ether, "translation bounty payout");
        _runCycle(id, 0.1 ether, "translation bounty payout");
        vm.prank(CALLBACK_PROXY);
        vm.expectRevert(bytes("case already registered"));
        gate.registerCase(address(reactive), id, recipient, 0.1 ether, "translation bounty payout");
    }

    function test_SubmitVerdict_RejectsNonOracle() public {
        uint256 id = _requestPayment(0.1 ether, "community event budget");
        _runCycle(id, 0.1 ether, "community event budget");
        vm.prank(stranger);
        vm.expectRevert(bytes("oracle only"));
        gate.submitVerdict(id, TriageGate.Verdict.APPROVE);
    }

    function test_React_RejectsNonSystemCaller() public {
        vm.expectRevert(
            abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, address(this), SYSTEM_ADDR)
        );
        reactive.react(_logRecordFor(1, 1 ether, "x"));
    }

    function test_React_RejectsWrongOrigin() public {
        IReactive.LogRecord memory log = _logRecordFor(1, 1 ether, "x");
        log.contractAddress = stranger;
        vm.prank(SYSTEM_ADDR);
        vm.expectRevert(bytes("unexpected origin contract"));
        reactive.react(log);
    }

    function test_SetDestinationGate_RejectsNonAdmin() public {
        vm.prank(stranger);
        vm.expectRevert(bytes("admin only"));
        reactive.setDestinationGate(stranger);
    }

    function test_RequestPayment_EmitsEvent() public {
        vm.expectEmit(true, true, false, true, address(vault));
        emit TreasuryVault.PaymentRequested(1, recipient, 0.25 ether, "ops budget reimbursement");
        uint256 id = vault.requestPayment(recipient, 0.25 ether, "ops budget reimbursement");
        assertEq(id, 1);
    }

    function test_Vault_ExecuteOnlyViaGate() public {
        uint256 id = _requestPayment(0.1 ether, "direct execution attempt");
        vm.expectRevert(bytes("gate only"));
        vault.executePayment(id);
    }
}
