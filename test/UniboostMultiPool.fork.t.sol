// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {UniboostMultiPool} from "../script/UniboostMultiPool.s.sol";
import {ForkBook} from "./helpers/ForkBook.sol";

/// @dev The script with its I/O seams pinned: tolerance, per-row amounts, the BTC row and mode are injected, never
///      read from the process-wide env. The address book is the real mainnet-addresses.ts (the live keys are what is
///      under test), except MultiPoolerV2, whose mainnet key is a zero placeholder until phStaging2:151 is broadcast:
///      the harness points it at a MultiPoolerV2 the test deploys and wires on the fork by OWNER prank (151's end state).
///      Story 155: when no MultiPoolerV2 override is set the real (patched) book key is used, and a `bookPrefix` of
///      `\n  <key>: "0x..."` entries can be put IN FRONT of the real book: the reader takes the first match, so the
///      prefix overrides the V2 zero placeholders exactly as 156's patcher will fill them. Story 158: the V2 and
///      RatchetTreasurySplit keys are forced to zero under the prefix, so this stays true after protocol-nft-v2 is broadcast.
contract UniboostMultiPoolHarness is UniboostMultiPool {
    uint256 internal tol = 50;
    uint256[6] internal amounts = [
        type(uint256).max, type(uint256).max, type(uint256).max, type(uint256).max, type(uint256).max, type(uint256).max
    ];
    string internal bookPrefix;
    uint256 internal btcAmount = type(uint256).max;
    uint256 internal btcMin = DEFAULT_BTC_MIN_USDC;
    address internal mpV2;

    function setMultiPoolerV2(address a) external {
        mpV2 = a;
    }

    function setTol(uint256 t) external {
        tol = t;
    }

    /// @dev V1 rows only; the V2 rows stay at ALL.
    function setAmounts(uint256 e, uint256 s, uint256 f) external {
        (amounts[0], amounts[1], amounts[2]) = (e, s, f);
    }

    function setAllAmounts(uint256[6] calldata a) external {
        amounts = a;
    }

    function setBookPrefix(string calldata p) external {
        bookPrefix = p;
    }

    function setBtc(uint256 amount, uint256 minUsdc) external {
        (btcAmount, btcMin) = (amount, minUsdc);
    }

    function _resolveMultiPoolerV2(string memory book) internal view override returns (address) {
        if (mpV2 == address(0)) return super._resolveMultiPoolerV2(book);
        return mpV2;
    }

    function _addressBook() internal view override returns (string memory) {
        return string.concat(bookPrefix, ForkBook.beforeProtocolNftV2(vm.readFile(ADDRESS_BOOK)));
    }

    function _toleranceFromEnv() internal view override returns (uint256) {
        return tol;
    }

    function _amountsFromEnv() internal view override returns (uint256[6] memory) {
        return amounts;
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

    /// @dev Story 155 (was test_fork_revert_bookPlaceholderZero): the human broadcast 151 and its patcher filled the
    ///      book's MultiPoolerV2 (0x6a9E...8fbE), so the zero-placeholder branch can no longer be reached from the real
    ///      book. At this pre-151 fork block that address has no code yet: the unmodified script must refuse rather
    ///      than fall back to anything (same guard family as the zero placeholder).
    function test_fork_revert_bookMultiPoolerV2NotYetDeployed() public {
        UniboostMultiPoolBookHarness plain = new UniboostMultiPoolBookHarness();
        vm.expectRevert(bytes("preflight: MultiPoolerV2 has no code"));
        plain.run();
    }

    function DEFAULT_MIN() internal view returns (uint256) {
        return s.DEFAULT_BTC_MIN_USDC();
    }
}

interface IUniboostV1Like {
    function recipient() external view returns (address);
    function nudgeStreamer() external view returns (address);
    function primeToken() external view returns (address);
    function router() external view returns (address);
    function targetToken() external view returns (address);
    function targetPool() external view returns (address);
    function setAuthorizedPooler(address pooler, bool authorized) external;
}

interface IReplaceDispatcher {
    function replaceDispatcher(uint256 index, address newDispatcher) external;
}

interface INFTMinterLike {
    function nextIndex() external view returns (uint256);
    function configs(uint256 index) external view returns (address, uint256, uint256, bool);
    function registerDispatcher(address dispatcher, uint256 initialPrice, uint256 growthBasisPoints) external;
    function setDispatcherDisabled(uint256 index, bool disabled) external;
    function mint(uint256 index, address recipient) external returns (bool);
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

/**
 * @title UniboostMultiPoolV2ForkTest  (story 155, epic protocol-nft-v2)
 * @notice Mainnet fork (skipped without RPC_MAINNET) at a block AFTER phStaging2:151's broadcast: the real book's
 *         MultiPoolerV2 is live and authorised on the three V1 Uniboosts; EYE and SCX are empty, FLX holds the
 *         ~11.157 USDC that is the FINAL V1 pool; NFTMinter.nextIndex() is 8 and the V2 book keys are the zero
 *         placeholders that go with this block (forced by the harness, whatever the real book holds today).
 *         `_wireV2` builds the protocol-nft-v2 end state by OWNER prank (the minimal subset of
 *         ProtocolNftV2LocalWiring / 156's cutover: three V2 Uniboosts mirroring V1 at split 50, a stock Ratchet V2
 *         at split 100 as on local and Sepolia (mainnet registers a RatchetTreasurySplit there, story 161; the
 *         splitter cases below cover that), MultiPoolerV2 authorised on the V2 Uniboosts only, indices 8-11
 *         registered, V1 1/2/3 disabled) and mints V2 NFTs from a throwaway account so USDC lands on a V2 Uniboost.
 *         The V2 keys are injected through the harness book prefix, as 156's patcher will fill them. OWNER's USDC,
 *         WBTC, ETH, every LP and every new NFT id are asserted unchanged after every run.
 */
contract UniboostMultiPoolV2ForkTest is Test {
    uint256 constant FORK_BLOCK = 26_663_800;

    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant NFT = 0x39Af088408e815844c567037C157B31d48d2E10F;
    address constant MP = 0x6a9E95F8ceA268584a3571BAA98241323DE38fbE;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant EYE = 0x9cd4E3EB3B519C925a0000239990E27F9019f3B3;
    address constant SCX = 0x665919d494b4294C643e4f3FA96EaC729b943585;
    address constant FLX = 0xBda3314052Ae46b912F22B6202F2c66641eEd183;

    UniboostMultiPoolHarness s;
    address[3] v1;
    Uniboost[3] v2;
    Uniboost ratchetV2;
    address minterUser = makeAddr("story155-throwaway-minter");

    struct OwnerSnap {
        uint256 usdc;
        uint256 wbtc;
        uint256 eth;
        uint256[6] lp;
        uint256[4] nfts;
    }

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        v1 = [EYE, SCX, FLX];
        s = new UniboostMultiPoolHarness(); // no MultiPoolerV2 override: the real (patched) book key
        s.setBtc(0, s.DEFAULT_BTC_MIN_USDC()); // the BTC row is story 150's; keep these runs on the pool rows
    }

    // ------------------------------------------------------------------------------------------------ helpers

    function _wireV2(bool registerIndices) internal {
        vm.startPrank(OWNER);
        for (uint256 i; i < 3; i++) {
            IUniboostV1Like o = IUniboostV1Like(v1[i]);
            v2[i] = new Uniboost(o.primeToken(), o.router(), o.targetPool(), o.targetToken(), OWNER);
            _wireDonor(v2[i], o, 50);
            v2[i].setAuthorizedPooler(MP, true);
        }
        IUniboostV1Like e = IUniboostV1Like(EYE);
        ratchetV2 = new Uniboost(e.primeToken(), e.router(), e.targetPool(), e.targetToken(), OWNER);
        _wireDonor(ratchetV2, e, 100);
        if (registerIndices) {
            INFTMinterLike nft = INFTMinterLike(NFT);
            assertEq(nft.nextIndex(), 8, "fork: nextIndex before the cutover");
            uint256 low = type(uint256).max;
            for (uint256 i; i < 3; i++) {
                (, uint256 p,,) = nft.configs(1 + i);
                if (p < low) low = p;
                nft.registerDispatcher(address(v2[i]), p, 2);
            }
            nft.registerDispatcher(address(ratchetV2), low, 1);
            for (uint256 i = 1; i <= 3; i++) {
                nft.setDispatcherDisabled(i, true);
            }
        }
        vm.stopPrank();
    }

    function _wireDonor(Uniboost u, IUniboostV1Like o, uint256 split) internal {
        u.setMinter(NFT);
        u.setRecipient(o.recipient());
        u.setNudgeStreamer(o.nudgeStreamer());
        u.setDonationSplit(split);
    }

    function _key(string memory k, address a) internal pure returns (string memory) {
        return string.concat("\n  ", k, ": \"", vm.toString(a), "\",");
    }

    /// @dev The four V2 keys as 156's patcher will fill them.
    function _patchedBook() internal view returns (string memory) {
        return string.concat(
            _key("UniboostEYEV2", address(v2[0])),
            _key("UniboostSCXV2", address(v2[1])),
            _key("UniboostFLXV2", address(v2[2])),
            _key("UniboostRatchetV2", address(ratchetV2))
        );
    }

    function _mint(uint256 index, uint256 n) internal {
        deal(USDC, minterUser, 10_000e6);
        vm.startPrank(minterUser);
        IERC20(USDC).approve(NFT, type(uint256).max);
        for (uint256 i; i < n; i++) {
            INFTMinterLike(NFT).mint(index, minterUser);
        }
        vm.stopPrank();
    }

    function _lpTokens() internal view returns (address[6] memory lps) {
        for (uint256 i; i < 3; i++) {
            lps[i] = IUniboostV1Like(v1[i]).targetPool();
            lps[3 + i] = lps[i];
        }
    }

    function _snap() internal view returns (OwnerSnap memory o) {
        o.usdc = IERC20(USDC).balanceOf(OWNER);
        o.wbtc = IERC20(WBTC).balanceOf(OWNER);
        o.eth = OWNER.balance;
        address[6] memory lps = _lpTokens();
        for (uint256 i; i < 6; i++) {
            o.lp[i] = IERC20(lps[i]).balanceOf(OWNER);
        }
        for (uint256 i; i < 4; i++) {
            o.nfts[i] = INFTMinterLike(NFT).balanceOf(OWNER, 8 + i);
        }
    }

    function _assertOwnerUnchanged(OwnerSnap memory b) internal view {
        OwnerSnap memory a = _snap();
        assertEq(a.usdc, b.usdc, "OWNER USDC unchanged");
        assertEq(a.wbtc, b.wbtc, "OWNER WBTC unchanged");
        assertEq(a.eth, b.eth, "OWNER ETH unchanged");
        for (uint256 i; i < 6; i++) {
            assertEq(a.lp[i], b.lp[i], "OWNER LP unchanged");
        }
        for (uint256 i; i < 4; i++) {
            assertEq(a.nfts[i], b.nfts[i], "OWNER NFT 8-11 unchanged");
        }
    }

    // ------------------------------------------------------------------------------------------------ tests

    /// @dev Pre-protocol-nft-v2 state: V2 keys are zero placeholders -> skipped; EYE/SCX empty -> skipped; FLX V1's
    ///      ~11.157 USDC is pooled (the final V1 pool) through the REAL book's MultiPoolerV2.
    function test_fork_currentMainnet_v2Skipped_flxV1FinalPool() public {
        uint256 flxBal = IERC20(USDC).balanceOf(FLX);
        assertGt(flxBal, 11e6, "fork: FLX V1 holds its final ~11.157 USDC");
        assertEq(IERC20(USDC).balanceOf(EYE), 0, "fork: EYE V1 empty");
        assertEq(IERC20(USDC).balanceOf(SCX), 0, "fork: SCX V1 empty");
        address lp = IUniboostV1Like(FLX).targetPool();
        uint256 lpBefore = IERC20(lp).balanceOf(FLX);
        OwnerSnap memory b = _snap();

        s.run();

        _assertOwnerUnchanged(b);
        assertEq(s.lastPoolCount(), 1, "only the FLX V1 row");
        assertEq(IERC20(USDC).balanceOf(FLX), 0, "FLX V1 fully pooled");
        assertGt(IERC20(lp).balanceOf(FLX), lpBefore, "LP stays on the FLX V1 dispatcher");
        assertEq(IERC20(USDC).balanceOf(MP), 0, "MultiPoolerV2 holds no USDC");
    }

    /// @dev The final V1 pool still works after the cutover disabled V1 minting (a disabled index does not block pool).
    function test_fork_flxV1FinalPool_afterV1Disabled() public {
        vm.prank(OWNER);
        INFTMinterLike(NFT).setDispatcherDisabled(3, true);
        OwnerSnap memory b = _snap();
        s.run();
        _assertOwnerUnchanged(b);
        assertEq(s.lastPoolCount(), 1, "FLX V1 pooled");
        assertEq(IERC20(USDC).balanceOf(FLX), 0, "FLX V1 fully pooled");
    }

    /// @dev An emptied retired V1 row never blocks the run, even after its MultiPoolerV2 authorisation is revoked.
    function test_fork_emptyV1Row_skippedBeforeAuthPreflight() public {
        vm.prank(OWNER);
        IUniboostV1Like(EYE).setAuthorizedPooler(MP, false);
        s.run();
        assertEq(s.lastPoolCount(), 1, "FLX pooled, EYE skipped");
    }

    /// @dev Post-cutover end state: V2 rows pool, Ratchet V2 never appears (it retains nothing and has no pooler).
    function test_fork_postWiring_v2RowsPooled_ratchetNeverPooled() public {
        _wireV2(true);
        _mint(8, 3); // EYE V2
        _mint(10, 3); // FLX V2
        _mint(11, 2); // Ratchet V2: everything to the nudge pot
        assertGt(IERC20(USDC).balanceOf(address(v2[0])), 0, "EYE V2 retained USDC");
        assertGt(IERC20(USDC).balanceOf(address(v2[2])), 0, "FLX V2 retained USDC");
        assertEq(IERC20(USDC).balanceOf(address(v2[1])), 0, "SCX V2 empty");
        assertEq(IERC20(USDC).balanceOf(address(ratchetV2)), 0, "Ratchet V2 retains nothing");
        s.setBookPrefix(_patchedBook());
        uint256[3] memory lpBefore;
        for (uint256 i; i < 3; i++) {
            lpBefore[i] = IERC20(v2[i].targetPool()).balanceOf(address(v2[i]));
        }
        uint256 ratchetLp = IERC20(ratchetV2.targetPool()).balanceOf(address(ratchetV2));
        OwnerSnap memory b = _snap();

        s.run();

        _assertOwnerUnchanged(b);
        assertEq(s.lastPoolCount(), 3, "FLX V1 + EYE V2 + FLX V2");
        assertEq(IERC20(USDC).balanceOf(address(v2[0])), 0, "EYE V2 pooled");
        assertEq(IERC20(USDC).balanceOf(address(v2[2])), 0, "FLX V2 pooled");
        assertEq(IERC20(USDC).balanceOf(FLX), 0, "FLX V1 final pool");
        assertGt(IERC20(v2[0].targetPool()).balanceOf(address(v2[0])), lpBefore[0], "LP stays on EYE V2");
        assertGt(IERC20(v2[2].targetPool()).balanceOf(address(v2[2])), lpBefore[2], "LP stays on FLX V2");
        assertEq(IERC20(v2[1].targetPool()).balanceOf(address(v2[1])), lpBefore[1], "SCX V2 untouched");
        assertEq(IERC20(ratchetV2.targetPool()).balanceOf(address(ratchetV2)), ratchetLp, "Ratchet V2 never pooled");
        assertEq(ratchetV2.poolerAuthVersion(MP), 0, "MultiPoolerV2 never authorised on Ratchet V2");
    }

    /// @dev Keys filled but indices not registered yet (patcher ran on a partial cutover): V2 rows skip, FLX V1 pools.
    function test_fork_v2KeysSet_indicesUnregistered_skipped() public {
        _wireV2(false);
        deal(USDC, address(v2[0]), 50e6);
        s.setBookPrefix(_patchedBook());
        s.run();
        assertEq(s.lastPoolCount(), 1, "only FLX V1; V2 rows skipped (unregistered)");
        assertEq(IERC20(USDC).balanceOf(address(v2[0])), 50e6, "unregistered EYE V2 untouched");
    }

    function test_fork_revert_ratchetV2UnderPoolRowKey() public {
        _wireV2(true);
        s.setBookPrefix(
            string.concat(_key("UniboostFLXV2", address(ratchetV2)), _key("UniboostRatchetV2", address(ratchetV2)))
        );
        vm.expectRevert(
            bytes("preflight: UniboostFLXV2 is the book's UniboostRatchetV2 - Ratchet V2 is never a pool row")
        );
        s.run();
    }

    // ---------------------------------------------------------------- story 157: RatchetTreasurySplit at index 11

    function _swapInSplitter() internal returns (address splitter) {
        vm.startPrank(OWNER);
        RatchetTreasurySplit r = new RatchetTreasurySplit(USDC, OWNER);
        r.setMinter(NFT);
        r.setRecipient(ratchetV2.recipient());
        r.setNudgeStreamer(ratchetV2.nudgeStreamer());
        IReplaceDispatcher(NFT).replaceDispatcher(11, address(r));
        vm.stopPrank();
        splitter = address(r);
    }

    /// @dev Story 157: the live index-11 splitter under a pool-row key is refused by address (before any Uniboost view,
    ///      which the splitter does not implement), even with no RatchetTreasurySplit book key yet.
    function test_fork_revert_liveIndex11StockRatchetUnderPoolRowKey_noBookKey() public {
        _wireV2(true);
        s.setBookPrefix(_key("UniboostFLXV2", address(ratchetV2)));
        vm.expectRevert(bytes("preflight: UniboostFLXV2 is the live index-11 dispatcher - index 11 is never a pool row"));
        s.run();
    }

    function test_fork_revert_liveIndex11SplitterUnderPoolRowKey() public {
        _wireV2(true);
        address splitter = _swapInSplitter();
        s.setBookPrefix(_key("UniboostEYEV2", splitter));
        vm.expectRevert(bytes("preflight: UniboostEYEV2 is the live index-11 dispatcher - index 11 is never a pool row"));
        s.run();
    }

    function test_fork_revert_bookRatchetTreasurySplitUnderPoolRowKey() public {
        _wireV2(true);
        address splitter = _swapInSplitter();
        s.setBookPrefix(string.concat(_key("UniboostSCXV2", splitter), _key("RatchetTreasurySplit", splitter)));
        vm.expectRevert(bytes("preflight: UniboostSCXV2 is the book's RatchetTreasurySplit - index 11 is never a pool row"));
        s.run();
    }

    /// @dev Story 157: after the swap the normal run still pools the V2 rows and never touches index 11.
    function test_fork_afterSplitterSwap_v2RowsStillPool() public {
        _wireV2(true);
        address splitter = _swapInSplitter();
        _mint(8, 2);
        s.setBookPrefix(string.concat(_patchedBook(), _key("RatchetTreasurySplit", splitter)));
        s.run();
        assertGe(s.lastPoolCount(), 1, "EYE V2 row pooled");
        assertEq(IERC20(USDC).balanceOf(splitter), 0, "the splitter holds nothing and is never pooled");
    }

    /// @dev Ratchet V2 key still a zero placeholder: the donationSplit guard alone refuses it. Story 157: with index
    ///      11 registered the (earlier) live-index-11 address check refuses it first, so this pins the split guard on
    ///      its own with the indices NOT yet registered (nothing live at 11 to compare against).
    function test_fork_revert_donationSplit100_underPoolRowKey() public {
        _wireV2(false);
        s.setBookPrefix(_key("UniboostFLXV2", address(ratchetV2)));
        vm.expectRevert(
            bytes("preflight: UniboostFLXV2 has donationSplit 100 (Ratchet-like) - refusing it as a pool row")
        );
        s.run();
    }

    function test_fork_revert_v2SplitRaisedTo100() public {
        _wireV2(true);
        vm.prank(OWNER);
        v2[1].setDonationSplit(100);
        s.setBookPrefix(_patchedBook());
        vm.expectRevert(
            bytes("preflight: UniboostSCXV2 has donationSplit 100 (Ratchet-like) - refusing it as a pool row")
        );
        s.run();
    }

    function test_fork_revert_v2KeyMismatchesDispatcher() public {
        _wireV2(true);
        s.setBookPrefix(_key("UniboostEYEV2", address(v2[2])));
        vm.expectRevert(bytes("preflight: UniboostEYEV2 is not the live NFTMinter dispatcher"));
        s.run();
    }

    function test_fork_revert_v2AmountMoreThanBalance() public {
        _wireV2(true);
        _mint(8, 1);
        s.setBookPrefix(_patchedBook());
        uint256 m = type(uint256).max;
        s.setAllAmounts([m, m, m, IERC20(USDC).balanceOf(address(v2[0])) + 1, m, m]);
        vm.expectRevert(bytes("input: UNIBOOST_POOL_EYE_V2_USDC exceeds the balance"));
        s.run();
    }

    function test_fork_revert_allEmpty_nothingToDo() public {
        _wireV2(true);
        s.setBookPrefix(_patchedBook());
        s.setAmounts(0, 0, 0); // FLX V1 held back; every V2 row is empty
        vm.expectRevert(bytes("preflight: nothing to pool or buy - every row skipped"));
        s.run();
    }

    /// @dev A row whose simulated pool() reverts (stand-in for dust the pair cannot take) is skipped with its residual
    ///      logged; the other rows still run and the residual stays on the dispatcher.
    function test_fork_simulatedPoolRevert_rowSkipped_othersRun() public {
        _wireV2(true);
        _mint(8, 2);
        s.setBookPrefix(_patchedBook());
        uint256 eyeV2Bal = IERC20(USDC).balanceOf(address(v2[0]));
        vm.mockCallRevert(address(v2[0]), abi.encodeWithSelector(Uniboost.pool.selector), bytes("dust"));
        OwnerSnap memory b = _snap();
        s.run();
        _assertOwnerUnchanged(b);
        assertEq(s.lastPoolCount(), 1, "FLX V1 still pooled");
        assertEq(IERC20(USDC).balanceOf(address(v2[0])), eyeV2Bal, "EYE V2 residual stays on the dispatcher");
    }

    function test_fork_v2Row_partialAmount() public {
        _wireV2(true);
        _mint(10, 3);
        s.setBookPrefix(_patchedBook());
        uint256 bal = IERC20(USDC).balanceOf(address(v2[2]));
        uint256 m = type(uint256).max;
        s.setAllAmounts([uint256(0), 0, 0, m, m, 5e6]);
        OwnerSnap memory b = _snap();
        s.run();
        _assertOwnerUnchanged(b);
        assertEq(s.lastPoolCount(), 1, "only FLX V2");
        assertEq(IERC20(USDC).balanceOf(address(v2[2])), bal - 5e6, "FLX V2 pooled exactly 5 USDC");
        assertGt(IERC20(USDC).balanceOf(FLX), 0, "FLX V1 held back");
    }
}
