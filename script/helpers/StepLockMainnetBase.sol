// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {BatchNFTMinterNudgeDiscount} from "nft-staking/BatchNFTMinterNudgeDiscount.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {NudgePotForwarder} from "../../src/periphery/NudgePotForwarder.sol";
import {NudgeDiscountMainnetBase, IPauserV2ND, INudgeStreamerND} from "./NudgeDiscountMainnetBase.sol";

interface IUniV3PoolSL {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function factory() external view returns (address);
    function liquidity() external view returns (uint128);
}

interface IUniV3RouterSL {
    function factory() external view returns (address);
}

/**
 * @title StepLockMainnetBase  (phStaging2:142, sprint step-lock)
 * @notice Shared constants, address-book / progress-file readers and the post-cutover state assertion for:
 *           - `DeployMainnetStepLock`   (the cutover: preview / broadcast; its last assertion),
 *           - `VerifyStepLockMainnet`   (the read-only verifier, `step-lock:verify`).
 *         Extends story 119's `NudgeDiscountMainnetBase`, which supplies OWNER, the pinned book-checked addresses,
 *         the on-chain donor inventory, the OWNER balance invariant (extended here with WBTC) and the PauserV2
 *         health check. Design source: docs/NudgeLock/step-lock-plan.md (§4 cutover, §6 equalisation guard).
 *
 *         NAMING. In this file "old minter" is the nudge-discount minter the step-lock cutover retires,
 *         `0xD412...C42a` (book `NudgeDiscountBatchMinter`, `OLD_ND_MINTER`). The base's `OLD_MINTER` is the
 *         older `BatchNFTMinterMultiToken` 0x0683 (book `BatchNFTMinter`), which is a committed PauserV2 re-addition
 *         (story 140) and is NEVER touched by this cutover; the post-state only re-asserts its revived state.
 *
 *         PARAMETERS (D1, plan §5, adopted by phStaging2:141; each is a Configuration Safety value, sourced here):
 *           accepted indices 1/2/3, MAX_RESERVED_STEPS 10, MAX_PRICE_SPREAD_BPS 10, growth 2 bp for 1/2/3/5,
 *           index-5 route Uniswap V3 USDC/WBTC 0.3% pool via SwapRouter v1, `treasuryRecipient` unset,
 *           `NudgeStreamerV2.minRestart(USDC) = 1e6` (== the Lockable's hardcoded SWEEP_FLOOR_USDC, nft-staking:042),
 *           streams USDC/phUSD/Kendu 30 days (the live USDC stream reads 2,592,000 s on 2026-11-28),
 *           StepLockGate `relockCooldownHours` 1 (RELOCK_COOLDOWN_HOURS; nft-staking:046, relock-cooldown-plan R1/R5,
 *           no public batch needed between locks any more; the owner may tune it within 1-168 h via
 *           `SetRelockCooldownMainnet`).
 */
abstract contract StepLockMainnetBase is NudgeDiscountMainnetBase {
    // ---- book-checked (key names in comments) ----
    /// @dev Book `NudgeDiscountBatchMinter`: the nudge-discount minter this cutover freezes and retires (D5: its key
    ///      keeps this address so `nudge-discount:buy-and-burn` with BUY_AND_BURN_MINTER=old can drain it).
    address internal constant OLD_ND_MINTER = 0xD41235bC400BAEDD23aA416Db1F62c944981C42a;
    /// @dev Book `GatherWBTC`: the index-5 dispatcher replaced by `UsdcToWbtcAccumulator` (D5: key kept, retired).
    address internal constant GATHER_WBTC = 0xfd3775f2ccFB94b532B34B2B683e210bA4449880;
    /// @dev Book `WBTC`.
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;

    // ---- pinned only (plan §5 route; no book key) ----
    address internal constant UNI_V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564; // SwapRouter v1
    address internal constant UNI_V3_FACTORY = 0x1F98431c8aD98523631AE4a59f267346ea31F984;
    address internal constant UNI_V3_USDC_WBTC_POOL = 0x99ac8cA7087fA4A2A1FB6357269965A2014ABc35; // 0.3% tier
    uint24 internal constant WBTC_POOL_FEE = 3000;

    // ---- indices and D1 parameters ----
    uint256 internal constant STEP_INDEX = 4; // == DISPATCHER_INDEX (the nudge-discount NFT the lock reserves)
    uint256 internal constant WBTC_INDEX = 5;
    uint256 internal constant MAX_RESERVED_STEPS = 10;
    uint256 internal constant MAX_PRICE_SPREAD_BPS = 10;
    /// @dev StepLockGate constructor `relockCooldownHours_` (nft-staking:046). Source: docs/NudgeLock/relock-cooldown-plan.md
    ///      decisions R1/R5 (global relock cooldown in whole hours, 1 h at deploy; product owner, 2026-12-03). Read back
    ///      exactly at step 4 and by `_requireGateFresh`; `_requireGateEnabled` accepts any owner-tuned value in
    ///      [MIN_RELOCK_COOLDOWN_HOURS, MAX_RELOCK_COOLDOWN_HOURS] = [1, 168] (phStaging2:149).
    uint256 internal constant RELOCK_COOLDOWN_HOURS = 1;
    uint256 internal constant PROTOCOL_GROWTH_BPS = 2;
    uint256 internal constant USDC_MIN_RESTART = 1e6;
    /// @dev The gate's decimal normalisation (D8): USDC 6 dp price x 1e12 vs the USDS 18 dp step price.
    uint256 internal constant PRICE_SCALE = 1e12;

    // ---- progress / book keys ----
    string internal constant STEP_LOCK_PROGRESS_FILE = "server/deployments/progress.step-lock.1.json";
    string internal constant KEY_V2 = "NudgeStreamerV2";
    string internal constant KEY_LOCKABLE = "NudgeDiscountLockableBatchMinter";
    string internal constant KEY_GATE = "StepLockGate";
    string internal constant KEY_ACC = "UsdcToWbtcAccumulator";
    string internal constant KEY_FWD = "NudgePotForwarder";

    /// @dev NEW salt (story 142): the story-119 forwarder is bound to the V1 streamer and the old minter.
    bytes32 internal constant STEP_LOCK_FORWARDER_SALT = keccak256("phStaging2.story142.NudgePotForwarder.v1");

    /// @dev `UsdcToWbtcAccumulator` (via ATokenDispatcherV2) keeps its minter in an internal `_minter` with no
    ///      getter; `forge inspect UsdcToWbtcAccumulator storageLayout` puts it at slot 1, offset 0.
    uint256 internal constant ACC_MINTER_SLOT = 1;

    /// @dev Stages the progress file records for the two-run broadcast.
    string internal constant STAGE_AWAITING_DRAIN = "awaiting_drain";
    string internal constant STAGE_COMPLETE = "complete";

    struct StepLockAddrs {
        address v2;
        address minter;
        address gate;
        address acc;
    }

    // =====================================================================
    // Overrides of the 119 base
    // =====================================================================

    function _progressFile() internal view virtual override returns (string memory) {
        return STEP_LOCK_PROGRESS_FILE;
    }

    /// @notice The 119 watched set plus WBTC (index 5 accumulates it; OWNER must never receive any).
    function _watchedErc20s() internal view virtual override returns (address[] memory t) {
        address[] memory base = super._watchedErc20s();
        t = new address[](base.length + 1);
        for (uint256 i = 0; i < base.length; i++) {
            t[i] = base[i];
        }
        t[base.length] = _requireBook(_book(), "WBTC");
    }

    // =====================================================================
    // Book
    // =====================================================================

    /// @notice A step-lock book key (`address(0)` while it is the zero placeholder 141 added). Refuses a missing key.
    ///         `virtual` so fork tests can simulate the post-patch book.
    function _bookStepLock(string memory key) internal view virtual returns (address) {
        string memory book = _book();
        require(
            vm.indexOf(book, string.concat("\n  ", key, ": \"")) != type(uint256).max,
            string.concat("address book: no ", key, " key (phStaging2:141 adds the zero placeholder)")
        );
        return _bookAddress(book, key);
    }

    /// @notice The rows this cutover adds to 119's `_requireBookMatchesConstants`.
    function _requireStepLockBookConstants() internal view {
        string memory book = _book();
        require(
            _requireBook(book, "NudgeDiscountBatchMinter") == OLD_ND_MINTER,
            "address book NudgeDiscountBatchMinter != the old nudge-discount minter 0xD412 (D5: it must keep it)"
        );
        require(_requireBook(book, "GatherWBTC") == GATHER_WBTC, "address book GatherWBTC != pinned");
        require(_requireBook(book, "WBTC") == WBTC, "address book WBTC != pinned");
    }

    // =====================================================================
    // Progress file
    // =====================================================================

    function _progressAddr(string memory key) internal view returns (address) {
        string memory json = _progressJson();
        string memory path = string.concat(".contracts.", key, ".address");
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, path)) return address(0);
        return vm.parseJsonAddress(json, path);
    }

    function _progressString(string memory path) internal view returns (string memory) {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, path)) return "";
        return vm.parseJsonString(json, path);
    }

    function _progressUint(string memory path) internal view returns (uint256) {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, path)) return 0;
        return vm.parseJsonUint(json, path);
    }

    function _stepLockProgressCompleted() internal view returns (bool) {
        return keccak256(bytes(_progressString(".deploymentStatus"))) == keccak256("completed");
    }

    function _progressStage() internal view returns (string memory) {
        return _progressString(".stage");
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    // =====================================================================
    // Pot forwarder (bound to OWNER / NudgeStreamerV2 / the lockable minter)
    // =====================================================================

    function _slForwarderInitCode(address v2, address lockable) internal pure returns (bytes memory) {
        return
            abi.encodePacked(type(NudgePotForwarder).creationCode, abi.encode(OWNER, v2, lockable, USDC, PHUSD, KENDU));
    }

    function _slForwarderAddress(address v2, address lockable) internal pure returns (address) {
        return vm.computeCreate2Address(
            STEP_LOCK_FORWARDER_SALT, keccak256(_slForwarderInitCode(v2, lockable)), CREATE2_FACTORY
        );
    }

    // =====================================================================
    // Small readers
    // =====================================================================

    function _acceptedIndices() internal pure returns (uint256[] memory a) {
        a = new uint256[](3);
        a[0] = 1;
        a[1] = 2;
        a[2] = 3;
    }

    function _nft() internal pure returns (NFTMinterV2) {
        return NFTMinterV2(NFT_MINTER);
    }

    function _price(uint256 index) internal view returns (uint256 p) {
        (, p,,) = _nft().configs(index);
    }

    function _growth(uint256 index) internal view returns (uint256 g) {
        (,, g,) = _nft().configs(index);
    }

    function _dispatcher(uint256 index) internal view returns (address d) {
        (d,,,) = _nft().configs(index);
    }

    function _disabled(uint256 index) internal view returns (bool d) {
        (,,, d) = _nft().configs(index);
    }

    /// @notice The highest live USDC price among the accepted indices 1/2/3 (the equalisation target, plan §4.9).
    function _maxProtocolPrice() internal view returns (uint256 m) {
        for (uint256 i = 1; i <= 3; i++) {
            uint256 p = _price(i);
            if (p > m) m = p;
        }
    }

    function _accMinter(address acc) internal view returns (address) {
        return address(uint160(uint256(vm.load(acc, bytes32(ACC_MINTER_SLOT)))));
    }

    function _probe(address c, bytes4 sel) internal view returns (bool ok, address a) {
        return _probeAddress(c, sel);
    }

    /// @notice `(max - min) * 10_000 <= spreadBps * min` (the gate's `enable()` test) over the given prices.
    function _withinSpread(uint256[] memory prices, uint256 spreadBps) internal pure returns (bool, uint256, uint256) {
        uint256 mn = type(uint256).max;
        uint256 mx;
        for (uint256 i = 0; i < prices.length; i++) {
            if (prices[i] < mn) mn = prices[i];
            if (prices[i] > mx) mx = prices[i];
        }
        bool ok = mn > 0 && (mx - mn) * 10_000 <= spreadBps * mn;
        return (ok, mn, mx);
    }

    // =====================================================================
    // Route sanity (plan §5: the index-5 buy route)
    // =====================================================================

    function _requireWbtcRoute() internal view {
        IUniV3PoolSL pool = IUniV3PoolSL(UNI_V3_USDC_WBTC_POOL);
        require(pool.fee() == WBTC_POOL_FEE, "route: V3 pool fee != 3000");
        require(pool.factory() == UNI_V3_FACTORY, "route: V3 pool factory != Uniswap V3 factory");
        require(IUniV3RouterSL(UNI_V3_ROUTER).factory() == UNI_V3_FACTORY, "route: SwapRouter factory mismatch");
        address t0 = pool.token0();
        address t1 = pool.token1();
        require((t0 == WBTC && t1 == USDC) || (t0 == USDC && t1 == WBTC), "route: V3 pool is not USDC/WBTC");
        require(pool.liquidity() > 0, "route: V3 USDC/WBTC pool has no in-range liquidity");
    }

    // =====================================================================
    // Post-cutover state (the cutover's final assertion AND the verifier)
    // =====================================================================

    /// @notice NudgeStreamerV2 + the lockable minter, configured as plan §4.3 and the 040/041/042 items require.
    function _requireLockableConfigured(StepLockAddrs memory a) internal view {
        NudgeStreamerV2 v2 = NudgeStreamerV2(a.v2);
        BatchNFTMinterNudgeDiscountLockable m = BatchNFTMinterNudgeDiscountLockable(a.minter);
        require(a.v2.code.length > 0 && a.minter.code.length > 0, "post: V2 or lockable minter has no code");
        require(v2.owner() == OWNER, "post: NudgeStreamerV2 owner() != OWNER (the Ledger)");
        require(v2.minRestart(USDC) == USDC_MIN_RESTART, "post: V2 minRestart(USDC) != 1e6");
        require(m.SWEEP_FLOOR_USDC() == v2.minRestart(USDC), "post: lockable SWEEP_FLOOR_USDC != V2 minRestart(USDC)");
        require(m.owner() == OWNER, "post: lockable owner() != OWNER (the Ledger)");
        require(address(m.tokenMinter()) == NFT_MINTER, "post: lockable tokenMinter != NFTMinterV2");
        require(m.dispatcherIndex() == STEP_INDEX, "post: lockable dispatcherIndex != 4");
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            require(m.isNudgeToken(toks[i]), "post: lockable nudge token not whitelisted");
            (uint256 duration,,,) = v2.streams(a.minter, toks[i]);
            require(duration == _streamDuration(toks[i]), "post: V2 stream duration != 30 days");
        }
        require(address(m.discountToken()) == USDC, "post: lockable discountToken != USDC");
        require(m.discountPercent() == DISCOUNT_PERCENT, "post: lockable discountPercent != 50");
        require(m.burnPercent() == BURN_PERCENT, "post: lockable burnPercent != 100");
        require(m.nftStaker() == NFT_STAKER, "post: lockable nftStaker != NFTStaker");
        require(address(m.mintDebtHook()) == MINT_DEBT_HOOK, "post: lockable mintDebtHook != hook");
        require(address(m.psm()) == PSM && address(m.sUSDS()) == SUSDS, "post: lockable psm/sUSDS");
        require(m.router() == UNI_ROUTER && m.pair() == PAIR && m.phUSD() == PHUSD, "post: lockable swap route");
        require(m.buyerAuthVersion(OWNER) == m.authVersion(), "post: OWNER is not an authorised buyer on the lockable");
        require(m.maxFreePerBatch() == MAX_FREE_PER_BATCH, "post: lockable maxFreePerBatch != 50");
        require(m.overflowNFTsPerBoostPoint() == OVERFLOW_NFTS_PER_BOOST_POINT, "post: lockable perPoint != 3");
        require(m.maxBoost() == DAY1_MAX_BOOST, "post: lockable maxBoost != 0");
        require(m.boostDonationSafe(), "post: lockable boostDonationSafe() is false");
        require(m.nudgeStreamer() == a.v2, "post: lockable nudgeStreamer != NudgeStreamerV2");
        require(address(m.lockGate()) == a.gate, "post: lockable lockGate != StepLockGate");
        require(m.pauser() == PAUSER_V2, "post: lockable pauser() != PauserV2");
        require(IPauserV2ND(PAUSER_V2).isRegistered(a.minter), "post: lockable not registered with PauserV2");
        require(!m.paused(), "post: lockable is paused");
        require(_nft().authorizedMinters(a.minter), "post: lockable is not an authorised NFTMinterV2 minter");
    }

    /// @notice StepLockGate as D1 and plan §4.4 / §6 require, ENABLED.
    function _requireGateEnabled(StepLockAddrs memory a) internal view {
        StepLockGate g = StepLockGate(a.gate);
        require(a.gate.code.length > 0, "post: gate has no code");
        require(g.owner() == OWNER, "post: gate owner() != OWNER");
        require(address(g.minter()) == a.minter, "post: gate minter != lockable minter");
        require(address(g.nftMinter()) == NFT_MINTER, "post: gate nftMinter != NFTMinterV2");
        require(address(g.nftToken()) == NFT_MINTER, "post: gate nftToken != NFTMinterV2 (escrow ERC1155)");
        require(g.enabled(), "post: gate.enabled() is false");
        uint256[] memory acc = g.acceptedIndices();
        require(acc.length == 3, "post: gate accepts != 3 indices");
        require(g.acceptedIndex(1) && g.acceptedIndex(2) && g.acceptedIndex(3), "post: gate must accept 1/2/3");
        require(!g.acceptedIndex(WBTC_INDEX) && !g.acceptedIndex(STEP_INDEX), "post: gate accepts 4 or 5");
        require(g.maxReservedSteps() == MAX_RESERVED_STEPS, "post: gate maxReservedSteps != 10");
        require(g.maxPriceSpreadBps() == MAX_PRICE_SPREAD_BPS, "post: gate maxPriceSpreadBps != 10");
        require(g.pauser() == PAUSER_V2, "post: gate pauser() != PauserV2");
        require(IPauserV2ND(PAUSER_V2).isRegistered(a.gate), "post: gate not registered with PauserV2");
        require(!g.paused(), "post: gate is paused");
        require(_nft().authorizedBurners(a.gate), "post: gate is not an authorised NFTMinterV2 burner");
        // Relock cooldown (nft-staking:046, phStaging2:149): within the contract bounds, NOT exactly 1 h, because the
        // owner may tune it during beta (`step-lock:set-relock-cooldown:*`).
        uint256 cooldown = g.relockCooldownHours();
        require(
            cooldown >= g.MIN_RELOCK_COOLDOWN_HOURS() && cooldown <= g.MAX_RELOCK_COOLDOWN_HOURS(),
            "post: gate relockCooldownHours outside [MIN, MAX] (1-168)"
        );
        console.log("GATE|relockCooldownHours", cooldown);
        console.log("GATE|lockEndedAt / relockAllowedAt", g.lockEndedAt(), g.relockAllowedAt());
        _requireGateAccountingBalanced(g);
    }

    /// @notice Escrow invariant (nft-staking:043): for ids 1/2/3 (the accepted lock currencies) and 4/5 (never
    ///         accepted, so never held), `accounting(id)` returns `balance == escrow + pendingBurn + totalOwed`.
    ///         Holds at all times, with or without user locks.
    function _requireGateAccountingBalanced(StepLockGate g) internal view {
        for (uint256 id = 1; id <= WBTC_INDEX; id++) {
            (uint256 bal, uint256 accounted) = g.accounting(id);
            require(bal == accounted, string.concat("post: gate accounting unbalanced for id ", vm.toString(id)));
        }
    }

    /// @notice A FRESH escrow gate: no lock recorded (so none live), empty escrow, no pending burn, nothing owed and
    ///         no NFT held for ids 1-5, no lock ever ended (`lockEndedAt` 0, so no relock cooldown has ever run) and the
    ///         deploy-time relock cooldown (`relockCooldownHours == RELOCK_COOLDOWN_HOURS`). True right after deployment
    ///         until the first lock ends or the owner tunes the cooldown. CAVEAT (verifier, stage awaiting_drain):
    ///         `lockEndedAt` never resets, so once a lock ends, or the owner runs the setter, in the drain window this
    ///         check fails for good; run 2 moves the stage on (see docs/runbooks/step-lock-mainnet.md).
    function _requireGateFresh(StepLockAddrs memory a) internal view {
        StepLockGate g = StepLockGate(a.gate);
        (address holder,,) = g.lockInfo();
        require(holder == address(0), "post: gate has a recorded lock (expected a fresh deployment)");
        (uint256[] memory ids,) = g.escrow();
        require(ids.length == 0, "post: gate escrow is not empty");
        require(g.pendingBurnIndices().length == 0, "post: gate has pending burns");
        // nft-staking:046: a fresh gate has never ended a lock and still carries the deploy-time cooldown.
        require(g.lockEndedAt() == 0, "post: gate lockEndedAt set on a fresh deployment (a lock has ended)");
        require(
            g.relockCooldownHours() == RELOCK_COOLDOWN_HOURS,
            "post: gate relockCooldownHours != RELOCK_COOLDOWN_HOURS (1) on a fresh deployment"
        );
        for (uint256 id = 1; id <= WBTC_INDEX; id++) {
            (uint256 bal, uint256 accounted) = g.accounting(id);
            require(bal == 0 && accounted == 0, string.concat("post: fresh gate holds or owes id ", vm.toString(id)));
        }
    }

    /// @notice Index 5 on USDC (plan §4.8 / §4.12). `requireEqualNow`: the cutover's own end state, where indices 1-3
    ///         and 5 must carry exactly the equalised price. The verifier passes false (later mints move prices) and
    ///         checks equality at the cutover block instead.
    function _requireIndex5Converted(StepLockAddrs memory a, bool requireEqualNow) internal view {
        UsdcToWbtcAccumulator acc = UsdcToWbtcAccumulator(a.acc);
        require(_dispatcher(WBTC_INDEX) == a.acc, "post: configs(5).dispatcher != UsdcToWbtcAccumulator");
        require(_nft().dispatcherToIndex(a.acc) == WBTC_INDEX, "post: dispatcherToIndex(acc) != 5");
        require(_nft().tokenIdToDispatcher(WBTC_INDEX) == a.acc, "post: tokenIdToDispatcher(5) != acc");
        require(acc.primeToken() == USDC, "post: index-5 primeToken() != USDC");
        require(acc.targetToken() == WBTC, "post: accumulator targetToken != WBTC");
        require(acc.router() == UNI_V3_ROUTER && acc.poolFee() == WBTC_POOL_FEE, "post: accumulator route");
        require(acc.owner() == OWNER, "post: accumulator owner() != OWNER");
        require(_accMinter(a.acc) == NFT_MINTER, "post: accumulator minter != NFTMinterV2 (mint(5) would brick)");
        require(acc.treasuryRecipient() == address(0), "post: accumulator treasuryRecipient != 0 (D1: unset)");
        require(acc.buyerAuthVersion(OWNER) == acc.authVersion(), "post: OWNER not an authorised accumulator buyer");
        require(!IPauserV2ND(PAUSER_V2).isRegistered(a.acc), "post: accumulator registered on PauserV2 (D4: never)");
        require(_growth(WBTC_INDEX) == PROTOCOL_GROWTH_BPS, "post: index 5 growth != 2 bp");
        require(!_disabled(WBTC_INDEX), "post: index 5 is disabled");
        if (requireEqualNow) {
            uint256 p5 = _price(WBTC_INDEX);
            for (uint256 i = 1; i <= 3; i++) {
                require(_price(i) == p5, "post: index 5 price != the equalised protocol price");
            }
        }
    }

    /// @notice The protocol prices 1/2/3 (and index 5) within the gate tolerance, and the normalised step price
    ///         above their max, on the given price reads.
    function _requirePricesGuarded(uint256[4] memory p123and5, uint256 stepPrice, string memory where) internal pure {
        uint256[] memory prot = new uint256[](3);
        prot[0] = p123and5[0];
        prot[1] = p123and5[1];
        prot[2] = p123and5[2];
        (bool ok, uint256 mn, uint256 mx) = _withinSpread(prot, MAX_PRICE_SPREAD_BPS);
        require(ok, string.concat(where, ": protocol prices 1/2/3 not within maxPriceSpreadBps"));
        require(stepPrice > mx * PRICE_SCALE, string.concat(where, ": step price not above the max protocol price"));
        uint256[] memory with5 = new uint256[](4);
        for (uint256 i = 0; i < 4; i++) {
            with5[i] = p123and5[i];
        }
        (ok,,) = _withinSpread(with5, MAX_PRICE_SPREAD_BPS);
        require(ok, string.concat(where, ": index 5 price not equal (within maxPriceSpreadBps) to the protocol price"));
        console.log(string.concat("PRICES|", where, "|min / max protocol (6dp)"), mn, mx);
        console.log(string.concat("PRICES|", where, "|index 5 / step (18dp)"), p123and5[3], stepPrice);
    }

    /// @notice Every donor of the lockable minter, derived on chain (never assumed), deposits through V2.
    function _requireDonorsOnV2(StepLockAddrs memory a) internal view {
        Donor[] memory live = _donorInventory(a.minter);
        _printInventory("DONOR_LOCKABLE", live);
        require(live.length > 0, "post: no donor targets the lockable minter");
        for (uint256 i = 0; i < live.length; i++) {
            (bool ok, address s) = _probe(live[i].addr, bytes4(keccak256("nudgeStreamer()")));
            require(ok, string.concat("post: donor ", live[i].label, " has no nudgeStreamer()"));
            require(s != NUDGE_STREAMER, string.concat("post: donor ", live[i].label, " still on the old streamer"));
            require(s == a.v2, string.concat("post: donor ", live[i].label, " nudgeStreamer != NudgeStreamerV2"));
        }
        Donor[] memory stale = _donorInventory(OLD_ND_MINTER);
        _printInventory("STALE_DONOR", stale);
        require(stale.length == 0, "post: a donor still targets the old nudge-discount minter");
    }

    /// @notice The old nudge-discount minter is frozen (D6: `pauser() != PauserV2 && !isRegistered`, paused) and, when
    ///         `retired`, has no free-mint power, no reserve and no authorised buyer. Its V1 buffers are released.
    function _requireOldNdFrozen(bool retired) internal view {
        BatchNFTMinterNudgeDiscount old = BatchNFTMinterNudgeDiscount(OLD_ND_MINTER);
        require(old.pauser() != PAUSER_V2, "post: old minter pauser() is still PauserV2");
        require(!IPauserV2ND(PAUSER_V2).isRegistered(OLD_ND_MINTER), "post: old minter still registered on PauserV2");
        require(old.paused(), "post: old minter is not paused");
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            (, uint256 buffer,,) = INudgeStreamerND(NUDGE_STREAMER).streams(OLD_ND_MINTER, toks[i]);
            require(buffer == 0, "post: old minter still has a NudgeStreamer (V1) buffer");
        }
        uint256 reserve = old.pendingBuyUSDC();
        require(
            IERC20(USDC).balanceOf(OLD_ND_MINTER) == reserve, "post: old minter holds unreserved USDC (not migrated)"
        );
        require(IERC20(PHUSD).balanceOf(OLD_ND_MINTER) == 0, "post: old minter still holds phUSD");
        require(IERC20(KENDU).balanceOf(OLD_ND_MINTER) == 0, "post: old minter still holds Kendu");
        console.log("OLD_ND|pendingBuyUSDC", reserve);
        console.log("OLD_ND|pendingStakerPhUSD", old.pendingStakerPhUSD());
        if (retired) {
            require(reserve == 0, "post: old minter retired with a non-zero pendingBuyUSDC");
            require(!_nft().authorizedMinters(OLD_ND_MINTER), "post: old minter is still an authorised NFT minter");
            require(old.buyerAuthVersion(OWNER) != old.authVersion(), "post: old minter authVersion not incremented");
        }
    }

    /// @notice The forwarder (if one was deployed) is bound to OWNER / V2 / the lockable minter and is empty.
    function _requireSlForwarderEmpty(StepLockAddrs memory a) internal view {
        address f = _slForwarderAddress(a.v2, a.minter);
        if (f.code.length == 0) {
            console.log("POT_FORWARDER|not deployed (nothing was migrated through it):", f);
            return;
        }
        NudgePotForwarder fw = NudgePotForwarder(f);
        require(
            fw.operator() == OWNER && fw.streamer() == a.v2 && fw.recipient() == a.minter, "post: forwarder binding"
        );
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            require(IERC20(toks[i]).balanceOf(f) == 0, "post: forwarder still holds a nudge token");
            require(IERC20(toks[i]).allowance(f, a.v2) == 0, "post: forwarder V2 allowance != 0");
            require(IERC20(toks[i]).allowance(OWNER, f) == 0, "post: OWNER has an allowance to the forwarder");
        }
        console.log("POT_FORWARDER|empty|", f);
    }

    /// @notice The whole post-cutover state. `retired`: step 11 has run (false only in the awaiting-drain stage).
    function _requireStepLockState(StepLockAddrs memory a, bool retired, bool requireEqualNow) internal view {
        _requireLockableConfigured(a);
        _requireGateEnabled(a);
        _requireIndex5Converted(a, requireEqualNow);
        _requireDonorsOnV2(a);
        _requireOldNdFrozen(retired);
        _requireSlForwarderEmpty(a);
        // 0x0683 is never touched: it must still be in its committed (revived, story 140) state.
        _requireOldMinterState();
        _requirePauserHealthClean("post");
        console.log("STEP_LOCK_STATE|OK|retired", retired ? "true" : "false (awaiting drain)");
    }
}
