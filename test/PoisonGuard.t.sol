// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { PoisonGuardReactive } from "../src/PoisonGuardReactive.sol";
import { SafeSend } from "../src/SafeSend.sol";
import { TestUSD } from "../src/TestUSD.sol";

/// Stands in for the Reactive system contract (0x8888...) and the destination callback
/// proxy: it records subscriptions and callback requests so the test can deliver them.
contract MockNetwork {
    struct Sub { uint256 chainId; address c; uint256 t0; uint256 t1; uint256 t2; uint256 t3; }
    Sub[] public subs;
    ISystemContract.CallbackConfiguration_V_1_0[] internal cbs;

    function subscribe(uint256 chainId, address c, uint256 t0, uint256 t1, uint256 t2, uint256 t3) external {
        subs.push(Sub(chainId, c, t0, t1, t2, t3));
    }
    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {}
    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory c) external {
        cbs.push(c);
    }
    function subCount() external view returns (uint256) { return subs.length; }
    function cbCount() external view returns (uint256) { return cbs.length; }
    function cb(uint256 i) external view returns (ISystemContract.CallbackConfiguration_V_1_0 memory) { return cbs[i]; }
    function debt(address) external pure returns (uint256) { return 0; }
    receive() external payable {}
}

contract PoisonGuardTest is Test {
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    uint256 constant CHAIN = 84532;
    uint256 constant TRANSFER = 0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef;

    MockNetwork net;
    MockNetwork proxy;
    PoisonGuardReactive guard;
    SafeSend vault;
    TestUSD usd;

    address friend = 0x49861FA05Eb05aa331140DbC1d6f50C5DFa5E5EE;
    // same first 4 and last 4 hex characters as friend
    address attacker = 0x4986AAaaAAaaaaaaAaaaaAAaAAAaAAaaAAAAE5eE;
    address stranger = address(0xBEEF);

    function setUp() public {
        vm.etch(SYSTEM, address(new MockNetwork()).code);
        net = MockNetwork(payable(SYSTEM));
        proxy = new MockNetwork();
        guard = new PoisonGuardReactive();
        vault = new SafeSend(IPayable(payable(address(proxy))), address(guard));
        guard.configure(CHAIN, address(vault), address(vault), 4, 4);
        usd = new TestUSD();
        usd.mint(address(vault), 1_000e6);
    }

    // ---- helpers: replay origin-chain logs into react() and deliver callbacks ----

    function _transferLog(address from, address to, uint256 value) internal view returns (IReactive.LogRecord memory r) {
        r.chainId = CHAIN;
        r.contractAddress = address(usd);
        r.topic0 = TRANSFER;
        r.topic1 = uint256(uint160(from));
        r.topic2 = uint256(uint160(to));
        r.data = abi.encode(value);
        r.opCode = 3;
        r.txHash = uint256(keccak256(abi.encode(from, to, value)));
    }

    function _react(IReactive.LogRecord memory r) internal {
        vm.prank(SYSTEM);
        guard.react(r);
    }

    function _deliver(uint256 i) internal {
        ISystemContract.CallbackConfiguration_V_1_0 memory c = net.cb(i);
        assertEq(c.chainId, CHAIN);
        assertEq(c.recipient, address(vault));
        // the proxy overwrites the first argument with the requesting reactive contract
        bytes memory p = c.payload;
        address g = address(guard);
        assembly { mstore(add(p, 36), g) }
        vm.prank(address(proxy));
        uint256 before = gasleft();
        (bool ok, bytes memory err) = address(vault).call(p);
        uint256 used = before - gasleft();
        assertTrue(ok, string(err));
        // Reactive's relayer forwarded only ~51k gas to the callback on Sepolia.
        assertLt(used, 45_000, "flag() must fit in the gas the relayer forwards");
    }

    // ---- tests ----

    function test_subscribesToTransfersBothWaysAndContacts() public view {
        assertEq(net.subCount(), 3);
    }

    function test_learnsContactsFromRealPayments() public {
        vm.prank(address(this));
        vault.pay(address(usd), friend, 100e6);
        _react(_transferLog(address(vault), friend, 100e6));
        assertTrue(guard.trusted(friend));
        assertEq(guard.contactCount(), 1);
        assertEq(net.cbCount(), 0);
    }

    function test_flagsLookalikeDustAndVaultBlocksPayment() public {
        _react(_transferLog(address(vault), friend, 100e6)); // you paid your friend
        _react(_transferLog(attacker, address(vault), 0));   // poisoner sends you dust
        assertTrue(guard.flagged(attacker));
        assertEq(net.cbCount(), 1);
        _deliver(0);
        assertTrue(vault.isFlagged(attacker));
        (address of_, uint8 reason,) = vault.flags(attacker);
        assertEq(of_, friend);
        assertEq(reason, 1);
        vm.expectRevert(abi.encodeWithSelector(SafeSend.PoisonedAddress.selector, attacker, friend));
        vault.pay(address(usd), attacker, 100e6);
        vault.pay(address(usd), friend, 1e6); // the real friend still works
    }

    function test_flagsZeroValueTransferFromSpoof() public {
        _react(_transferLog(address(vault), friend, 100e6));
        // attacker calls usd.transferFrom(vault, attacker, 0): needs no allowance, shows as "you sent"
        vm.prank(attacker);
        usd.transferFrom(address(vault), attacker, 0);
        _react(_transferLog(address(vault), attacker, 0));
        assertTrue(guard.flagged(attacker));
        _deliver(0);
        (, uint8 reason,) = vault.flags(attacker);
        assertEq(reason, 2);
    }

    function test_ignoresStrangersAndRealContacts() public {
        _react(_transferLog(address(vault), friend, 100e6));
        _react(_transferLog(stranger, address(vault), 5e6));   // unrelated sender
        _react(_transferLog(friend, address(vault), 5e6));     // the real friend
        assertEq(net.cbCount(), 0);
        assertFalse(guard.flagged(stranger));
    }

    function test_onlySystemCanReact() public {
        IReactive.LogRecord memory r = _transferLog(attacker, address(vault), 0);
        vm.expectRevert();
        guard.react(r);
    }

    function test_onlyProxyAndGuardCanFlag() public {
        vm.expectRevert(); // not the proxy
        vault.flag(address(guard), attacker, friend, 1, bytes32(0));
        vm.prank(address(proxy));
        vm.expectRevert(); // through the proxy but from a different reactive contract
        vault.flag(address(0xBAD), attacker, friend, 1, bytes32(0));
    }

    function test_manualContactAndUnflag() public {
        IReactive.LogRecord memory r;
        r.chainId = CHAIN;
        r.contractAddress = address(vault);
        r.topic0 = uint256(keccak256("ContactAdded(address)"));
        r.topic1 = uint256(uint160(friend));
        r.opCode = 2;
        _react(r);
        assertTrue(guard.trusted(friend));
        _react(_transferLog(attacker, address(vault), 1));
        _deliver(0);
        vault.unflag(attacker);
        assertFalse(vault.isFlagged(attacker));
    }

    function test_lookalikeMatchingRules() public view {
        assertEq(guard.lookalikeOf(attacker), address(0)); // no contacts yet
    }

    function testFuzz_differentEndsNeverMatch(address a) public {
        _react(_transferLog(address(vault), friend, 1));
        vm.assume(a != friend);
        bool sameEnds = (uint160(a) >> 144) == (uint160(friend) >> 144) && (uint160(a) & 0xffff) == (uint160(friend) & 0xffff);
        assertEq(guard.lookalikeOf(a) == friend, sameEnds);
    }
}
