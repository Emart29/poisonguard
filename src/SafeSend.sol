// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";

interface IERC20 {
    function transfer(address to, uint256 value) external returns (bool);
}

/// @title SafeSend vault (runs on the origin chain, e.g. Base Sepolia)
/// @notice A wallet vault that refuses to pay any address PoisonGuard has flagged as a
/// lookalike of one of your real contacts. Flags arrive only as Reactive Network callbacks
/// from the one PoisonGuard reactive contract this vault trusts.
contract SafeSend is AbstractCallback {
    address public immutable owner;

    struct Flag {
        address lookalikeOf;
        uint8 reason; // 1 lookalike sender, 2 zero-value spoof, 3 payment to a lookalike
        uint64 flaggedAt;
        bytes32 originTx;
    }

    mapping(address => Flag) public flags;
    address[] public flaggedList;

    event ContactAdded(address indexed contact);
    event Flagged(address indexed suspect, address indexed lookalikeOf, uint8 reason, bytes32 originTx);
    event Unflagged(address indexed suspect);
    event Paid(address indexed token, address indexed to, uint256 amount);

    error NotOwner();
    error PoisonedAddress(address suspect, address lookalikeOf);

    constructor(IPayable callbackProxy_, address poisonGuard_) payable AbstractCallback(callbackProxy_, poisonGuard_) {
        owner = msg.sender;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    /// @notice Pay from the vault. Reverts if `to` is flagged as a poisoned lookalike.
    function pay(address token, address to, uint256 amount) external onlyOwner {
        Flag memory f = flags[to];
        if (f.reason != 0) revert PoisonedAddress(to, f.lookalikeOf);
        require(IERC20(token).transfer(to, amount), "transfer failed");
        emit Paid(token, to, amount);
    }

    /// @notice Tell PoisonGuard about a contact you have not paid from this vault yet.
    function addContact(address contact) external onlyOwner {
        emit ContactAdded(contact);
    }

    /// @notice Owner override, e.g. if a flag was a false positive.
    function unflag(address suspect) external onlyOwner {
        delete flags[suspect];
        emit Unflagged(suspect);
    }

    /// @notice Reactive Network callback: block `suspect`.
    /// The proxy writes the requesting reactive contract into the first argument.
    function flag(address reactive_, address suspect, address lookalikeOf, uint8 reason, bytes32 originTx)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        if (flags[suspect].reason == 0) flaggedList.push(suspect);
        flags[suspect] = Flag(lookalikeOf, reason, uint64(block.timestamp), originTx);
        emit Flagged(suspect, lookalikeOf, reason, originTx);
    }

    function isFlagged(address a) external view returns (bool) {
        return flags[a].reason != 0;
    }

    function flaggedCount() external view returns (uint256) {
        return flaggedList.length;
    }

    /// @notice Settles outstanding callback fees from this contract's balance.
    function coverDebt() external {
        _coverDebt();
    }
}
