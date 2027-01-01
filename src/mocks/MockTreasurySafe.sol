// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title  MockTreasurySafe  (story 157, epic ratchet-treasury-split)
/// @notice LOCAL / SEPOLIA ONLY stand-in for the company treasury Safe that receives the treasury share of every
///         Ratchet V2 mint once `RatchetTreasurySplit` holds NFTMinterV2 index 11 (swapped in by Phase 11.24 here,
///         registered directly by the protocol-nft-v2 cutover on mainnet, story 161). `RatchetTreasurySplit` itself
///         only refuses `owner()`; the local wiring additionally requires the treasury to be a CONTRACT (never an EOA
///         or an exchange deposit address), so the mock chains need one.
/// @dev    A minimal single-owner custody contract: it holds whatever it is sent and only its owner can move it
///         on, to an explicit destination. It is NOT a Safe and never deployed to mainnet, where the treasury is the
///         real Safe pinned in `script/DeployMainnetProtocolNftV2.s.sol`.
contract MockTreasurySafe {
    using SafeERC20 for IERC20;

    address public immutable owner;

    event Moved(address indexed token, address indexed to, uint256 amount);

    constructor(address owner_) {
        require(owner_ != address(0), "MockTreasurySafe: zero owner");
        owner = owner_;
    }

    /// @notice Moves `amount` of `token` to `to`. Owner only.
    function move(address token, address to, uint256 amount) external {
        require(msg.sender == owner, "MockTreasurySafe: not owner");
        IERC20(token).safeTransfer(to, amount);
        emit Moved(token, to, amount);
    }
}
