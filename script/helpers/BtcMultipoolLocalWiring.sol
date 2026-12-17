// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MultiPooler} from "@yield-claim-nft/MultiPooler.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {MockUniswapV3SwapRouter} from "../../src/mocks/MockUniswapV3SwapRouter.sol";
import {MockWBTC} from "../../src/mocks/MockWBTC.sol";

/**
 * @title  BtcMultipoolLocalWiring  (story 150, epic btc-batch-multipool)
 * @notice The ONE implementation of the btc-batch-multipool end state on the mock chains, shared by
 *         DeployMocks (anvil) and DeployMocksSepolia so the two stay in lockstep, and exercised in-process by
 *         test/BtcMultipoolLocalWiring.t.sol. It mirrors the mainnet cutover phStaging2:151 performs at the
 *         human's broadcast:
 *           1. `MultiPoolerV2` deployed, `setPooler(owner)` (the keeper that signs the batch);
 *           2. per Uniboost: `setAuthorizedPooler(v2, true)` THEN `setAuthorizedPooler(old, false)`, so a
 *              Uniboost is never left without its batch pooler mid-sequence;
 *           3. the index-5 `UsdcToWbtcAccumulator`: `setAuthorizedBuyer(v2, true)`; the owner's own buyer
 *              authorisation is KEPT (the standalone `wbtc-accumulator:buy:*` keys depend on it);
 *           4. the old `MultiPooler` retired with `setPooler(address(0))`. It stays deployed so its book key
 *              stays filled. It was never registered on any Pauser, so there is nothing to deregister
 *              (CLAUDE.md "Deregister retired contracts"): asserted by the caller where a Pauser exists.
 *         The index-5 `WbtcBatchNFTMinter` (a plain, nudgeless `BatchNFTMinter`) is deployed by each deploy
 *         script's own `_deployNudgelessBatchMinter` (it owns `_trackDeployment`); `checkWbtcBatchMinter`
 *         asserts its end state here.
 */
library BtcMultipoolLocalWiring {
    uint256 internal constant WBTC_INDEX = 5;

    /// @dev Local-only USDC -> WBTC rate for the fixed-rate `MockUniswapV3SwapRouter` (raw out per 1e18 raw in):
    ///      100,000 USDC per BTC, i.e. 1 USDC (1e6) buys 1,000 sats (1e3) before the 0.3% fee tier.
    ///      Anvil only: it exists so the multipool's BTC buy row is executable on the mock stack.
    uint256 internal constant LOCAL_USDC_TO_WBTC_RATE = 1e15;
    /// @dev Mock WBTC prefunded on the local V3 router so it can pay the buy out (10 WBTC, 8 dp).
    uint256 internal constant LOCAL_ROUTE_WBTC_FUNDING = 10e8;

    /// @notice Steps 1-4 above. Every step is read back.
    function cutover(address owner, MultiPooler oldPooler, Uniboost[3] memory uniboosts, UsdcToWbtcAccumulator acc)
        internal
        returns (MultiPoolerV2 v2)
    {
        // 1. Deploy + keeper.
        v2 = new MultiPoolerV2(owner);
        v2.setPooler(owner);
        require(v2.owner() == owner && v2.pooler() == owner, "story-150: MultiPoolerV2 owner/pooler");

        // 2. Authorise the new pooler on each Uniboost before revoking the old one.
        for (uint256 i; i < 3; i++) {
            Uniboost u = uniboosts[i];
            u.setAuthorizedPooler(address(v2), true);
            require(u.poolerAuthVersion(address(v2)) == u.authVersion(), "story-150: Uniboost does not authorise V2");
            u.setAuthorizedPooler(address(oldPooler), false);
            require(u.poolerAuthVersion(address(oldPooler)) == 0, "story-150: Uniboost still authorises old pooler");
        }

        // 3. Accumulator buyer (owner's own authorisation kept).
        acc.setAuthorizedBuyer(address(v2), true);
        require(acc.buyerAuthVersion(address(v2)) == acc.authVersion(), "story-150: accumulator does not authorise V2");
        require(
            acc.buyerAuthVersion(owner) == acc.authVersion(),
            "story-150: owner lost its accumulator buyer authorisation"
        );

        // 4. Retire the old batch forwarder.
        oldPooler.setPooler(address(0));
        require(oldPooler.pooler() == address(0), "story-150: old MultiPooler still has a pooler");
    }

    /// @notice The index-5 batch minter's end state: NFTMinterV2 as token minter, index 5, nudge off, no pauser.
    function checkWbtcBatchMinter(BatchNFTMinter bm, address nftMinter, UsdcToWbtcAccumulator acc) internal view {
        require(address(bm.tokenMinter()) == nftMinter, "story-150: WbtcBatchNFTMinter tokenMinter");
        require(bm.dispatcherIndex() == WBTC_INDEX, "story-150: WbtcBatchNFTMinter index");
        require(bm.nudgeSize() == 0 && bm.nudgePaymentToken() == address(0), "story-150: WbtcBatchNFTMinter nudge on");
        require(bm.pauser() == address(0), "story-150: WbtcBatchNFTMinter must not be on a Pauser");
        require(address(acc) != address(0), "story-150: accumulator unset");
    }

    /// @notice ANVIL ONLY: give the fixed-rate mock V3 router a USDC -> WBTC rate and the WBTC to pay it, so
    ///         the accumulator's `buy` (and the multipool's BTC row) can execute on the local stack. Caller must
    ///         be the router's owner (the deployer, which deployed it).
    function configureLocalWbtcRoute(MockUniswapV3SwapRouter router, address usdc, MockWBTC wbtc) internal {
        router.setRate(usdc, address(wbtc), LOCAL_USDC_TO_WBTC_RATE);
        wbtc.mint(address(router), LOCAL_ROUTE_WBTC_FUNDING);
        require(router.rate(usdc, address(wbtc)) == LOCAL_USDC_TO_WBTC_RATE, "story-150: local WBTC route rate");
    }
}
