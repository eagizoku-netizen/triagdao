// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import "../lib/reactive-lib-omni/src/base/AbstractCallback.sol";
import "../lib/reactive-lib-omni/src/interfaces/IPayable.sol";
import "./TreasuryVault.sol";

/// @title TriageGate — destination contract on Ethereum Sepolia (Omni).
/// @notice Receives Reactive callbacks registering payment cases as AWAITING_AI,
///         emits `CaseReady` for the off-chain AI agent, accepts the agent's
///         verdict via `submitVerdict`, and drives execution / freezing on the
///         TreasuryVault.
/// @dev Callback authentication follows the Omni AbstractCallback: the caller
///      must be the Sepolia callback proxy (the service provider registered in
///      AbstractPayer) and the first payload argument — substituted by the
///      proxy with the Reactive contract's address — must match the authorized
///      callback sender (`onlyCallbackSender`).
contract TriageGate is AbstractCallback {
    enum CaseStatus {
        NONE,
        AWAITING_AI,
        EXECUTED,
        FROZEN,
        HUMAN_REVIEW
    }

    enum Verdict {
        APPROVE,
        FREEZE,
        HUMAN_REVIEW
    }

    struct Case {
        uint256 id;
        address recipient;
        uint256 amount;
        string memo;
        CaseStatus status;
    }

    TreasuryVault public immutable vault;
    address public admin;
    address public oracle; // the off-chain AI agent's EOA

    mapping(uint256 => Case) public cases;

    event CaseReady(uint256 indexed id, address indexed recipient, uint256 amount, string memo);
    event VerdictSubmitted(uint256 indexed id, Verdict verdict);
    event CaseFrozenAlert(uint256 indexed id, address indexed recipient, uint256 amount, string memo);
    event CaseExecuted(uint256 indexed id, address indexed recipient, uint256 amount);
    event HumanReviewRequested(uint256 indexed id, address indexed recipient, uint256 amount, string memo);
    event OracleSet(address indexed oracle);

    modifier onlyAdmin() {
        require(msg.sender == admin, "admin only");
        _;
    }

    modifier onlyOracle() {
        require(msg.sender == oracle, "oracle only");
        _;
    }

    /// @param _callbackProxy Sepolia callback proxy:
    ///        0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4 (per Reactive docs, see PLAN.md)
    /// @param _callbackSender Address of the TriageReactive contract on Lasna
    ///        allowed to send callbacks to this contract.
    /// @param _vault TreasuryVault address on Sepolia.
    /// @param _oracle EOA of the off-chain AI agent allowed to submit verdicts.
    constructor(address _callbackProxy, address _callbackSender, address _vault, address _oracle)
        AbstractCallback(IPayable(payable(_callbackProxy)), _callbackSender)
    {
        require(_vault != address(0), "zero vault");
        require(_oracle != address(0), "zero oracle");
        vault = TreasuryVault(payable(_vault));
        admin = msg.sender;
        oracle = _oracle;
    }

    function setOracle(address _oracle) external onlyAdmin {
        require(_oracle != address(0), "zero oracle");
        oracle = _oracle;
        emit OracleSet(_oracle);
    }

    /// @notice Callback entry point invoked by the Sepolia callback proxy.
    /// @dev The first argument is the Reactive contract's address, substituted
    ///      by the proxy into the payload the Reactive contract created.
    ///      Registers the case as AWAITING_AI and emits CaseReady for the AI agent.
    function registerCase(address _callbackSender, uint256 id, address recipient, uint256 amount, string calldata memo)
        external
        onlyCallbackSender(_callbackSender)
    {
        require(msg.sender == address(_SERVICE_PROVIDER), "proxy only");
        require(cases[id].status == CaseStatus.NONE, "case already registered");
        cases[id] = Case({id: id, recipient: recipient, amount: amount, memo: memo, status: CaseStatus.AWAITING_AI});
        emit CaseReady(id, recipient, amount, memo);
    }

    /// @notice Receives the AI agent's verdict and acts on it.
    /// @dev APPROVE executes the payment through the vault, FREEZE freezes it and
    ///      emits an alert, HUMAN_REVIEW parks the case for a manual admin decision.
    function submitVerdict(uint256 id, Verdict verdict) external onlyOracle {
        Case storage c = cases[id];
        require(c.status == CaseStatus.AWAITING_AI, "case not awaiting verdict");
        emit VerdictSubmitted(id, verdict);
        if (verdict == Verdict.APPROVE) {
            c.status = CaseStatus.EXECUTED;
            vault.executePayment(id);
            emit CaseExecuted(id, c.recipient, c.amount);
        } else if (verdict == Verdict.FREEZE) {
            c.status = CaseStatus.FROZEN;
            vault.freezePayment(id);
            emit CaseFrozenAlert(id, c.recipient, c.amount, c.memo);
        } else {
            c.status = CaseStatus.HUMAN_REVIEW;
            emit HumanReviewRequested(id, c.recipient, c.amount, c.memo);
        }
    }

    /// @notice Human-review path: after manual review, the admin approves execution.
    function adminApprove(uint256 id) external onlyAdmin {
        Case storage c = cases[id];
        require(c.status == CaseStatus.HUMAN_REVIEW, "case not in human review");
        c.status = CaseStatus.EXECUTED;
        vault.executePayment(id);
        emit CaseExecuted(id, c.recipient, c.amount);
    }

    /// @notice Human-review path: after manual review, the admin freezes the case.
    function adminFreeze(uint256 id) external onlyAdmin {
        Case storage c = cases[id];
        require(c.status == CaseStatus.HUMAN_REVIEW, "case not in human review");
        c.status = CaseStatus.FROZEN;
        vault.freezePayment(id);
        emit CaseFrozenAlert(id, c.recipient, c.amount, c.memo);
    }

    function getCase(uint256 id)
        external
        view
        returns (address recipient, uint256 amount, string memory memo, CaseStatus status)
    {
        Case storage c = cases[id];
        return (c.recipient, c.amount, c.memo, c.status);
    }
}
