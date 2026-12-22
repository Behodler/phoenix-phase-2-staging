// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {ForkBook} from "./helpers/ForkBook.sol";

/// @dev External wrapper, so that a library revert can be expected.
contract ForkBookCaller {
    function force(string memory book, string memory key, address a) external pure returns (string memory) {
        return ForkBook.force(book, key, a);
    }
}

/**
 * @title ForkBookTest  (phStaging2:158) - no RPC needed
 * @notice The pre-broadcast books the fork rehearsals run on do not depend on whether the human has broadcast yet:
 *         built from the real book, or from the real book with every key filled as the patchers will fill it, they are
 *         byte-for-byte the same.
 */
contract ForkBookTest is Test {
    function _line(string memory key, address a) internal pure returns (string memory) {
        return string.concat("\n  ", key, ": \"", vm.toString(a), "\"");
    }

    function _has(string memory book, string memory key, address a) internal pure returns (bool) {
        return vm.contains(book, _line(key, a));
    }

    /// @dev The real book as it will read once 156 and 157 are broadcast and patched.
    function _filled() internal returns (string memory book) {
        book = ForkBook.real();
        string[6] memory keys = ForkBook.protocolNftV2Keys();
        for (uint256 i; i < keys.length; i++) {
            book = ForkBook.force(book, keys[i], makeAddr(keys[i]));
            assertTrue(_has(book, keys[i], makeAddr(keys[i])), "filled");
        }
    }

    function test_beforeProtocolNftV2_sameBookWhetherOrNotTheBroadcastLanded() public {
        string memory filled = _filled();
        string memory pre = ForkBook.beforeProtocolNftV2(filled);
        string[6] memory keys = ForkBook.protocolNftV2Keys();
        for (uint256 i; i < keys.length; i++) {
            assertTrue(_has(pre, keys[i], address(0)), keys[i]);
        }
        assertEq(pre, ForkBook.beforeProtocolNftV2(ForkBook.real()), "independent of the broadcast");
    }

    function test_beforeBtcBatchMultipool_zeroesBothKeys_sameBookWhetherOrNotTheBroadcastLanded() public {
        string memory pre = ForkBook.beforeBtcBatchMultipool(_filled());
        assertTrue(_has(pre, "MultiPoolerV2", address(0)), "MultiPoolerV2");
        assertTrue(_has(pre, "WbtcBatchNFTMinter", address(0)), "WbtcBatchNFTMinter");
        assertEq(pre, ForkBook.beforeBtcBatchMultipool(ForkBook.real()), "independent of the broadcast");
    }

    /// @dev Only the named key changes: V1 keys that share a prefix with a V2 key are left alone, and the input is
    ///      not mutated.
    function test_force_touchesOnlyTheNamedKey() public pure {
        string memory book =
            string.concat(_line("MultiPooler", address(1)), ",", _line("MultiPoolerV2", address(2)), ",\n");
        string memory out = ForkBook.force(book, "MultiPooler", address(3));
        assertEq(out, string.concat(_line("MultiPooler", address(3)), ",", _line("MultiPoolerV2", address(2)), ",\n"));
        assertTrue(_has(book, "MultiPooler", address(1)), "input untouched");
    }

    function test_force_refusesAMissingKey() public {
        ForkBookCaller c = new ForkBookCaller();
        string memory book = ForkBook.real();
        vm.expectRevert(bytes("ForkBook: key not in the book: NoSuchKey"));
        c.force(book, "NoSuchKey", address(1));
    }
}
