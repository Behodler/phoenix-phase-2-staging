// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {
    ProtocolNftV2MainnetBase,
    DeployMainnetProtocolNftV2,
    IPNV2NFTMinter,
    IPNV2Gate,
    IPNV2Streamer,
    IPNV2Lockable,
    IPNV2ViewRouter,
    IPNV2MintPageView,
    IPNV2Metadata
} from "./DeployMainnetProtocolNftV2.s.sol";

/// @dev The NFTMinterV2 write this swap makes (the rest of the surface is IPNV2NFTMinter).
interface IRTSNFTMinter {
    function replaceDispatcher(uint256 index, address newDispatcher) external;
}

/**
 * @title RatchetTreasurySplitMainnetBase  (phStaging2:157, epic ratchet-treasury-split)
 * @notice Shared config, resolution and end-state assertions of the Ratchet V2 treasury-split swap and its verifier.
 *         Builds on the protocol-nft-v2 base (phStaging2:156): every pinned address there is re-checked against the
 *         hand-maintained book `server/deployments/mainnet-addresses.ts` before anything runs.
 *
 *         CONFIG (both read from the environment; nothing is defaulted on the broadcast key):
 *           RATCHET_SPLIT_TREASURY   - the treasury Safe, or the literal `none` for TREASURY-UNSET MODE.
 *           RATCHET_SPLIT_NUDGE_SPLIT - percent (0..100) of each Ratchet V2 mint that goes to the nudge pot; the rest
 *                                      goes to the treasury (25 -> 25% pot / 75% treasury). Required with a treasury;
 *                                      in treasury-unset mode it must be unset or 100.
 *         `_requireConfig` refuses: a zero treasury, the OWNER Ledger, an address with no code (an EOA or an exchange
 *         deposit address), any protocol contract this swap wires, and a split above 100.
 *
 *         TREASURY-UNSET MODE deploys and swaps with the contract defaults (split 100, treasury 0): index 11 keeps
 *         sending 100% to the pot exactly as the stock Ratchet V2 does, so the swap can land before the Safe exists.
 *         Turning the split on later is two OWNER calls on the splitter (`setTreasury`, then `setNudgeSplit`), made by
 *         re-running this script in treasury mode: it adopts the booked splitter and sends only those two.
 */
abstract contract RatchetTreasurySplitMainnetBase is ProtocolNftV2MainnetBase {
    /// @dev The book key of the new dispatcher. `UniboostRatchetV2` keeps pointing at the RETIRED stock Uniboost
    ///      (story 156's end-state checks and UniboostMultiPool's Ratchet-V2 refusal read it).
    string internal constant KEY_SPLIT = "RatchetTreasurySplit";
    /// @dev The stock Ratchet V2 split this swap replaces (protocol-nft-v2 D1).
    uint256 internal constant STOCK_RATCHET_V2_SPLIT = 100;

    struct SplitConfig {
        address treasury; // address(0) = treasury-unset mode
        uint256 nudgeSplit;
    }

    /// @dev Index 11 before the swap.
    struct Snapshot {
        address oldRatchetV2;
        uint256 price;
        uint256 growth;
        bool disabled;
    }

    // ------------------------------------------------------------------ config

    /// @dev `virtual` so a fork harness can pin it without touching the process environment.
    function _splitConfig() internal view virtual returns (SplitConfig memory c) {
        string memory raw = vm.envString("RATCHET_SPLIT_TREASURY");
        if (keccak256(bytes(raw)) == keccak256("none")) {
            c.nudgeSplit = vm.envOr("RATCHET_SPLIT_NUDGE_SPLIT", STOCK_RATCHET_V2_SPLIT);
        } else {
            c.treasury = vm.parseAddress(raw);
            c.nudgeSplit = vm.envUint("RATCHET_SPLIT_NUDGE_SPLIT");
        }
    }

    /// @notice Configuration Safety gate for the treasury and the split.
    function _requireSplitConfig(SplitConfig memory c) internal view {
        require(c.nudgeSplit <= 100, "config: RATCHET_SPLIT_NUDGE_SPLIT > 100");
        if (c.treasury == address(0)) {
            require(
                c.nudgeSplit == STOCK_RATCHET_V2_SPLIT,
                "config: treasury-unset mode requires RATCHET_SPLIT_NUDGE_SPLIT unset or 100"
            );
            return;
        }
        require(c.treasury != OWNER, "config: RATCHET_SPLIT_TREASURY is the OWNER Ledger - never");
        require(
            c.treasury.code.length > 0,
            "config: RATCHET_SPLIT_TREASURY has no code - it must be the treasury Safe, never an EOA or exchange"
        );
        address[7] memory wired =
            [NFT_MINTER, LOCKABLE_MINTER, NUDGE_STREAMER_V2, STEP_LOCK_GATE, MULTI_POOLER_V2, USDC, PHUSD];
        for (uint256 i; i < wired.length; i++) {
            require(c.treasury != wired[i], "config: RATCHET_SPLIT_TREASURY is a protocol contract");
        }
    }

    // ------------------------------------------------------------------ resolution

    /// @notice The (lockable, USDC) stream exists and USDC is whitelisted. `registerStream` is NEVER called.
    function _requireStreamReady() internal view {
        (uint256 duration,,,) = IPNV2Streamer(NUDGE_STREAMER_V2).streams(LOCKABLE_MINTER, USDC);
        require(duration > 0, "preflight: (lockable, USDC) stream not registered on NudgeStreamerV2");
        require(IPNV2Lockable(LOCKABLE_MINTER).isNudgeToken(USDC), "preflight: USDC not whitelisted on lockable");
    }

    /// @notice The retired / to-be-retired stock Ratchet V2: the book's UniboostRatchetV2 when set, else whatever sits
    ///         at index 11 (the protocol-nft-v2 cutover broadcast but not yet patched). Required to be the stock
    ///         shape: OWNER's, split 100, USDC prime, lockable recipient, NudgeStreamerV2.
    function _resolveOldRatchetV2(address splitter) internal view returns (address old) {
        old = _bookAddress(_book(), KEY_RATCHET_V2);
        address at11 = _dispatcherAt(RATCHET_V2_INDEX);
        if (old == address(0)) {
            require(
                at11 != splitter || splitter == address(0),
                "preflight: index 11 is already the splitter but book UniboostRatchetV2 is zero - run the protocol-nft-v2 patcher"
            );
            old = at11;
        } else if (at11 != splitter || splitter == address(0)) {
            require(at11 == old, "preflight: index 11 is neither book UniboostRatchetV2 nor the splitter");
        }
        require(old != address(0) && old.code.length > 0, "preflight: Ratchet V2 has no code");
        Uniboost u = Uniboost(old);
        require(u.owner() == OWNER, "preflight: Ratchet V2 owner != OWNER");
        require(
            u.donationSplit() == STOCK_RATCHET_V2_SPLIT, "preflight: Ratchet V2 is not the stock split-100 Uniboost"
        );
        require(u.primeToken() == USDC, "preflight: Ratchet V2 prime != USDC");
        require(u.recipient() == LOCKABLE_MINTER, "preflight: Ratchet V2 recipient != lockable minter");
        require(u.nudgeStreamer() == NUDGE_STREAMER_V2, "preflight: Ratchet V2 streamer != NudgeStreamerV2");
    }

    // ------------------------------------------------------------------ end state (shared with the verifier)

    /// @notice The post-swap state. `expected` is the pre-swap snapshot (the verifier passes the live price with the
    ///         Ratchet V2 growth and `disabled = false`). Reverts with the first violation.
    function _requireSplitEndState(address splitter, Snapshot memory expected, SplitConfig memory c) internal view {
        IPNV2NFTMinter nft = IPNV2NFTMinter(NFT_MINTER);
        RatchetTreasurySplit r = RatchetTreasurySplit(splitter);
        require(splitter != address(0) && splitter.code.length > 0, "end state: RatchetTreasurySplit has no code");

        // 1. Index 11 is the splitter with the pre-swap price / growth / disabled.
        (address at, uint256 p, uint256 g, bool dis) = nft.configs(RATCHET_V2_INDEX);
        require(at == splitter, "end state: configs(11).dispatcher != RatchetTreasurySplit");
        require(p == expected.price, "end state: index 11 price moved");
        require(g == expected.growth, "end state: index 11 growth moved");
        require(dis == expected.disabled, "end state: index 11 disabled flag moved");
        require(nft.dispatcherToIndex(splitter) == RATCHET_V2_INDEX, "end state: splitter dispatcherToIndex != 11");
        require(nft.dispatcherToIndex(expected.oldRatchetV2) == 0, "end state: old Ratchet V2 still indexed");
        require(nft.nextIndex() == NEXT_INDEX_AFTER, "end state: NFTMinterV2.nextIndex() != 12 (an index was added)");

        // 2. The splitter's wiring.
        require(
            address(r.hook()).codehash == _defaultHookCodehash(), "end state: splitter hook is not DefaultDispatchHook"
        );
        require(r.owner() == OWNER, "end state: splitter owner != OWNER");
        require(_dispatcherMinter(splitter) == NFT_MINTER, "end state: splitter minter != NFTMinterV2");
        require(r.primeToken() == USDC, "end state: splitter prime != USDC");
        require(r.recipient() == LOCKABLE_MINTER, "end state: splitter recipient != lockable minter");
        require(r.nudgeStreamer() == NUDGE_STREAMER_V2, "end state: splitter streamer != NudgeStreamerV2");
        require(r.treasury() == c.treasury, "end state: splitter treasury != configured");
        require(r.nudgeSplit() == c.nudgeSplit, "end state: splitter nudgeSplit != configured");
        require(r.treasury() != OWNER && r.treasury() != r.owner(), "end state: treasury is the owner");
        require(!r.paused(), "end state: splitter is paused");
        require(IERC20(USDC).balanceOf(splitter) == 0, "end state: splitter holds USDC");

        // 3. The carried-over consumers.
        require(
            IPNV2Gate(STEP_LOCK_GATE).acceptedIndex(RATCHET_V2_INDEX), "end state: StepLockGate no longer accepts 11"
        );
        require(IPNV2Gate(STEP_LOCK_GATE).enabled(), "end state: StepLockGate is not enabled");
        address view_ = IPNV2ViewRouter(VIEW_ROUTER).pages(MINT_PAGE);
        require(view_.code.length > 0, "end state: ViewRouter mint page has no code");
        // Probe with an address that holds USDC, so the row's balance field proves the row resolves the splitter's
        // primeToken() (USDC) rather than some other token.
        uint256[] memory data = IPNV2MintPageView(view_).getData(NUDGE_STREAMER_V2);
        require(data.length == 63, "end state: MintPageView.getData length != 63");
        require(data[57 + 5] == RATCHET_V2_INDEX, "end state: MintPageView row 11 index");
        require(data[57 + 1] == p, "end state: MintPageView row 11 price != configs(11)");
        require(
            data[57 + 3] == IERC20(USDC).balanceOf(NUDGE_STREAMER_V2),
            "end state: MintPageView row 11 does not resolve the splitter's primeToken() (USDC)"
        );

        // 4. The retired stock Ratchet V2 holds nothing (split 100 never retained anything).
        require(IERC20(USDC).balanceOf(expected.oldRatchetV2) == 0, "end state: old Ratchet V2 holds USDC");

        // 5. V1 minting stays off.
        require(_disabled(EYE_V1_INDEX), "end state: index 1 (EYE V1) mintable");
        require(_disabled(SCX_V1_INDEX), "end state: index 2 (SCX V1) mintable");
        require(_disabled(FLX_V1_INDEX), "end state: index 3 (FLX V1) mintable");
        require(_disabled(RATCHET_V1_INDEX), "end state: index 7 (Ratchet V1) mintable");
    }
}

/**
 * @title SwapRatchetV2TreasurySplitMainnet  (phStaging2:157, epic ratchet-treasury-split)
 * @notice Replaces the stock Ratchet V2 Uniboost (`donationSplit = 100`) at NFTMinterV2 index 11 with
 *         `RatchetTreasurySplit` (yield-claim-nft:058), which splits each mint between the nudge pot and the
 *         treasury Safe by `nudgeSplit`. Route B of the story: a post-cutover `replaceDispatcher(11, splitter)`;
 *         the protocol-nft-v2 cutover script (story 156) is untouched. Runbook:
 *         `docs/runbooks/ratchet-v2-treasury-split.md`. Every transaction is sent by OWNER (the Ledger), in order:
 *
 *  0. Preflight (no tx): book == pins (story-156 base) + the `RatchetTreasurySplit` key exists; config gate; index 11
 *     registered; the (lockable, USDC) stream registered and USDC whitelisted (NEVER `registerStream`: it resets the
 *     stream window); the old Ratchet V2 is the stock split-100 Uniboost; index 11 price / growth / disabled snapshot.
 *  1. `new RatchetTreasurySplit(USDC, OWNER)` - unless one is adopted (book key, or RATCHET_SPLIT_ADOPT to resume
 *     after a partial broadcast).
 *  2. `setMinter(NFTMinterV2)`, `setRecipient(lockable minter)`, `setNudgeStreamer(NudgeStreamerV2)`.
 *  3. Treasury mode only: `setTreasury(treasury)` then `setNudgeSplit(split)`.
 *  4. `setMetadata` copied from the old Ratchet V2 (only when it differs; empty on mainnet, so none expected).
 *  5. `NFTMinterV2.replaceDispatcher(11, splitter)` LAST, once the splitter is fully wired. Index 11 keeps its price,
 *     growth and disabled flag; StepLockGate acceptance, RatchetV2BatchNFTMinter and the MintPageView row are all
 *     index-based and carry over. No PauserV2 work: ATokenDispatcherV2 dispatchers have no pauser (story 156 D4).
 *
 *  NO FUNDS MOVE TO OWNER. OWNER's ETH (must not rise), USDC, WBTC, phUSD and NFTMinterV2 ids 0..11 are asserted
 *  EXACTLY unchanged after EVERY transaction (`_begin`/`_end`), and again at the end.
 *
 *  INDEX 11 NOT LIVE YET (protocol-nft-v2 not broadcast, `nextIndex() <= 11`): the broadcast refuses; a preview
 *  logs SKIP and sends nothing, unless RATCHET_SPLIT_PREVIEW_WITH_CUTOVER=true, which first runs the protocol-nft-v2
 *  cutover PREVIEW on the same fork and then previews the swap on top of it (preview only; refused on broadcast).
 *
 *  IDEMPOTENT. Every step is skipped when already done on-chain, so a re-run after a partial broadcast only sends
 *  what is missing, and a re-run in treasury mode after a treasury-unset swap sends only the two treasury calls.
 *
 * Preview:   npm run ratchet-treasury-split:preview     (PREVIEW_MODE=true: OWNER prank on a fork, nothing signed)
 * Broadcast: npm run ratchet-treasury-split:broadcast   (THE HUMAN ONLY, Ledger m/44'/60'/46'/0/0; never by a story)
 * Verify:    npm run ratchet-treasury-split:verify      (read-only)
 */
contract SwapRatchetV2TreasurySplitMainnet is RatchetTreasurySplitMainnetBase {
    /// @dev 1 CREATE (the splitter, which also CREATEs its DefaultDispatchHook) + up to 6 calls. Generous: the
    ///      measured fork figure is logged by `test_fork_gasBudget`. `_requiredOwnerEth` adds 20%.
    uint256 internal constant SWAP_GAS_BUDGET = 6_000_000;
    uint256 internal constant PREVIEW_DEFAULT_GAS_PRICE_WEI = 300_000_000;

    RatchetTreasurySplit public splitter;
    address public oldRatchetV2;
    uint256 public txCount;
    uint256 public ownerInvariantChecks;
    bool public skippedNotLive;
    bool public ranCutoverPreview;

    bool internal isPreview;
    string internal currentStep;

    struct OwnerSnapshot {
        uint256 eth;
        uint256 usdc;
        uint256 wbtc;
        uint256 phusd;
        uint256[12] nfts;
    }

    OwnerSnapshot internal ownerBefore;

    error OwnerBalanceChanged(string stage, address asset, uint256 id, uint256 before, uint256 afterBal);

    function run() external {
        console.log("=================================================");
        console.log("  RATCHET V2 -> TREASURY SPLIT SWAP - MAINNET (phStaging2:157)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        isPreview = _previewModeFromEnv();
        console.log(isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed)" : "Mode: BROADCAST (Ledger)");
        if (!isPreview) require(_sender() == OWNER, "broadcast sender must be OWNER (--sender + Ledger)");

        SplitConfig memory c = _splitConfig();
        _requireSplitConfig(c);
        _requireBookMatchesConstants();
        _requireBookKeyPresent(_book(), KEY_SPLIT);
        if (c.treasury == address(0)) {
            console.log("CONFIG|TREASURY-UNSET MODE: split 100, treasury 0 (100% to the nudge pot, as today)");
        } else {
            console.log("CONFIG|treasury:", c.treasury);
            console.log("CONFIG|nudgeSplit (percent to the pot; rest to the treasury):", c.nudgeSplit);
        }

        if (IPNV2NFTMinter(NFT_MINTER).nextIndex() <= RATCHET_V2_INDEX) {
            if (isPreview && _previewWithCutoverFromEnv()) {
                console.log("Index 11 not live: running the protocol-nft-v2 cutover PREVIEW first (fork only)");
                _runCutoverPreview();
                ranCutoverPreview = true;
                require(IPNV2NFTMinter(NFT_MINTER).nextIndex() > RATCHET_V2_INDEX, "cutover preview did not add 11");
            } else {
                require(
                    isPreview, "index 11 (Ratchet V2) is not registered: broadcast the protocol-nft-v2 cutover first"
                );
                skippedNotLive = true;
                console.log("SKIP|index 11 (Ratchet V2) not registered on NFTMinterV2: protocol-nft-v2 not broadcast.");
                console.log("SKIP|Nothing to preview. Set RATCHET_SPLIT_PREVIEW_WITH_CUTOVER=true to preview on top of");
                console.log("SKIP|a simulated cutover. Transactions sent (or simulated): 0");
                return;
            }
        }

        _adopt();
        oldRatchetV2 = _resolveOldRatchetV2(address(splitter));
        _requireStreamReady();
        (, uint256 p, uint256 g, bool dis) = IPNV2NFTMinter(NFT_MINTER).configs(RATCHET_V2_INDEX);
        Snapshot memory snap = Snapshot({oldRatchetV2: oldRatchetV2, price: p, growth: g, disabled: dis});
        require(g == RATCHET_V2_GROWTH_BPS, "preflight: index 11 growth is not the Ratchet V2 1 bp");
        _requireSanePrice(p, "Ratchet V2");
        console.log("SNAPSHOT|index 11 price (6dp) / growth bps:", p, g);
        console.log("SNAPSHOT|old Ratchet V2:", oldRatchetV2);

        _snapshotOwnerBalances();
        if (isPreview) _logOwnerEthBudget();
        else _requireBroadcastBudget();

        _step1_deploy();
        _step2_wire();
        _step3_treasury(c);
        _step4_metadata();
        _step5_replace();

        _requireSplitEndState(address(splitter), snap, c);
        _assertOwnerBalancesUnchanged("final");

        console.log("RatchetTreasurySplit    :", address(splitter));
        console.log("Transactions sent (or simulated):", txCount);
        console.log("OWNER invariant checks:", ownerInvariantChecks);
        if (txCount == 0) console.log("Nothing to do: swap complete, no transaction sent (idempotent).");
        if (isPreview) console.log("PREVIEW: nothing broadcast. The splitter address above is fork-local.");
        else console.log("Next: node scripts/patch-mainnet-addresses-ratchet-treasury-split.js, then :verify");
    }

    // ------------------------------------------------------------------ adoption

    function _adopt() internal {
        address booked = _bookAddress(_book(), KEY_SPLIT);
        address given = _adoptFromEnv();
        if (booked != address(0) && given != address(0)) {
            require(booked == given, "adopt: RATCHET_SPLIT_ADOPT != book RatchetTreasurySplit");
        }
        address a = booked != address(0) ? booked : given;
        if (a == address(0)) return;
        require(a.code.length > 0, "adopt: RatchetTreasurySplit has no code (pending or never landed?)");
        RatchetTreasurySplit r = RatchetTreasurySplit(a);
        require(r.owner() == OWNER, "adopt: RatchetTreasurySplit owner != OWNER");
        require(r.primeToken() == USDC, "adopt: RatchetTreasurySplit prime != USDC");
        uint256 idx = IPNV2NFTMinter(NFT_MINTER).dispatcherToIndex(a);
        require(idx == 0 || idx == RATCHET_V2_INDEX, "adopt: RatchetTreasurySplit is registered at another index");
        splitter = r;
        console.log("ADOPTED|RatchetTreasurySplit", a);
    }

    // ------------------------------------------------------------------ steps

    function _step1_deploy() internal {
        console.log("\n=== Step 1: deploy RatchetTreasurySplit(USDC, OWNER) ===");
        if (address(splitter) != address(0)) return;
        _begin("1.deploy RatchetTreasurySplit");
        splitter = new RatchetTreasurySplit(USDC, OWNER);
        _end();
        require(splitter.owner() == OWNER && splitter.primeToken() == USDC, "step 1: constructor args");
        console.log("RatchetTreasurySplit deployed:", address(splitter));
    }

    function _step2_wire() internal {
        console.log("\n=== Step 2: setMinter / setRecipient / setNudgeStreamer ===");
        if (_dispatcherMinter(address(splitter)) != NFT_MINTER) {
            _begin("2.setMinter(NFTMinterV2)");
            splitter.setMinter(NFT_MINTER);
            _end();
        }
        if (splitter.recipient() != LOCKABLE_MINTER) {
            _begin("2.setRecipient(lockable minter)");
            splitter.setRecipient(LOCKABLE_MINTER);
            _end();
        }
        if (splitter.nudgeStreamer() != NUDGE_STREAMER_V2) {
            _begin("2.setNudgeStreamer(NudgeStreamerV2)");
            splitter.setNudgeStreamer(NUDGE_STREAMER_V2);
            _end();
        }
        require(_dispatcherMinter(address(splitter)) == NFT_MINTER, "step 2: minter did not read back");
    }

    function _step3_treasury(SplitConfig memory c) internal {
        console.log("\n=== Step 3: treasury and split ===");
        if (c.treasury == address(0)) {
            // Treasury-unset mode never sends a treasury call; an adopted splitter must still be at the defaults.
            require(splitter.treasury() == address(0), "step 3: treasury-unset mode but the splitter has a treasury");
            require(splitter.nudgeSplit() == STOCK_RATCHET_V2_SPLIT, "step 3: treasury-unset mode but split != 100");
            console.log("treasury-unset mode: no treasury call (split 100, treasury 0)");
            return;
        }
        if (splitter.treasury() != c.treasury) {
            _begin("3.setTreasury");
            splitter.setTreasury(c.treasury);
            _end();
        }
        if (splitter.nudgeSplit() != c.nudgeSplit) {
            _begin(string.concat("3.setNudgeSplit(", vm.toString(c.nudgeSplit), ")"));
            splitter.setNudgeSplit(c.nudgeSplit);
            _end();
        }
    }

    function _step4_metadata() internal {
        console.log("\n=== Step 4: metadata copied from the old Ratchet V2 ===");
        IPNV2Metadata o = IPNV2Metadata(oldRatchetV2);
        (string memory n, string memory i, string memory d) = (o.name(), o.image(), o.description());
        if (
            keccak256(bytes(splitter.name())) != keccak256(bytes(n))
                || keccak256(bytes(splitter.image())) != keccak256(bytes(i))
                || keccak256(bytes(splitter.description())) != keccak256(bytes(d))
        ) {
            _begin("4.setMetadata(copied from old Ratchet V2)");
            splitter.setMetadata(n, i, d);
            _end();
        } else {
            console.log("metadata already equal: no tx");
        }
    }

    function _step5_replace() internal {
        console.log("\n=== Step 5: NFTMinterV2.replaceDispatcher(11, splitter) - LAST ===");
        if (_dispatcherAt(RATCHET_V2_INDEX) == address(splitter)) {
            console.log("index 11 is already the splitter: no tx");
            return;
        }
        // Never point index 11 at a splitter that would revert or misroute a mint.
        require(splitter.recipient() == LOCKABLE_MINTER, "step 5: splitter recipient unset");
        require(splitter.nudgeStreamer() == NUDGE_STREAMER_V2, "step 5: splitter streamer unset");
        require(_dispatcherMinter(address(splitter)) == NFT_MINTER, "step 5: splitter minter unset");
        require(IPNV2NFTMinter(NFT_MINTER).dispatcherToIndex(address(splitter)) == 0, "step 5: splitter indexed");
        _begin("5.replaceDispatcher(11, RatchetTreasurySplit)");
        IRTSNFTMinter(NFT_MINTER).replaceDispatcher(RATCHET_V2_INDEX, address(splitter));
        _end();
    }

    // ------------------------------------------------------------------ OWNER invariant, after EVERY tx

    function _snapshotOwnerBalances() internal {
        ownerBefore.eth = OWNER.balance;
        ownerBefore.usdc = IERC20(USDC).balanceOf(OWNER);
        ownerBefore.wbtc = IERC20(WBTC).balanceOf(OWNER);
        ownerBefore.phusd = IERC20(PHUSD).balanceOf(OWNER);
        for (uint256 id; id <= RATCHET_V2_INDEX; id++) {
            ownerBefore.nfts[id] = IPNV2NFTMinter(NFT_MINTER).balanceOf(OWNER, id);
        }
        console.log("OWNER snapshot: ETH wei / USDC / phUSD", ownerBefore.eth, ownerBefore.usdc, ownerBefore.phusd);
    }

    function _assertOwnerBalancesUnchanged(string memory stage) internal view {
        if (OWNER.balance > ownerBefore.eth) {
            revert OwnerBalanceChanged(stage, address(0), 0, ownerBefore.eth, OWNER.balance);
        }
        uint256 b = IERC20(USDC).balanceOf(OWNER);
        if (b != ownerBefore.usdc) revert OwnerBalanceChanged(stage, USDC, 0, ownerBefore.usdc, b);
        b = IERC20(WBTC).balanceOf(OWNER);
        if (b != ownerBefore.wbtc) revert OwnerBalanceChanged(stage, WBTC, 0, ownerBefore.wbtc, b);
        b = IERC20(PHUSD).balanceOf(OWNER);
        if (b != ownerBefore.phusd) revert OwnerBalanceChanged(stage, PHUSD, 0, ownerBefore.phusd, b);
        for (uint256 id; id <= RATCHET_V2_INDEX; id++) {
            b = IPNV2NFTMinter(NFT_MINTER).balanceOf(OWNER, id);
            if (b != ownerBefore.nfts[id]) revert OwnerBalanceChanged(stage, NFT_MINTER, id, ownerBefore.nfts[id], b);
        }
        console.log(string.concat(stage, ": OWNER invariant OK (nothing credited to or taken from the Ledger)"));
    }

    // ------------------------------------------------------------------ broadcast plumbing

    function _begin(string memory step) internal {
        txCount++;
        currentStep = step;
        _startTx();
    }

    function _end() internal {
        _stopTx();
        ownerInvariantChecks++;
        _assertOwnerBalancesUnchanged(currentStep);
    }

    function _startTx() internal virtual {
        if (isPreview) vm.startPrank(OWNER);
        else vm.startBroadcast();
    }

    function _stopTx() internal virtual {
        if (isPreview) vm.stopPrank();
        else vm.stopBroadcast();
    }

    function _sender() internal view virtual returns (address) {
        return msg.sender;
    }

    function _gasPriceFromEnv() internal view virtual returns (uint256) {
        return vm.envOr("RATCHET_SPLIT_GAS_PRICE_WEI", uint256(0));
    }

    function _ownerEthOnChain() internal virtual returns (uint256) {
        bytes memory raw = vm.rpc("eth_getBalance", string.concat('["', vm.toString(OWNER), '","latest"]'));
        require(raw.length <= 32, "eth_getBalance returned an unusable response");
        if (raw.length == 0) return 0;
        return uint256(bytes32(raw)) >> (8 * (32 - raw.length));
    }

    function _requiredOwnerEth(uint256 price) internal pure returns (uint256) {
        return (SWAP_GAS_BUDGET * price * 12) / 10;
    }

    function _logOwnerEthBudget() internal {
        uint256 price = _gasPriceFromEnv();
        if (price == 0) price = PREVIEW_DEFAULT_GAS_PRICE_WEI;
        uint256 required = _requiredOwnerEth(price);
        uint256 bal = _ownerEthOnChain();
        console.log("ETH_BUDGET|gasBudget / gasPriceWei / requiredWei:", SWAP_GAS_BUDGET, price, required);
        if (bal >= required) console.log("ETH_BUDGET|OK|OWNER balance / surplus wei:", bal, bal - required);
        else console.log("ETH_BUDGET|SHORTFALL|OWNER balance / shortfall wei (TOP UP):", bal, required - bal);
    }

    function _requireBroadcastBudget() internal {
        uint256 price = _gasPriceFromEnv();
        require(price > 0, "RATCHET_SPLIT_GAS_PRICE_WEI unset or 0");
        require(price >= block.basefee * 2, "RATCHET_SPLIT_GAS_PRICE_WEI < 2 x block.basefee: raise it");
        uint256 required = _requiredOwnerEth(price);
        uint256 bal = _ownerEthOnChain();
        console.log("ETH_BUDGET|gasBudget / gasPriceWei / requiredWei:", SWAP_GAS_BUDGET, price, required);
        require(bal >= required, "OWNER ETH below the swap gas budget - top up before signing");
    }

    /// @dev Runs the protocol-nft-v2 cutover in PREVIEW on this fork (never on broadcast). `virtual` for harnesses.
    function _runCutoverPreview() internal virtual {
        require(isPreview, "cutover preview is preview-only");
        new DeployMainnetProtocolNftV2().run();
    }

    // ------------------------------------------------------------------ env seams (`virtual` only for harnesses)

    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }

    function _previewWithCutoverFromEnv() internal view virtual returns (bool) {
        return vm.envOr("RATCHET_SPLIT_PREVIEW_WITH_CUTOVER", false);
    }

    function _adoptFromEnv() internal view virtual returns (address) {
        return vm.envOr("RATCHET_SPLIT_ADOPT", address(0));
    }
}
