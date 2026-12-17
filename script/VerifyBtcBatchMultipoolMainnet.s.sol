// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BtcBatchMultipoolMainnetBase} from "./DeployMainnetBtcBatchMultipool.s.sol";

/**
 * @title VerifyBtcBatchMultipoolMainnet  (phStaging2:151, epic btc-batch-multipool)
 * @notice READ-ONLY end-state check of the btc-batch-multipool cutover. Sends nothing, writes nothing. Chained in
 *         `btc-batch-multipool:broadcast` after the confirmer and the patcher; runnable alone as
 *         `npm run btc-batch-multipool:verify`.
 *
 *         Resolves MultiPoolerV2 and WbtcBatchNFTMinter from the address book; while a book key is still the zero
 *         placeholder it falls back to the progress file (which must then be `completed`). When both are set they
 *         must agree. Then asserts (`_requireEndState`):
 *           - MultiPoolerV2 owner() == pooler() == OWNER;
 *           - per Uniboost (EYE/SCX/FLX): poolerAuthVersion(V2) == authVersion, poolerAuthVersion(oldMP) == 0,
 *             authVersion unchanged (1);
 *           - accumulator: buyerAuthVersion(V2) == authVersion, buyerAuthVersion(OWNER) == authVersion (kept),
 *             authVersion unchanged (1);
 *           - old MultiPooler pooler() == 0;
 *           - WbtcBatchNFTMinter owner OWNER, tokenMinter NFTMinterV2, dispatcherIndex 5, nudge 0, pauser() == 0,
 *             unpaused, NOT registered with PauserV2 (nor is MultiPoolerV2);
 *           - NFTMinter.configs(5).dispatcher == accumulator.
 *         Also logs OWNER's USDC / WBTC (the cutover moves no tokens; compare with the preview's snapshot).
 */
contract VerifyBtcBatchMultipoolMainnet is BtcBatchMultipoolMainnetBase {
    address public verifiedMultiPoolerV2;
    address public verifiedBatchMinter;

    function run() external {
        console.log("=================================================");
        console.log("  VERIFY btc-batch-multipool cutover (phStaging2:151) - READ ONLY");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        _requireBookMatchesConstants();

        address v2 = _resolve(KEY_MP_V2);
        address bm = _resolve(KEY_BATCH_MINTER);
        _requireEndState(v2, bm);
        verifiedMultiPoolerV2 = v2;
        verifiedBatchMinter = bm;

        console.log("MultiPoolerV2      :", v2);
        console.log("WbtcBatchNFTMinter :", bm);
        console.log(
            "OWNER USDC / WBTC (no change expected from the cutover):",
            IERC20(USDC).balanceOf(OWNER),
            IERC20(WBTC).balanceOf(OWNER)
        );
        console.log("VERIFIED: btc-batch-multipool end state holds.");
    }

    /// @dev Book first; the progress file (completed) while the book key is still a zero placeholder.
    function _resolve(string memory key) internal view returns (address a) {
        address booked = _bookAddress(_book(), key);
        address recorded = _progressAddr(key);
        if (booked != address(0) && recorded != address(0)) {
            require(booked == recorded, string.concat("verify: book ", key, " != progress ", key));
        }
        if (booked != address(0)) return booked;
        require(recorded != address(0), string.concat("verify: ", key, " is neither in the book nor in progress"));
        require(
            keccak256(bytes(_progressString(".deploymentStatus"))) == keccak256("completed"),
            "verify: progress not completed - run scripts/confirm-btc-batch-multipool-progress.js first"
        );
        return recorded;
    }
}
