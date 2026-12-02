// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @title PoisonGuard reactive contract (runs on Reactive Network)
/// @notice Watches every ERC-20 Transfer into and out of one wallet on an origin chain.
///  - Outgoing transfers with value > 0 teach it who you really pay (trusted contacts).
///  - A transfer from, or a zero-value "transfer" to, an address that looks like a trusted
///    contact (same first and last hex characters, different address) is address poisoning:
///    it asks the wallet's SafeSend vault on the destination chain to block that address.
contract PoisonGuardReactive is AbstractReactive {
    uint256 internal constant TRANSFER_TOPIC_0 =
        0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef;
    // ContactAdded(address indexed contact), emitted by SafeSend when the owner adds a contact by hand
    uint256 internal constant CONTACT_ADDED_TOPIC_0 = uint256(keccak256("ContactAdded(address)"));
    uint64 internal constant CALLBACK_GAS_LIMIT = 1_000_000;
    uint256 public constant MAX_CONTACTS = 64;

    enum Reason { None, LookalikeSender, ZeroValueSpoof, LookalikePayment }

    address public immutable owner;
    uint256 public originChainId;
    address public wallet;      // the watched wallet (the SafeSend vault)
    address public guard;       // where flags are delivered (the SafeSend vault)
    uint8 public prefixChars;   // hex characters compared at the start (after 0x)
    uint8 public suffixChars;   // hex characters compared at the end

    address[] public contacts;
    mapping(address => bool) public trusted;
    mapping(address => bool) public flagged;

    event ContactLearned(address indexed contact, bytes32 indexed originTx);
    event PoisonDetected(address indexed suspect, address indexed lookalikeOf, Reason reason, bytes32 indexed originTx);

    error NotOwner();
    error AlreadyConfigured();

    constructor() payable {
        owner = msg.sender;
    }

    /// @notice Point the guard at a wallet and start watching. Subscribes to transfers out of
    /// and into the wallet on any token contract, and to ContactAdded events from the wallet.
    function configure(uint256 originChainId_, address wallet_, address guard_, uint8 prefixChars_, uint8 suffixChars_)
        external
    {
        if (msg.sender != owner) revert NotOwner();
        if (wallet != address(0)) revert AlreadyConfigured();
        require(prefixChars_ + suffixChars_ >= 4 && prefixChars_ + suffixChars_ <= 20, "chars");
        originChainId = originChainId_;
        wallet = wallet_;
        guard = guard_;
        prefixChars = prefixChars_;
        suffixChars = suffixChars_;
        uint256 w = uint256(uint160(wallet_));
        // any token: Transfer(from = wallet)
        SYSTEM.subscribe(originChainId_, address(0), TRANSFER_TOPIC_0, w, REACTIVE_IGNORE, REACTIVE_IGNORE);
        // any token: Transfer(to = wallet)
        SYSTEM.subscribe(originChainId_, address(0), TRANSFER_TOPIC_0, REACTIVE_IGNORE, w, REACTIVE_IGNORE);
        // contacts the owner adds by hand on the vault
        SYSTEM.subscribe(originChainId_, wallet_, CONTACT_ADDED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    /// @notice Settles outstanding fees from this contract's balance (anyone may top it up).
    function coverDebt() external {
        _coverDebt();
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        if (log_.chainId != originChainId) return;
        bytes32 txh = bytes32(log_.txHash);

        if (log_.topic0 == CONTACT_ADDED_TOPIC_0 && log_.contractAddress == wallet) {
            _learn(address(uint160(log_.topic1)), txh);
            return;
        }
        if (log_.topic0 != TRANSFER_TOPIC_0 || log_.opCode != 3) return; // ERC-721 has 4 topics
        address from = address(uint160(log_.topic1));
        address to = address(uint160(log_.topic2));
        uint256 value = log_.data.length >= 32 ? abi.decode(log_.data, (uint256)) : 0;

        if (from == wallet) {
            if (to == wallet || flagged[to]) return;
            address original = lookalikeOf(to);
            if (value == 0) {
                // you never send zero; someone forged an outgoing entry in your history
                if (original != address(0)) _flag(to, original, Reason.ZeroValueSpoof, txh);
            } else if (original != address(0)) {
                // a real payment to a lookalike: flag it so it can't happen twice
                _flag(to, original, Reason.LookalikePayment, txh);
            } else {
                _learn(to, txh);
            }
        } else if (to == wallet) {
            if (trusted[from] || flagged[from]) return;
            address original = lookalikeOf(from);
            if (original != address(0)) _flag(from, original, Reason.LookalikeSender, txh);
        }
    }

    /// @notice The trusted contact that `a` imitates, or address(0).
    function lookalikeOf(address a) public view returns (address) {
        uint256 n = contacts.length;
        for (uint256 i = 0; i < n; i++) {
            address c = contacts[i];
            if (c != a && _sameEnds(c, a)) return c;
        }
        return address(0);
    }

    function contactCount() external view returns (uint256) {
        return contacts.length;
    }

    function _sameEnds(address x, address y) internal view returns (bool) {
        uint160 a = uint160(x);
        uint160 b = uint160(y);
        uint256 sb = 4 * uint256(suffixChars);
        uint256 pb = 4 * uint256(prefixChars);
        if (sb > 0 && (a & uint160((1 << sb) - 1)) != (b & uint160((1 << sb) - 1))) return false;
        if (pb > 0 && (a >> (160 - pb)) != (b >> (160 - pb))) return false;
        return true;
    }

    function _learn(address c, bytes32 txh) internal {
        if (c == address(0) || trusted[c] || flagged[c] || contacts.length >= MAX_CONTACTS) return;
        trusted[c] = true;
        contacts.push(c);
        emit ContactLearned(c, txh);
    }

    function _flag(address suspect, address original, Reason reason, bytes32 txh) internal {
        flagged[suspect] = true;
        emit PoisonDetected(suspect, original, reason, txh);
        bytes memory payload = abi.encodeWithSignature(
            "flag(address,address,address,uint8,bytes32)", address(0), suspect, original, uint8(reason), txh
        );
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: originChainId,
                recipient: guard,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
    }
}
