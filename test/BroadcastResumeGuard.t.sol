// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {BroadcastResumeGuard as Guard} from "../script/helpers/BroadcastResumeGuard.sol";

/// @notice Unit tests of the pure resume decision (phStaging2:159). No fork.
contract BroadcastResumeGuardTest is Test {
    address constant A = address(0xA11CE);
    address constant B = address(0xB0B);

    function decode(bytes calldata raw) external pure returns (uint256) {
        return Guard.quantity(raw);
    }

    function test_nonces_greater_isInFlight() public pure {
        assertTrue(Guard.nonces(9, 8) == Guard.Nonces.InFlight);
    }

    function test_nonces_smaller_isRpcLagging() public pure {
        assertTrue(Guard.nonces(7, 8) == Guard.Nonces.RpcLagging);
    }

    function test_nonces_equal_isClear() public pure {
        assertTrue(Guard.nonces(8, 8) == Guard.Nonces.Clear);
        assertTrue(Guard.nonces(0, 0) == Guard.Nonces.Clear);
    }

    function test_codeless_neverLanded() public pure {
        assertTrue(Guard.codeless(false, false, true, A, A) == Guard.Codeless.NeverLanded);
    }

    function test_codeless_refusals() public pure {
        assertTrue(Guard.codeless(true, false, true, A, A) == Guard.Codeless.Booked);
        assertTrue(Guard.codeless(false, true, true, A, A) == Guard.Codeless.Confirmed);
        assertTrue(Guard.codeless(false, false, false, A, A) == Guard.Codeless.NoCreateNonce);
        assertTrue(Guard.codeless(false, false, true, A, B) == Guard.Codeless.AddressMismatch);
    }

    /// @dev Only the one clean combination is ever redeployed.
    function testFuzz_codeless_onlyCleanEntriesAreRedeployed(bool k, bool d, bool n, address r, address e) public pure {
        bool clean = !k && !d && n && r == e;
        assertEq(Guard.codeless(k, d, n, r, e) == Guard.Codeless.NeverLanded, clean);
    }

    function test_occupant() public pure {
        assertTrue(Guard.occupant(false, false) == Guard.Occupant.NoCode);
        assertTrue(Guard.occupant(false, true) == Guard.Occupant.NoCode, "no code is never ours");
        assertTrue(Guard.occupant(true, true) == Guard.Occupant.Ours);
        assertTrue(Guard.occupant(true, false) == Guard.Occupant.Foreign);
    }

    /// @dev Either source is enough: after a crash before the confirmer, only the chain knows.
    function test_finished() public pure {
        assertFalse(Guard.finished(false, false));
        assertTrue(Guard.finished(true, false));
        assertTrue(Guard.finished(false, true));
        assertTrue(Guard.finished(true, true));
    }

    function test_quantity_minimalBigEndian() public pure {
        assertEq(Guard.quantity(hex"0842"), 2114);
        assertEq(Guard.quantity(hex"07"), 7);
        assertEq(Guard.quantity(abi.encode(uint256(2114))), 2114);
    }

    function test_quantity_refusesEmptyAndOversized() public {
        vm.expectRevert(bytes("RPC returned an unusable quantity"));
        this.decode("");
        vm.expectRevert(bytes("RPC returned an unusable quantity"));
        this.decode(new bytes(33));
    }
}
