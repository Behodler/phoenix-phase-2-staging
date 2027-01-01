// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Vm} from "@forge-std/Vm.sol";

/**
 * @title ForkBook  (phStaging2:158)
 * @notice Builds the address book a pinned-block fork rehearsal must see, whatever the real
 *         `mainnet-addresses.ts` says today. The human's broadcasts fill the book's zero placeholders; a rehearsal
 *         pinned BEFORE a broadcast must keep reading the pre-broadcast book, or it breaks the day the broadcast lands.
 *         `force` therefore overwrites whatever address a key holds (never only the zero literal), and refuses a key
 *         the book does not have, so a renamed or dropped key fails loudly instead of being silently skipped.
 */
library ForkBook {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    string internal constant BOOK_FILE = "server/deployments/mainnet-addresses.ts";
    uint256 private constant LITERAL_LENGTH = 42; // 0x + 40 hex digits

    /// @notice The real, committed book.
    function real() internal view returns (string memory) {
        return vm.readFile(BOOK_FILE);
    }

    /// @notice `book` with `key` set to `a`, whatever address it held before. Same whole-key, first-match rule as the
    ///         scripts' `_bookAddress`.
    function force(string memory book, string memory key, address a) internal pure returns (string memory out) {
        out = _copy(book);
        _overwrite(out, key, a);
    }

    /// @notice `book` as it was before the protocol-nft-v2 broadcast (156, 161).
    function beforeProtocolNftV2(string memory book) internal pure returns (string memory out) {
        out = _copy(book);
        _zeroProtocolNftV2(out);
    }

    /// @notice `book` as it was before the btc-batch-multipool (151) broadcast, and so before protocol-nft-v2 too.
    function beforeBtcBatchMultipool(string memory book) internal pure returns (string memory out) {
        out = _copy(book);
        _overwrite(out, "MultiPoolerV2", address(0));
        _overwrite(out, "WbtcBatchNFTMinter", address(0));
        _zeroProtocolNftV2(out);
    }

    /// @notice The five keys the protocol-nft-v2 patcher fills, and `UniboostRatchetV2`, which stays zero on mainnet
    ///         (story 161: index 11 is the RatchetTreasurySplit from the start).
    function protocolNftV2Keys() internal pure returns (string[6] memory) {
        return [
            "UniboostEYEV2",
            "UniboostSCXV2",
            "UniboostFLXV2",
            "UniboostRatchetV2",
            "RatchetV2BatchNFTMinter",
            "RatchetTreasurySplit"
        ];
    }

    function _zeroProtocolNftV2(string memory out) private pure {
        string[6] memory keys = protocolNftV2Keys();
        for (uint256 i; i < keys.length; i++) {
            _overwrite(out, keys[i], address(0));
        }
    }

    /// @dev The caller's book is never mutated. One copy per book, not per key: the harnesses run inside the scripts'
    ///      measured gas.
    function _copy(string memory book) private pure returns (string memory) {
        return string.concat(book);
    }

    /// @dev Overwrites the 42-char literal of `key` in place.
    function _overwrite(string memory book, string memory key, address a) private pure {
        string memory needle = string.concat("\n  ", key, ": \"");
        uint256 at = vm.indexOf(book, needle);
        require(at != type(uint256).max, string.concat("ForkBook: key not in the book: ", key));
        uint256 start = at + bytes(needle).length;
        bytes memory b = bytes(book);
        require(
            b.length > start + LITERAL_LENGTH && b[start + LITERAL_LENGTH] == "\"",
            string.concat("ForkBook: not a 42-char address literal: ", key)
        );
        bytes memory lit = bytes(vm.toString(a));
        for (uint256 i; i < LITERAL_LENGTH; i++) {
            b[start + i] = lit[i];
        }
    }
}
