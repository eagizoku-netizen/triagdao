// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title TreasuryVault — origin contract on Ethereum Sepolia.
/// @notice Accepts DAO treasury payment proposals, holds testnet ETH, and emits
///         `PaymentRequested`, which the Reactive contract on Lasna subscribes to.
/// @dev Execution is only possible through the TriageGate (set once via `setGate`),
///      or by the admin for the human-review path.
contract TreasuryVault {
    struct Payment {
        address requester;
        address recipient;
        uint256 amount;
        string memo;
        bool executed;
        bool frozen;
    }

    address public admin;
    address public gate;
    uint256 public nextId = 1;

    mapping(uint256 => Payment) public payments;

    event PaymentRequested(uint256 indexed id, address indexed recipient, uint256 amount, string memo);
    event PaymentExecuted(uint256 indexed id, address indexed recipient, uint256 amount);
    event PaymentFrozen(uint256 indexed id);
    event GateSet(address indexed gate);
    event Deposited(address indexed from, uint256 amount);

    modifier onlyAdmin() {
        require(msg.sender == admin, "admin only");
        _;
    }

    modifier onlyGate() {
        require(msg.sender == gate, "gate only");
        _;
    }

    constructor() {
        admin = msg.sender;
    }

    receive() external payable {
        emit Deposited(msg.sender, msg.value);
    }

    function deposit() external payable {
        emit Deposited(msg.sender, msg.value);
    }

    /// @notice Sets the TriageGate allowed to execute / freeze payments. One-time by design.
    function setGate(address _gate) external onlyAdmin {
        require(gate == address(0), "gate already set");
        require(_gate != address(0), "zero gate");
        gate = _gate;
        emit GateSet(_gate);
    }

    /// @notice Registers a payment proposal and emits the origin event.
    /// @return id The sequential payment id (also the topic_1 of the emitted event).
    function requestPayment(address recipient, uint256 amount, string calldata memo) external returns (uint256 id) {
        require(recipient != address(0), "zero recipient");
        require(amount > 0, "zero amount");
        require(address(this).balance >= amount, "insufficient treasury balance");
        id = nextId++;
        payments[id] = Payment({
            requester: msg.sender,
            recipient: recipient,
            amount: amount,
            memo: memo,
            executed: false,
            frozen: false
        });
        emit PaymentRequested(id, recipient, amount, memo);
    }

    /// @notice Executes a payment. Called by the TriageGate after an approving verdict.
    function executePayment(uint256 id) external onlyGate {
        Payment storage p = payments[id];
        require(p.recipient != address(0), "unknown payment");
        require(!p.executed, "already executed");
        require(!p.frozen, "frozen");
        p.executed = true;
        (bool ok,) = payable(p.recipient).call{value: p.amount}("");
        require(ok, "transfer failed");
        emit PaymentExecuted(id, p.recipient, p.amount);
    }

    /// @notice Freezes a payment so it can never be executed. Called by the TriageGate.
    function freezePayment(uint256 id) external onlyGate {
        Payment storage p = payments[id];
        require(p.recipient != address(0), "unknown payment");
        require(!p.executed, "already executed");
        p.frozen = true;
        emit PaymentFrozen(id);
    }

    /// @notice Human-review path: the admin executes a payment manually after review.
    /// @dev Bypasses the gate but never a freeze.
    function adminExecute(uint256 id) external onlyAdmin {
        Payment storage p = payments[id];
        require(p.recipient != address(0), "unknown payment");
        require(!p.executed, "already executed");
        require(!p.frozen, "frozen");
        p.executed = true;
        (bool ok,) = payable(p.recipient).call{value: p.amount}("");
        require(ok, "transfer failed");
        emit PaymentExecuted(id, p.recipient, p.amount);
    }

    function getPayment(uint256 id)
        external
        view
        returns (address requester, address recipient, uint256 amount, string memory memo, bool executed, bool frozen)
    {
        Payment storage p = payments[id];
        return (p.requester, p.recipient, p.amount, p.memo, p.executed, p.frozen);
    }
}
