// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import "../lib/reactive-lib-omni/src/interfaces/ISystemContract.sol";

/// @title MockSystemContractOmni — local stand-in for the Omni system contract.
/// @notice Deployed in tests at the Omni system contract address
///         (0x8888888888888888888888888888888888888888) via `vm.etch`,
///         so TriageReactive's constructor subscription and its
///         `requestCallbackV_1_0` calls land on this mock, and tests can invoke
///         `react()` with the system contract as the pranked caller.
/// @dev Records subscriptions and the most recent callback request so tests
///      can assert exactly what the Reactive contract asked the network to do.
contract MockSystemContractOmni {
    struct Subscription {
        uint256 chainId;
        address contractAddress;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
        bool exists;
    }

    mapping(address => Subscription) public subscriptions;
    uint256 public subscribeCount;

    uint256 public callbackCount;
    uint256 public lastChainId;
    address public lastRecipient;
    uint64 public lastGasLimit;
    bytes public lastPayload;

    function subscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external {
        subscriptions[msg.sender] = Subscription({
            chainId: chainId_,
            contractAddress: contract_,
            topic0: topic0_,
            topic1: topic1_,
            topic2: topic2_,
            topic3: topic3_,
            exists: true
        });
        subscribeCount++;
    }

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {
        delete subscriptions[msg.sender];
    }

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_) external {
        callbackCount++;
        lastChainId = config_.chainId;
        lastRecipient = config_.recipient;
        lastGasLimit = config_.gasLimit;
        lastPayload = config_.payload;
    }

    function requestCallback(ISystemContract.CallbackVersion, bytes memory) external {}

    receive() external payable {}
}
