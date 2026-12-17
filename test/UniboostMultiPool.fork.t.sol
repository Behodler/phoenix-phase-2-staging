// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {UniboostMultiPool} from "../script/UniboostMultiPool.s.sol";

/// @dev The script with its I/O seams pinned: tolerance, per-row amounts, the BTC row and mode are injected, never
///      read from the process-wide env. The address book is the real mainnet-addresses.ts (the live keys are what is
///      under test), except MultiPoolerV2, whose mainnet key is a zero placeholder until phStaging2:151 is broadcast:
///      the harness points it at a MultiPoolerV2 the test deploys and wires on the fork by OWNER prank (151's end state).
contract UniboostMultiPoolHarness is UniboostMultiPool {
    uint256 internal tol = 50;
    uint256 internal eye = type(uint256).max;
    uint256 internal scx = type(uint256).max;
    uint256 internal flx = type(uint256).max;
    uint256 internal btcAmount = type(uint256).max;
    uint256 internal btcMin = DEFAULT_BTC_MIN_USDC;
    address internal mpV2;

    function setMultiPoolerV2(address a) external {
        mpV2 = a;
    }

    function setTol(uint256 t) external {
        tol = t;
    }

    function setAmounts(uint256 e, uint256 s, uint256 f) external {
        (eye, scx, flx) = (e, s, f);
    }

    function setBtc(uint256 amount, uint256 minUsdc) external {
        (btcAmount, btcMin) = (amount, minUsdc);
    }

    function _resolveMultiPoolerV2(string memory) internal view override returns (address) {
        return mpV2;
    }

    function _toleranceFromEnv() internal view override returns (uint256) {
        return tol;
    }

    function _amountsFromEnv() internal view override returns (uint256, uint256, uint256) {
        return (eye, scx, flx);
    }

    function _btcFromEnv() internal view override returns (uint256, uint256) {
        return (btcAmount, btcMin);
    }

    function _previewModeFromEnv() internal pure override returns (bool) {
        return true; // OWNER prank
    }
}

/// @dev The unmodified script (real book resolution), with only the mode pinned.
contract UniboostMultiPoolBookHarness is UniboostMultiPool {
    function _previewModeFromEnv() internal pure override returns (bool) {
        return true;
    }
}

interface IUniboostLike {
    function targetPool() external view returns (address);
    function setAuthorizedPooler(address pooler, bool authorized) external;
}

interface IAccumulatorLike {
    function setAuthorizedBuyer(address buyer, bool authorized) external;
}

/**
 * @title UniboostMultiPoolForkTest  (story 150: MultiPoolerV2 + the Bitcoin Buildup buy row)
 * @notice Mainnet fork (skipped without RPC_MAINNET) at the block story 150 was planned against, where the
 *         index-5 UsdcToWbtcAccumulator is live. A fresh MultiPoolerV2 is deployed and wired by OWNER prank exactly as
 *         phStaging2:151 will wire it (pooler = OWNER, authorised pooler on the three Uniboosts, authorised buyer on
 *         the accumulator). Each dispatcher's USDC is topped up by `deal`. The pool rows zap into each target/WETH
 *         pair with the LP left on the dispatcher; the BTC row swaps the accumulator's USDC for WBTC that stays on the
 *         accumulator; OWNER's USDC, WBTC and every LP balance are unchanged. Bad inputs, a below-threshold BTC row,
 *         a missing authorisation and the zero book placeholder are handled as specified.
 */
contract UniboostMultiPoolForkTest is Test {
    uint256 constant FORK_BLOCK = 26_645_635;
    uint256 constant TOP_UP = 200e6; // 200 USDC per Uniboost
    uint256 constant BTC_TOP_UP = 100e6; // 100 USDC on the accumulator

    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant EYE = 0x9cd4E3EB3B519C925a0000239990E27F9019f3B3;
    address constant SCX = 0x665919d494b4294C643e4f3FA96EaC729b943585;
    address constant FLX = 0xBda3314052Ae46b912F22B6202F2c66641eEd183;
    address constant ACC = 0xFD40Bf58C125078062d8C16dbe078cddBcDE8cf6;

    UniboostMultiPoolHarness s;
    MultiPoolerV2 v2;
    address[3] ubs;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        ubs = [EYE, SCX, FLX];
        for (uint256 i; i < 3; i++) {
            deal(USDC, ubs[i], IERC20(USDC).balanceOf(ubs[i]) + TOP_UP);
        }
        deal(USDC, ACC, IERC20(USDC).balanceOf(ACC) + BTC_TOP_UP);

        // phStaging2:151's end state, by OWNER prank.
        vm.startPrank(OWNER);
        v2 = new MultiPoolerV2(OWNER);
        v2.setPooler(OWNER);
        for (uint256 i; i < 3; i++) {
            IUniboostLike(ubs[i]).setAuthorizedPooler(address(v2), true);
        }
        IAccumulatorLike(ACC).setAuthorizedBuyer(address(v2), true);
        vm.stopPrank();

        s = new UniboostMultiPoolHarness();
        s.setMultiPoolerV2(address(v2));
    }

    function test_fork_mixedBatch_poolsAndBuysWbtc_ownerUntouched() public {
        uint256[3] memory lpBefore;
        uint256[3] memory ownerLpBefore;
        for (uint256 i; i < 3; i++) {
            address lp = IUniboostLike(ubs[i]).targetPool();
            lpBefore[i] = IERC20(lp).balanceOf(ubs[i]);
            ownerLpBefore[i] = IERC20(lp).balanceOf(OWNER);
        }
        uint256 ownerUsdc = IERC20(USDC).balanceOf(OWNER);
        uint256 ownerWbtc = IERC20(WBTC).balanceOf(OWNER);
        uint256 accWbtc = IERC20(WBTC).balanceOf(ACC);

        s.run();

        for (uint256 i; i < 3; i++) {
            address lp = IUniboostLike(ubs[i]).targetPool();
            assertEq(IERC20(USDC).balanceOf(ubs[i]), 0, "all USDC pooled");
            assertGt(IERC20(lp).balanceOf(ubs[i]), lpBefore[i], "LP minted to the dispatcher");
            assertEq(IERC20(lp).balanceOf(OWNER), ownerLpBefore[i], "no LP to OWNER");
        }
        assertEq(s.lastPoolCount(), 3, "three pool rows");
        assertTrue(s.lastBtcIncluded(), "BTC row included");
        assertEq(IERC20(USDC).balanceOf(ACC), 0, "accumulator sold its whole USDC balance");
        assertGt(IERC20(WBTC).balanceOf(ACC), accWbtc, "WBTC stays on the accumulator");
        assertEq(IERC20(WBTC).balanceOf(ACC) - accWbtc, s.lastBtcWbtcOut(), "recorded WBTC delta");
        assertEq(IERC20(USDC).balanceOf(OWNER), ownerUsdc, "no USDC to/from OWNER");
        assertEq(IERC20(WBTC).balanceOf(OWNER), ownerWbtc, "no WBTC to/from OWNER");
        assertEq(IERC20(USDC).balanceOf(address(v2)), 0, "MultiPoolerV2 holds no USDC");
        assertEq(IERC20(WBTC).balanceOf(address(v2)), 0, "MultiPoolerV2 holds no WBTC");
    }

    function test_fork_btcRowBelowThreshold_skipped_poolsStillRun() public {
        deal(USDC, ACC, 5e6); // 5 USDC < the 10 USDC default threshold
        uint256 accWbtc = IERC20(WBTC).balanceOf(ACC);
        s.run();
        assertFalse(s.lastBtcIncluded(), "BTC row skipped");
        assertEq(s.lastPoolCount(), 3, "pool rows still ran");
        assertEq(IERC20(USDC).balanceOf(ACC), 5e6, "accumulator USDC untouched");
        assertEq(IERC20(WBTC).balanceOf(ACC), accWbtc, "no WBTC bought");
    }

    function test_fork_btcRowAboveCustomThreshold_skipped() public {
        s.setBtc(type(uint256).max, IERC20(USDC).balanceOf(ACC) + 1);
        s.run();
        assertFalse(s.lastBtcIncluded(), "BTC row skipped below a raised threshold");
    }

    function test_fork_buysOnlyBatch() public {
        s.setAmounts(0, 0, 0);
        uint256 eyeBal = IERC20(USDC).balanceOf(EYE);
        s.run();
        assertEq(s.lastPoolCount(), 0, "no pool rows");
        assertTrue(s.lastBtcIncluded(), "BTC row included");
        assertEq(IERC20(USDC).balanceOf(ACC), 0, "accumulator sold its USDC");
        assertEq(IERC20(USDC).balanceOf(EYE), eyeBal, "EYE untouched");
    }

    function test_fork_partialBtcAmount() public {
        uint256 bal = IERC20(USDC).balanceOf(ACC);
        s.setBtc(20e6, 10e6);
        s.run();
        assertEq(IERC20(USDC).balanceOf(ACC), bal - 20e6, "sold exactly the requested amount");
    }

    function test_fork_partialAndSkippedRows() public {
        uint256 scxBal = IERC20(USDC).balanceOf(SCX);
        s.setAmounts(0, 50e6, type(uint256).max);
        s.setBtc(0, DEFAULT_MIN());
        s.run();
        assertEq(IERC20(USDC).balanceOf(SCX), scxBal - 50e6, "SCX pooled exactly the requested amount");
        assertEq(IERC20(USDC).balanceOf(FLX), 0, "FLX pooled in full");
        assertGt(IERC20(USDC).balanceOf(EYE), 0, "EYE skipped");
        assertFalse(s.lastBtcIncluded(), "BTC amount 0 skips the row");
    }

    function test_fork_revert_nothingToDo() public {
        s.setAmounts(0, 0, 0);
        s.setBtc(0, DEFAULT_MIN());
        vm.expectRevert(bytes("preflight: nothing to pool or buy - every row skipped"));
        s.run();
    }

    function test_fork_revert_btcMinZero() public {
        s.setBtc(type(uint256).max, 0);
        vm.expectRevert(bytes("input: UNIBOOST_POOL_BTC_MIN_USDC must be >= 1 USDC (1000000)"));
        s.run();
    }

    function test_fork_revert_btcMoreThanBalance() public {
        s.setBtc(IERC20(USDC).balanceOf(ACC) + 1, DEFAULT_MIN());
        vm.expectRevert(bytes("input: UNIBOOST_POOL_BTC_USDC exceeds the balance"));
        s.run();
    }

    function test_fork_revert_v2NotAuthorisedBuyer() public {
        vm.prank(OWNER);
        IAccumulatorLike(ACC).setAuthorizedBuyer(address(v2), false);
        vm.expectRevert(bytes("preflight: UsdcToWbtcAccumulator does not authorize MultiPoolerV2 as buyer"));
        s.run();
    }

    function test_fork_revert_v2NotAuthorisedPooler() public {
        vm.prank(OWNER);
        IUniboostLike(EYE).setAuthorizedPooler(address(v2), false);
        vm.expectRevert(bytes("preflight: UniboostEYE does not authorize MultiPoolerV2"));
        s.run();
    }

    function test_fork_revert_toleranceTooLoose() public {
        s.setTol(101);
        vm.expectRevert(bytes("input: UNIBOOST_POOL_TOLERANCE_BPS must be 1..100"));
        s.run();
    }

    function test_fork_revert_zeroTolerance() public {
        s.setTol(0);
        vm.expectRevert(bytes("input: UNIBOOST_POOL_TOLERANCE_BPS must be 1..100"));
        s.run();
    }

    function test_fork_revert_moreThanBalance() public {
        s.setAmounts(IERC20(USDC).balanceOf(EYE) + 1, 0, 0);
        vm.expectRevert(bytes("input: UNIBOOST_POOL_EYE_USDC exceeds the balance"));
        s.run();
    }

    function test_fork_revert_poolerRevoked() public {
        vm.prank(OWNER);
        v2.setPooler(address(0));
        vm.expectRevert(bytes("preflight: MultiPoolerV2.pooler() is not OWNER"));
        s.run();
    }

    /// @dev Between this story merging and the human's 151 broadcast, the mainnet book's MultiPoolerV2 is a zero
    ///      placeholder: the unmodified script must refuse rather than fall back to anything.
    function test_fork_revert_bookPlaceholderZero() public {
        UniboostMultiPoolBookHarness plain = new UniboostMultiPoolBookHarness();
        vm.expectRevert(
            bytes(
                "preflight: address book MultiPoolerV2 is the zero placeholder - broadcast phStaging2:151 (btc-batch-multipool) first"
            )
        );
        plain.run();
    }

    function DEFAULT_MIN() internal view returns (uint256) {
        return s.DEFAULT_BTC_MIN_USDC();
    }
}
