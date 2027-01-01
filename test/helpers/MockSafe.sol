// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev Test only: the two Safe views the protocol-nft-v2 preflight reads, settable. Etched at the treasury Safe's
///      address in fork tests pinned before the real Safe was deployed (mainnet block 26,725,889).
contract MockSafe {
    uint256 public getThreshold;
    mapping(address => bool) public isOwner;

    function setThreshold(uint256 n) external {
        getThreshold = n;
    }

    function setOwner(address who, bool signs) external {
        isOwner[who] = signs;
    }
}
