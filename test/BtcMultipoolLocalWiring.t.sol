// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "@forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {MultiPooler} from "@yield-claim-nft/MultiPooler.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {ITokenMinterV2} from "@yield-claim-nft/interfaces/ITokenMinterV2.sol";
import {GatherV2} from "@yield-claim-nft/dispatchers/GatherV2.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {MockRewardToken} from "../src/mocks/MockRewardToken.sol";
import {MockWBTC} from "../src/mocks/MockWBTC.sol";
import {MockUniswapV3SwapRouter} from "../src/mocks/MockUniswapV3SwapRouter.sol";
import {BtcMultipoolLocalWiring} from "../script/helpers/BtcMultipoolLocalWiring.sol";

/// @dev Minimal UniV2-pair stand-in: Uniboost's constructor only reads token0/token1 to derive its pair token.
contract BtcWiringPairStub {
    address public token0;
    address public token1;

    constructor(address a, address b) {
        (token0, token1) = (a, b);
    }
}

contract BtcWiringToken is ERC20 {
    constructor() ERC20("T", "T") {}
}

/// @title  BtcMultipoolLocalWiringTest  (story 150)
/// @notice Runs `BtcMultipoolLocalWiring` - the SAME library calls DeployMocks / DeployMocksSepolia Phase 11.22 make -
///         over REAL MultiPooler, MultiPoolerV2, Uniboost x3, NFTMinterV2, UsdcToWbtcAccumulator (index 5) and
///         BatchNFTMinter in-process, then drives a buys-only `MultiPoolerV2.execute` through the local
///         fixed-rate V3 route. Nothing here connects to a live :8545.
contract BtcMultipoolLocalWiringTest is Test {
    address internal owner = address(this);
    address internal stranger = makeAddr("stranger");

    MockRewardToken internal usdc;
    MockWBTC internal wbtc;
    MockUniswapV3SwapRouter internal router;
    NFTMinterV2 internal nftMinter;
    MultiPooler internal oldPooler;
    Uniboost[3] internal ubs;
    UsdcToWbtcAccumulator internal acc;

    function setUp() public {
        vm.warp(1_700_000_000);
        usdc = new MockRewardToken();
        wbtc = new MockWBTC();
        router = new MockUniswapV3SwapRouter();
        nftMinter = new NFTMinterV2(owner);

        oldPooler = new MultiPooler(owner);
        oldPooler.setPooler(owner);
        address weth = address(new BtcWiringToken());
        for (uint256 i; i < 3; i++) {
            address target = address(new BtcWiringToken());
            ubs[i] = new Uniboost(
                address(usdc), address(0xBEEF), address(new BtcWiringPairStub(target, weth)), target, owner
            );
            ubs[i].setAuthorizedPooler(address(oldPooler), true);
            nftMinter.registerDispatcher(address(ubs[i]), 1e6, 0); // indices 1/2/3
        }
        nftMinter.registerDispatcher(address(new GatherV2(address(usdc), address(0xFEED), owner)), 1e6, 0); // 4
        acc = new UsdcToWbtcAccumulator(address(usdc), address(wbtc), address(router), 3000, owner);
        acc.setMinter(address(nftMinter));
        acc.setAuthorizedBuyer(owner, true);
        nftMinter.registerDispatcher(address(acc), 1e6, 0); // 5
        assertEq(nftMinter.dispatcherToIndex(address(acc)), 5);
    }

    function _cutover() internal returns (MultiPoolerV2 v2) {
        v2 = BtcMultipoolLocalWiring.cutover(owner, oldPooler, ubs, acc);
    }

    function test_cutover_endState() public {
        MultiPoolerV2 v2 = _cutover();
        assertEq(v2.owner(), owner, "owner");
        assertEq(v2.pooler(), owner, "pooler = keeper");
        for (uint256 i; i < 3; i++) {
            assertEq(ubs[i].poolerAuthVersion(address(v2)), ubs[i].authVersion(), "V2 authorised");
            assertEq(ubs[i].poolerAuthVersion(address(oldPooler)), 0, "old pooler de-authorised");
        }
        assertEq(acc.buyerAuthVersion(address(v2)), acc.authVersion(), "V2 buyer");
        assertEq(acc.buyerAuthVersion(owner), acc.authVersion(), "owner buyer kept (standalone keys)");
        assertEq(oldPooler.pooler(), address(0), "old MultiPooler retired");
    }

    function test_cutover_oldPoolerCannotBatch() public {
        _cutover();
        MultiPooler.PoolCall[] memory calls = new MultiPooler.PoolCall[](1);
        calls[0] = MultiPooler.PoolCall(address(ubs[0]), 1, 1, 1, 1);
        vm.expectRevert();
        oldPooler.pool(calls);
    }

    function test_wbtcBatchMinter_endState() public {
        BatchNFTMinter bm = new BatchNFTMinter(owner);
        bm.setTokenMinter(ITokenMinterV2(address(nftMinter)));
        bm.setDispatcherIndex(nftMinter.dispatcherToIndex(address(acc)));
        BtcMultipoolLocalWiring.checkWbtcBatchMinter(bm, address(nftMinter), acc);
    }

    function test_wbtcBatchMinter_rejectsWrongIndex() public {
        BatchNFTMinter bm = new BatchNFTMinter(owner);
        bm.setTokenMinter(ITokenMinterV2(address(nftMinter)));
        bm.setDispatcherIndex(1);
        vm.expectRevert(bytes("story-150: WbtcBatchNFTMinter index"));
        this.checkExternal(bm);
    }

    function checkExternal(BatchNFTMinter bm) external view {
        BtcMultipoolLocalWiring.checkWbtcBatchMinter(bm, address(nftMinter), acc);
    }

    /// @dev The anvil BTC row end to end: local route configured, then a buys-only batch through MultiPoolerV2.
    function test_localRoute_buysOnlyBatch_wbtcStaysOnAccumulator() public {
        MultiPoolerV2 v2 = _cutover();
        BtcMultipoolLocalWiring.configureLocalWbtcRoute(router, address(usdc), wbtc);
        usdc.mint(address(acc), 25e6);

        uint256 quote = router.quote(address(usdc), address(wbtc), 3000, 25e6);
        assertEq(quote, 24_925, "25 USDC at 100k/BTC less 0.3% = 24,925 sats");

        MultiPoolerV2.PoolCall[] memory pools = new MultiPoolerV2.PoolCall[](0);
        MultiPoolerV2.BuyCall[] memory buys = new MultiPoolerV2.BuyCall[](1);
        buys[0] = MultiPoolerV2.BuyCall(address(acc), 25e6, quote * 9950 / 10000, block.timestamp + 1800);
        uint256 ownerUsdc = usdc.balanceOf(owner);
        uint256 ownerWbtc = wbtc.balanceOf(owner);
        v2.execute(pools, buys);

        assertEq(wbtc.balanceOf(address(acc)), quote, "WBTC on the accumulator");
        assertEq(usdc.balanceOf(address(acc)), 0, "USDC sold");
        assertEq(usdc.balanceOf(address(v2)) + wbtc.balanceOf(address(v2)), 0, "V2 holds nothing");
        assertEq(usdc.balanceOf(owner), ownerUsdc, "owner USDC unchanged");
        assertEq(wbtc.balanceOf(owner), ownerWbtc, "owner WBTC unchanged");
    }
}
