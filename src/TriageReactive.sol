// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import "../lib/reactive-lib-omni/src/base/AbstractReactive.sol";
import "../lib/reactive-lib-omni/src/interfaces/IReactive.sol";
import "../lib/reactive-lib-omni/src/interfaces/ISystemContract.sol";

/// @title TriageReactive — Reactive contract on Lasna Testnet (Omni).
/// @notice Subscribes to `PaymentRequested` events emitted by TreasuryVault on
///         Ethereum Sepolia. On each event it requests a callback to TriageGate
///         on Sepolia via the Omni system contract
///         (`SYSTEM.requestCallbackV_1_0`), carrying a
///         `registerCase(address,uint256,address,uint256,string)` payload whose
///         first argument is a placeholder the callback proxy replaces with
///         this contract's address for authentication at the destination.
/// @dev Omni style (reactive-lib-omni): the subscription is created in the
///      constructor via `SYSTEM.subscribe(...)` and `react()` is guarded by
///      `onlySystem`. The destination gate is settable by the admin after
///      deployment to break the deployment-order circular dependency
///      (TriageGate needs this contract's address as its callback sender).
contract TriageReactive is AbstractReactive {
    uint256 public constant ORIGIN_CHAIN_ID = 11155111; // Ethereum Sepolia
    uint256 public constant DESTINATION_CHAIN_ID = 11155111; // Ethereum Sepolia
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000; // > 100,000 minimum required by the network

    address public immutable originVault;
    address public admin;
    address public destinationGate;

    event CaseForwarded(uint256 indexed id, address indexed recipient, uint256 amount);
    event DestinationGateSet(address indexed gate);

    constructor(address _originVault, address _destinationGate) payable {
        require(_originVault != address(0), "zero vault");
        originVault = _originVault;
        destinationGate = _destinationGate;
        admin = msg.sender;
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            _originVault,
            uint256(keccak256("PaymentRequested(uint256,address,uint256,string)")),
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @notice Sets (or updates) the destination TriageGate. Admin only.
    /// @dev Exists so deployment can proceed in the order Vault -> Reactive ->
    ///      Gate -> setDestinationGate, resolving the circular dependency
    ///      between this contract and TriageGate.
    function setDestinationGate(address _gate) external {
        require(msg.sender == admin, "admin only");
        require(_gate != address(0), "zero gate");
        destinationGate = _gate;
        emit DestinationGateSet(_gate);
    }

    /// @notice Entry point invoked by the Reactive Network's system contract
    ///         with each matching log.
    /// @dev Decodes the PaymentRequested payload (id and recipient are indexed
    ///      topics; amount and memo are data) and requests the callback to
    ///      TriageGate on Sepolia through the system contract.
    function react(LogRecord calldata log) external override onlySystem {
        require(log.contractAddress == originVault, "unexpected origin contract");
        require(
            log.topic0 == uint256(keccak256("PaymentRequested(uint256,address,uint256,string)")),
            "unexpected topic0"
        );
        require(destinationGate != address(0), "gate not set");
        uint256 id = log.topic1;
        address recipient = address(uint160(log.topic2));
        (uint256 amount, string memory memo) = abi.decode(log.data, (uint256, string));

        bytes memory payload = abi.encodeWithSignature(
            "registerCase(address,uint256,address,uint256,string)",
            address(0), // placeholder, replaced by the callback proxy with this contract's address
            id,
            recipient,
            amount,
            memo
        );
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: DESTINATION_CHAIN_ID,
                recipient: destinationGate,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
        emit CaseForwarded(id, recipient, amount);
    }
}
