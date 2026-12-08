// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ITokenMinterV2} from "@yield-claim-nft/interfaces/ITokenMinterV2.sol";
import {INFTMinterV2} from "@yield-claim-nft/interfaces/INFTMinterV2.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {ATokenDispatcherV2} from "@yield-claim-nft/dispatchers/ATokenDispatcherV2.sol";
import {BatchNFTMinterNudgeDiscount} from "nft-staking/BatchNFTMinterNudgeDiscount.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {IStepLockMinter} from "nft-staking/interfaces/IStepLockMinter.sol";
import {ISkyPSM} from "nft-staking/interfaces/ISkyPSM.sol";
import {IMintDebtRatio} from "nft-staking/interfaces/IMintDebtRatio.sol";
import {NudgePotForwarder} from "../src/periphery/NudgePotForwarder.sol";
import {
    IPauserV2ND,
    INudgeStreamerND,
    IMintDebtHookND,
    INFTStakerND,
    IOwnableND,
    IUniV2RouterND,
    IUniV2FactoryND,
    IUniV2PairND,
    ISkyPSMND,
    IDonorBatchMinterND,
    IDonorRecipientND,
    IDonorNudgeND
} from "./helpers/NudgeDiscountMainnetBase.sol";
import {StepLockMainnetBase} from "./helpers/StepLockMainnetBase.sol";

interface IDonorStreamerSL {
    function nudgeStreamer() external view returns (address);
    function setNudgeStreamer(address newStreamer) external;
}

/**
 * @title DeployMainnetStepLock  (phStaging2:142, sprint step-lock)
 * @notice MAINNET cutover to the step lock (docs/NudgeLock/step-lock-plan.md §4 steps 0-12): the live nudge-discount
 *         minter `0xD412...C42a` (book `NudgeDiscountBatchMinter`) is frozen and retired in favour of
 *         `BatchNFTMinterNudgeDiscountLockable` (book `NudgeDiscountLockableBatchMinter`) streaming from a fresh
 *         `NudgeStreamerV2` (metered lapse, nft-staking:038/040-042), gated by `StepLockGate`; index 5 moves from
 *         WBTC payment (GatherWBTC) to USDC payment (`UsdcToWbtcAccumulator`); the protocol NFT prices are
 *         equalised and the gate is enabled. THIS SCRIPT NEVER BROADCASTS BY ITSELF: the human runs
 *         `npm run step-lock:broadcast` with the Ledger. Story work stops at `step-lock:preview`.
 *
 *         NEVER TOUCHED: 0x0683 (`BatchNFTMinterMultiToken`, a committed PauserV2 re-addition, story 140; the
 *         post-state re-asserts it is live and registered), and `DeployMainnetNudgeDiscount.s.sol` (it refuses to run
 *         while 0x0683 is re-added, by design; this script extends the shared base instead).
 *
 * STEPS (each one gated on CHAIN STATE and read back with a `require`; a re-run resumes where the chain stands and a
 * finished run sends nothing):
 *   0. Preflight, view only: book == pinned constants (119's rows + the old minter / GatherWBTC / WBTC); every touched
 *      contract owned by OWNER; hook ratio 50 / recipient NFTStaker; pair reserves; PSM tin 0; PauserV2 health clean;
 *      the V3 USDC/WBTC route; the old minter's reserve logged; index 5 is GatherWBTC with supply 0 and a 0 WBTC
 *      balance (or already the accumulator, on resume); the step-lock book keys are zero or equal the progress file.
 *   1. Freeze the old minter, D6 (story 119's PauserV2 order): `PauserV2.unregister(old)` -> `old.setPauser(OWNER)` ->
 *      `old.pause()`. `PauserV2.unregister` is unconditional and `pause()` skips non-registrants, so no intermediate
 *      state can brick the global pause.
 *   2. NOT IN THIS SCRIPT: the human drains the old reserve (`pendingBuyUSDC`) between runs with
 *      `nudge-discount:buy-and-burn:broadcast` (`buyAndBurn` is not pause-gated). Story 142 aimed it with
 *      `BUY_AND_BURN_MINTER=old`; that switch was removed 2026-12-05 after the drain, so the key is lockable-only now.
 *   3. Deploy NudgeStreamerV2, `setMinRestart(USDC, 1e6)` (== SWEEP_FLOOR_USDC); deploy the lockable minter and mirror
 *      the live config (discount 50, burn 100, cap/perPoint 50/3, maxBoost 0, whitelist USDC/phUSD/Kendu, NFTStaker,
 *      hook, PSM, sUSDS, route, OWNER as buyer); PauserV2 `setPauser` then `register`; streams USDC/phUSD/Kendu 30 d
 *      on V2 (whitelist BEFORE `registerStream`); `setNudgeStreamer(V2)` LAST (042 fails closed until the stream is
 *      registered, so no batch can run in between).
 *   4. Deploy the ESCROW StepLockGate (nft-staking:043/044; story 147): minter, NFTMinterV2 as `nftMinter_` AND as
 *      `nftToken_` (the ERC1155 locks arrive from and refunds leave in; read back), accepted 1/2/3, maxReservedSteps 10,
 *      maxPriceSpreadBps 10, relockCooldownHours 1 (nft-staking:046; story 149: read back with `lockEndedAt() == 0`
 *      when this run deploys it; a gate adopted on resume needs only the 1-168 bounds, the owner may have tuned it);
 *      disabled. PauserV2 `setPauser` then `register`; `newMinter.setLockGate(gate)`.
 *   5. NFTMinterV2 `setAuthorizedMinter(newMinter, true)`, `setAuthorizedBurner(gate, true)` (the escrow gate burns
 *      only its OWN balance: the compulsory NFT at lock, claim burns and lapse forfeits via `settle`).
 *   6. Repoint every donor of the old minter, derived on chain: `setNudgeStreamer(V2)` then `setBatchMinter` /
 *      `setRecipient` / `setNudgeAddress`(new). Require no donor targets the old minter and every donor of the new one
 *      is on V2. ONE-TX WINDOW per donor: between its two txs its donation reverts (`NotRegistered` on the streamer it
 *      names), so a mint through it reverts for ~1 block; nothing is lost.
 *   7. Migrate the old minter's V1 stream buffers and unreserved balances CONTRACT TO CONTRACT (story 119 Decision 3):
 *      `registerStream(old, token, 1)` twice in separate blocks on the V1 streamer, then
 *      `old.rescueERC20(token, forwarder, balance - pendingBuyUSDC)` to a one-shot CREATE2 `NudgePotForwarder`
 *      (salt `phStaging2.story142.NudgePotForwarder.v1`, bound to OWNER / V2 / the new minter), then
 *      `forwarder.forward(token)` -> `V2.collectNudge(newMinter, token, bal)`, so the migrated pot is METERED lapse
 *      inflow. OWNER is never a recipient. The reserved USDC stays on the old minter for the drain.
 *   8. Index 5, plan §4.8 order: `setDispatcherDisabled(5, true)` FIRST (17,624 read as USDC = $0.0176); deploy
 *      `UsdcToWbtcAccumulator` (USDC, WBTC, SwapRouter, 3000, OWNER); `setMinter(NFTMinterV2)` (replaceDispatcher does
 *      not); copy GatherWBTC's metadata; OWNER as buyer; `treasuryRecipient` left unset; NO PauserV2 (D4);
 *      `replaceDispatcher(5, acc)`; `setGrowthFactor(5, 2)`.
 *   9. Equalise: E = live max of `configs(1|2|3).price`; `setPrice` 1-3 and 5 to E (growth 2 bp on 1-3, set only if
 *      it differs). Refuse to re-enable index 5 unless its price == E, then `setDispatcherDisabled(5, false)`.
 *  10. `gate.enable()` (the contract re-checks the spread and the normalised step margin, D8).
 *  11. Retire the old minter: REFUSE while `old.pendingBuyUSDC() > 0` (logs `pendingStakerPhUSD`); the run then STOPS
 *      cleanly (no revert, so every earlier step is still broadcast) with stage `awaiting_drain`. Otherwise
 *      `setAuthorizedMinter(old, false)` and `old.incrementAuthVersion()` (sent while OWNER is still an authorised
 *      buyer at the live version).
 *  12. NOT IN THIS SCRIPT: `step-lock:broadcast` chains confirm -> patcher -> pauser-v2-verify -> step-lock:verify ->
 *      ledger-record.
 *  NATURAL FLOW: run 1 stops at step 11 (reserve not drained) -> the human drains -> run 2 resumes, sends only step 11.
 *
 *  PREVIEW (`PREVIEW_MODE=true`, `step-lock:preview`): OWNER prank on a fork, nothing signed, no progress written. It
 *  SIMULATES the drain at step 11 (an OWNER-prank `buyAndBurn` on the old minter at a 1%-under-quote floor), so the
 *  preview reaches the verifier-equivalent end state, then runs the phase-5 smoke and the global-pause sweep, both
 *  snapshot-reverted. The smoke exercises the ESCROW gate (story 147) with throwaway actors, never OWNER: a lock by
 *  ERC1155 transfer (1 compulsory burn, the rest escrowed), an early claim (burned == free, the remainder owed and
 *  returned by `withdraw`) that starts the 1 h RELOCK COOLDOWN (story 149: `lockEndedAt == claim`, a stranger's lock
 *  transfer reverts `StepLock__RelockCooldown(relockAllowedAt())` and its NFT stays put), a lapse (cooldown elapsed
 *  first; the whole escrow forfeited at the next public batch, which restarts the cooldown), a stranger's `settle()`
 *  (no-op), and the sweep lock (cooldown elapsed); `accounting(id)` balanced throughout.
 *
 *  NO FUNDS TO THE LEDGER: no step sends, rescues, mints or credits anything to OWNER `0xCad1...D0B6`. The OWNER
 *  invariant (USDC, phUSD, Kendu, USDS, sUSDS, EYE, WBTC, every NFTMinterV2 id; ETH non-increasing) is asserted after
 *  EVERY transaction (`_end`) and after every fund-moving smoke call. The script never calls `rescueFromStream`, the
 *  streamer's `rescueERC20`, the lockable's `rescueERC20`, and never re-runs `setDiscountToken(USDC)`.
 *
 *  PROGRESS: `server/deployments/progress.step-lock.1.json`, written only under STEP_LOCK_BROADCAST=true (the
 *  :broadcast key), in forge's LOCAL pass: each CREATE's address + nonce (`pending`), `stage`, the equalised price and
 *  the steps emitted. scripts/confirm-step-lock-progress.js flips `completed` from receipts + live code and records
 *  the `enable()` block for the verifier. The address book and PauserV2Registry are the patcher's job.
 *
 * Preview:   npm run step-lock:preview     (read-only; a fork of RPC_MAINNET)
 * Broadcast: npm run step-lock:broadcast   (THE HUMAN ONLY, Ledger m/44'/60'/46'/0/0; never run by a story)
 * Verify:    npm run step-lock:verify      (read-only)
 */
contract DeployMainnetStepLock is StepLockMainnetBase {
    /// @dev Gas budget of a fresh run 1. Measured on the fork test at block 26,514,000 (2026-11-28): 63 txs,
    ///      ~11.84M execution gas (prank-mode, CREATE code deposits included) + ~1.3M intrinsic = ~13.2M. 20M leaves
    ///      ~50% for price drift and a resume; `_requiredOwnerEth` adds a further 20%. Re-measured for the ESCROW gate
    ///      (story 147, same block): run 1 63 txs, ~13.10M execution gas (+~1.25M: the larger gate's code deposit)
    ///      + ~1.3M intrinsic = ~14.4M, still ~28% under 20M; unchanged. Re-measured for the RELOCK COOLDOWN gate and
    ///      045's minter changes (story 149, 2026-12-03, same block 26,514,000, pin nft-staking f9bfb91): run 1 63 txs,
    ///      13,485,067 execution gas (+~0.39M) + ~1.3M intrinsic = ~14.8M, ~26% under 20M (above the ~15% floor);
    ///      unchanged.
    uint256 internal constant CUTOVER_GAS_BUDGET = 20_000_000;
    uint256 internal constant PREVIEW_DEFAULT_GAS_PRICE_WEI = 300_000_000;
    uint256 internal constant BLOCK_GAP_SECS = 12;
    /// @dev Preview-only drain floor: 1% below the live route quote (NudgeDiscountBuyAndBurn's MAX_TOLERANCE_BPS).
    uint256 internal constant PREVIEW_DRAIN_TOLERANCE_BPS = 100;

    NudgeStreamerV2 public v2;
    BatchNFTMinterNudgeDiscountLockable public minter;
    StepLockGate public gate;
    UsdcToWbtcAccumulator public acc;
    address public potForwarder;

    uint256 public txCount;
    uint256 public ownerInvariantChecks;
    uint256 public deployedThisRun;
    /// @dev Set when step 11 refused (reserve not drained): the run stopped cleanly, stage `awaiting_drain`.
    bool public stoppedAwaitingDrain;
    /// @dev The StepLockGate was CREATEd by this run (so it must still be fresh at the end-state check).
    bool public gateDeployedThisRun;
    /// @dev Preview only: the drain was simulated between "runs".
    bool public drainSimulated;
    /// @dev The equalised USDC price (6 dp) of 1/2/3/5 this run set or found.
    uint256 public equalPrice;
    /// @dev True when THIS run equalised (gate was not yet enabled); only then must prices be exactly equal at the end.
    bool public equalisedThisRun;
    /// @dev Total moved out of the old minter per nudge token this run [USDC, phUSD, Kendu].
    uint256[3] public movedThisRun;

    // ---- smoke results (preview; read by the fork tests) ----
    bool public smokeRan;
    uint256 public smokeHolderFree;
    uint256 public smokePublicFree;
    uint256 public smokeIndex5Paid;
    uint256 public smokeSweptAmount;
    bool public smokeDustLeft;
    bool public smokeLockedOutReverted;
    /// @dev Story 149: a stranger's lock inside the relock cooldown reverted `StepLock__RelockCooldown`.
    bool public smokeCooldownReverted;
    bool public smokeGlobalPause;
    // ---- escrow smoke results (story 147; nft-staking:043) ----
    uint256 public smokeLockBurned;
    uint256 public smokeLockEscrowed;
    uint256 public smokeClaimBurned;
    uint256 public smokeClaimWithdrawn;
    uint256 public smokeLapseForfeited;
    /// @dev OWNER-invariant checks run on the escrow smoke paths (lock, claim, withdraw, lapse, settle, sweep).
    uint256 public smokeEscrowOwnerChecks;
    bool public smokeSettleNoop;
    bool public smokeAccountingBalanced;

    bool internal isPreview;
    string internal currentStep;
    string[] internal stepsSent;
    string[] internal priorSteps;
    /// @dev CREATE nonces of contracts deployed by THIS run (carried from progress otherwise).
    mapping(bytes32 => uint256) internal createNonceOf;

    function run() external {
        console.log("=================================================");
        console.log("  STEP-LOCK CUTOVER - MAINNET (phStaging2:142, escrow gate 147)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        isPreview = _previewModeFromEnv();
        console.log(
            isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed, no progress written)" : "Mode: BROADCAST (Ledger)"
        );
        if (!isPreview) require(_sender() == OWNER, "broadcast sender must be OWNER (--sender + Ledger)");
        _requireGateConstants();
        require(
            _oldMinterRevived(),
            "refusing: 0x0683 is not a committed PauserV2Registry re-addition - the base's expectations do not hold"
        );

        _adoptFromProgress();
        _step0_preflight();
        _snapshotOwnerBalances();
        if (isPreview) _logOwnerEthBudget();
        else _requireBroadcastBudget();

        _step1_freezeOldMinter();
        console.log("\n=== Step 2: old reserve drain - NOT in this script (human, between runs) ===");
        console.log("OLD_ND|pendingBuyUSDC", BatchNFTMinterNudgeDiscount(OLD_ND_MINTER).pendingBuyUSDC());
        _step3_deployStreamerAndMinter();
        _step4_deployGate();
        _step5_authorise();
        _step6_repointDonors();
        _step7_migratePot();
        _step8_convertIndex5();
        _step9_equalise();
        _step10_enable();
        _step11_retireOldMinter();

        StepLockAddrs memory a = _addrs();
        if (stoppedAwaitingDrain) {
            _requireStepLockState(a, false, equalisedThisRun);
            console.log("\n*** STOPPED at step 11: the old minter's reserve is not drained. ***");
            console.log("    pendingBuyUSDC:", BatchNFTMinterNudgeDiscount(OLD_ND_MINTER).pendingBuyUSDC());
            console.log("    Next: drain the old minter (the buy-and-burn key is lockable-only since 2026-12-05),");
            console.log("    then npm run step-lock:broadcast again (it resumes and sends only step 11).");
        } else {
            _requireStepLockState(a, true, equalisedThisRun);
        }
        // Escrow gate (story 147): a gate this run deployed (and the preview's, before the smoke) holds nothing, owes
        // nothing and has no lock. A gate adopted from run 1 may already carry user locks: balanced accounting only.
        if (isPreview || gateDeployedThisRun) _requireGateFresh(a);
        if (equalisedThisRun) {
            _requirePricesGuarded([_price(1), _price(2), _price(3), _price(WBTC_INDEX)], _price(STEP_INDEX), "cutover");
        }

        if (isPreview && !stoppedAwaitingDrain) {
            _assertOwnerBalancesNotIncreased("after cutover (preview)");
            _phase5_smoke();
            _finalGlobalPauseSweep();
        }
        _assertOwnerBalancesNotIncreased("final");
        if (!isPreview) _writeProgress();

        console.log("Transactions sent (or simulated):", txCount);
        if (txCount == 0) console.log("Nothing to do: cutover complete, no transaction sent (idempotent).");
        if (isPreview) {
            console.log(
                "PREVIEW: nothing broadcast, progress file NOT written (preview CREATE addresses are fork-local)."
            );
        }
    }

    // =====================================================================
    // Adopt / resolve recorded contracts
    // =====================================================================

    function _adoptFromProgress() internal {
        _loadPriorSteps();
        v2 = NudgeStreamerV2(_adopt(KEY_V2));
        minter = BatchNFTMinterNudgeDiscountLockable(_adopt(KEY_LOCKABLE));
        gate = StepLockGate(_adopt(KEY_GATE));
        acc = UsdcToWbtcAccumulator(_adopt(KEY_ACC));
    }

    /// @dev A recorded CREATE must have landed before it is adopted (`_requireRecordedLanded`); a book entry with no
    ///      progress record is refused (it would be a double deployment).
    function _adopt(string memory key) internal view returns (address recorded) {
        recorded = _progressAddr(key);
        address booked = _bookStepLock(key);
        if (recorded != address(0)) {
            require(
                booked == address(0) || booked == recorded,
                string.concat("address book ", key, " != progress file ", key)
            );
            _requireRecordedLanded(key, recorded);
            console.log(string.concat("ADOPTED|", key), recorded);
        } else {
            require(
                booked == address(0),
                string.concat(
                    "address book names a ", key, " but the progress file does not - refusing a double deployment"
                )
            );
        }
    }

    /// @notice A recorded contract with no code is a CREATE still pending or one that never landed; OWNER's confirmed
    ///         nonce tells them apart. Redeploying while it may be in the mempool would make two.
    function _requireRecordedLanded(string memory key, address recorded) internal view {
        if (recorded.code.length > 0) return;
        string memory path = string.concat(".contracts.", key, ".createNonce");
        string memory json = _progressJson();
        require(
            vm.keyExistsJson(json, path),
            string.concat("Progress names a ", key, " with NO CODE and no createNonce: check OWNER's nonce by hand")
        );
        uint256 nonce = vm.parseJsonUint(json, path);
        if (vm.getNonce(OWNER) <= nonce) {
            revert(
                string.concat(
                    "Progress names a ",
                    key,
                    " with NO CODE, but OWNER has not consumed its create nonce ",
                    vm.toString(nonce),
                    ": the deploy may be PENDING. Wait, or replace that nonce. Do NOT delete the progress file."
                )
            );
        }
        revert(
            string.concat(
                "Progress names a ",
                key,
                " with NO CODE although OWNER consumed its create nonce ",
                vm.toString(nonce),
                ": the deploy never landed. Remove that contract entry from progress.step-lock.1.json and re-preview."
            )
        );
    }

    function _addrs() internal view returns (StepLockAddrs memory a) {
        a = StepLockAddrs(address(v2), address(minter), address(gate), address(acc));
    }

    // =====================================================================
    // Step 0 - preflight (view only)
    // =====================================================================

    function _step0_preflight() internal view {
        console.log("\n=== Step 0: preflight ===");
        _requireBookMatchesConstants();
        _requireStepLockBookConstants();

        require(_nft().owner() == OWNER, "preflight: NFTMinter.owner() != OWNER");
        require(_dispatcher(STEP_INDEX) == UNI_POOLER, "preflight: configs(4).dispatcher != UniPooler");
        (bool ok, bytes memory data) = UNI_POOLER.staticcall(abi.encodeWithSignature("primeToken()"));
        require(ok && abi.decode(data, (address)) == USDS, "preflight: index-4 prime token is not USDS");

        uint8 ratio = IMintDebtHookND(MINT_DEBT_HOOK).ratio();
        console.log("HOOK_RATIO|", ratio);
        require(ratio == HOOK_RATIO, "preflight: hook.ratio() != 50");
        require(IMintDebtHookND(MINT_DEBT_HOOK).recipient() == NFT_STAKER, "preflight: hook.recipient() != NFTStaker");
        require(INFTStakerND(NFT_STAKER).rewardToken() == PHUSD, "preflight: NFTStaker reward token != phUSD");
        require(
            IUniV2FactoryND(IUniV2RouterND(UNI_ROUTER).factory()).getPair(SUSDS, PHUSD) == PAIR,
            "preflight: factory pair != PhusdSusdsPair"
        );
        (uint112 r0, uint112 r1,) = IUniV2PairND(PAIR).getReserves();
        require(r0 > 0 && r1 > 0, "preflight: PhusdSusdsPair has an empty reserve");
        uint256 tin = ISkyPSMND(PSM).tin();
        console.log("PSM_TIN|", tin);
        require(tin == 0, "preflight: PSM tin != 0");
        require(ISkyPSMND(PSM).gem() == USDC && ISkyPSMND(PSM).usds() == USDS, "preflight: PSM gem/usds mismatch");
        require(IERC4626(SUSDS).asset() == USDS, "preflight: sUSDS asset != USDS");

        require(IOwnableND(NUDGE_STREAMER).owner() == OWNER, "preflight: NudgeStreamer (V1) owner() != OWNER");
        require(IOwnableND(OLD_ND_MINTER).owner() == OWNER, "preflight: old minter owner() != OWNER");
        require(IOwnableND(GATHER_WBTC).owner() == OWNER, "preflight: GatherWBTC owner() != OWNER");
        require(IPauserV2ND(PAUSER_V2).owner() == OWNER, "preflight: PauserV2.owner() != OWNER");
        _requirePauserHealthClean("preflight");
        _requireWbtcRoute();
        _requireOldMinterState(); // 0x0683: revived, registered, untouched

        BatchNFTMinterNudgeDiscount old = BatchNFTMinterNudgeDiscount(OLD_ND_MINTER);
        address oldPauser = old.pauser();
        console.log("OLD_ND|pauser", oldPauser);
        console.log(
            "OLD_ND|registeredOnPauserV2", IPauserV2ND(PAUSER_V2).isRegistered(OLD_ND_MINTER) ? "true" : "false"
        );
        console.log("OLD_ND|paused", old.paused() ? "true" : "false");
        require(
            oldPauser == PAUSER_V2 || oldPauser == OWNER, "preflight: old minter pauser() is neither PauserV2 nor OWNER"
        );
        console.log("OLD_ND|pendingBuyUSDC", old.pendingBuyUSDC());
        console.log("OLD_ND|pendingStakerPhUSD", old.pendingStakerPhUSD());
        console.log("OLD_ND|authorizedMinter", _nft().authorizedMinters(OLD_ND_MINTER) ? "true" : "false");
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            (uint256 dur, uint256 buf,,) = INudgeStreamerND(NUDGE_STREAMER).streams(OLD_ND_MINTER, toks[i]);
            console.log(string.concat("OLD_ND|V1 stream|", vm.toString(toks[i]), "|duration|buffer"), dur, buf);
            console.log(
                string.concat("OLD_ND|balance|", vm.toString(toks[i])), IERC20(toks[i]).balanceOf(OLD_ND_MINTER)
            );
        }

        // Index 5: GatherWBTC with nothing minted and nothing held (fresh) - or already the recorded accumulator.
        address d5 = _dispatcher(WBTC_INDEX);
        console.log("INDEX5|dispatcher", d5);
        console.log("INDEX5|price / growth", _price(WBTC_INDEX), _growth(WBTC_INDEX));
        if (d5 == GATHER_WBTC) {
            require(_nft().totalSupply(WBTC_INDEX) == 0, "preflight: index-5 supply != 0 - plan s3.4 assumes none");
            require(IERC20(WBTC).balanceOf(GATHER_WBTC) == 0, "preflight: GatherWBTC holds WBTC - rescue plan needed");
            require(!IPauserV2ND(PAUSER_V2).isRegistered(GATHER_WBTC), "preflight: GatherWBTC is on PauserV2");
        } else {
            require(
                address(acc) != address(0) && d5 == address(acc),
                "preflight: index-5 dispatcher is neither GatherWBTC nor the recorded accumulator"
            );
        }
        for (uint256 i = 1; i <= 3; i++) {
            console.log(string.concat("PRICE|", vm.toString(i), "|price / growth"), _price(i), _growth(i));
        }
        console.log("PRICE|4 (step, USDS 18dp)", _price(STEP_INDEX));

        // Resume consistency: the lockable's wiring may only point at what the progress file records.
        if (address(minter) != address(0)) {
            address s = minter.nudgeStreamer();
            require(s == address(0) || s == address(v2), "preflight: lockable nudgeStreamer is not the recorded V2");
            address g = address(minter.lockGate());
            require(g == address(0) || g == address(gate), "preflight: lockable lockGate is not the recorded gate");
        }
        if (address(v2) != address(0)) console.log("V2|minRestart(USDC)", v2.minRestart(USDC));

        Donor[] memory donors = _donorInventory(OLD_ND_MINTER);
        _printInventory("DONOR_OLD", donors);
        console.log("Preflight OK.");
    }

    // =====================================================================
    // Step 1 - freeze the old minter (D6)
    // =====================================================================

    function _step1_freezeOldMinter() internal {
        console.log("\n=== Step 1: freeze the old nudge-discount minter (D6) ===");
        BatchNFTMinterNudgeDiscount old = BatchNFTMinterNudgeDiscount(OLD_ND_MINTER);
        IPauserV2ND p = IPauserV2ND(PAUSER_V2);
        if (p.isRegistered(OLD_ND_MINTER)) {
            _begin("old_pauserV2Unregister");
            p.unregister(OLD_ND_MINTER);
            _end();
        }
        require(!p.isRegistered(OLD_ND_MINTER), "step 1: old minter still registered with PauserV2");
        if (old.pauser() != OWNER) {
            _begin("old_setPauserOwner");
            old.setPauser(OWNER);
            _end();
        }
        require(old.pauser() == OWNER, "step 1: old.pauser() != OWNER");
        if (!old.paused()) {
            _begin("old_pause");
            old.pause();
            _end();
        }
        require(old.paused(), "step 1: old minter not paused");
        _requirePauserHealthClean("after-step1");
        if (isPreview) _proveGlobalPause("after-step1");
    }

    // =====================================================================
    // Step 3 - NudgeStreamerV2 + lockable minter
    // =====================================================================

    function _step3_deployStreamerAndMinter() internal {
        console.log("\n=== Step 3: NudgeStreamerV2 + BatchNFTMinterNudgeDiscountLockable ===");
        if (address(v2) == address(0)) {
            if (!isPreview) _requireBroadcastGasPriceHeadroom();
            uint256 n = vm.getNonce(OWNER);
            _begin("deploy_NudgeStreamerV2");
            v2 = new NudgeStreamerV2(OWNER);
            _end();
            _recordCreate(KEY_V2, n);
            console.log("3.0 NudgeStreamerV2 deployed:", address(v2));
        }
        require(v2.owner() == OWNER, "step 3: V2 owner() != OWNER");
        // Set before any stream exists on V2 (rate == 0), so the order relative to the step-7 deposit never matters.
        if (v2.minRestart(USDC) != USDC_MIN_RESTART) {
            _begin("v2_setMinRestartUSDC");
            v2.setMinRestart(USDC, USDC_MIN_RESTART);
            _end();
        }
        require(v2.minRestart(USDC) == USDC_MIN_RESTART, "step 3: V2 minRestart(USDC) != 1e6");

        bool fresh;
        if (address(minter) == address(0)) {
            uint256 n = vm.getNonce(OWNER);
            _begin("deploy_BatchNFTMinterNudgeDiscountLockable");
            minter = new BatchNFTMinterNudgeDiscountLockable(OWNER);
            _end();
            _recordCreate(KEY_LOCKABLE, n);
            fresh = true;
            console.log("3.1 BatchNFTMinterNudgeDiscountLockable deployed:", address(minter));
        }
        BatchNFTMinterNudgeDiscountLockable m = minter;
        require(m.owner() == OWNER, "step 3: lockable owner() != OWNER");
        require(m.SWEEP_FLOOR_USDC() == USDC_MIN_RESTART, "step 3: SWEEP_FLOOR_USDC != V2 minRestart(USDC)");
        _configureMinter(m, fresh);

        // PauserV2: setPauser THEN register.
        if (m.pauser() != PAUSER_V2) {
            _begin("lm_setPauser");
            m.setPauser(PAUSER_V2);
            _end();
        }
        if (!IPauserV2ND(PAUSER_V2).isRegistered(address(m))) {
            _begin("lm_pauserV2Register");
            IPauserV2ND(PAUSER_V2).register(address(m));
            _end();
        }
        require(m.pauser() == PAUSER_V2 && IPauserV2ND(PAUSER_V2).isRegistered(address(m)), "step 3: lockable PauserV2");

        // Streams on V2 (whitelisted above), then setNudgeStreamer LAST (042: no batch between the two).
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            uint256 dur = _streamDuration(toks[i]);
            (uint256 cur,,,) = v2.streams(address(m), toks[i]);
            if (cur != dur) {
                _begin(string.concat("v2_registerStream_", vm.toString(toks[i])));
                v2.registerStream(address(m), toks[i], dur);
                _end();
            }
            (cur,,,) = v2.streams(address(m), toks[i]);
            require(cur == dur, "step 3: V2 stream duration");
        }
        if (m.nudgeStreamer() != address(v2)) {
            _begin("lm_setNudgeStreamerV2");
            m.setNudgeStreamer(address(v2));
            _end();
        }
        require(m.nudgeStreamer() == address(v2), "step 3: lockable nudgeStreamer != V2");
        _requirePauserHealthClean("after-step3");
    }

    /// @dev Mirrors `DeployMainnetNudgeDiscount._phase2_deployAndConfigure`'s order (the live minter's config). On a
    ///      fresh deploy the values equal to a contract default are still sent (119 Decision 6). `setDiscountToken` is
    ///      sent ONLY while it is unset (never re-run, nft-staking:041).
    function _configureMinter(BatchNFTMinterNudgeDiscountLockable m, bool fresh) internal {
        if (address(m.tokenMinter()) != NFT_MINTER) {
            _begin("lm_setTokenMinter");
            m.setTokenMinter(ITokenMinterV2(NFT_MINTER));
            _end();
        }
        if (m.dispatcherIndex() != STEP_INDEX) {
            _begin("lm_setDispatcherIndex");
            m.setDispatcherIndex(STEP_INDEX);
            _end();
        }
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            if (!m.isNudgeToken(toks[i])) {
                _begin(string.concat("lm_whitelist_", vm.toString(toks[i])));
                m.setNudgeTokenWhitelist(toks[i], true);
                _end();
            }
            require(m.isNudgeToken(toks[i]), "step 3: whitelist");
        }
        if (address(m.discountToken()) == address(0)) {
            _begin("lm_setDiscountToken");
            m.setDiscountToken(USDC);
            _end();
        }
        require(address(m.discountToken()) == USDC, "step 3: discountToken != USDC (never re-run setDiscountToken)");
        if (fresh || m.discountPercent() != DISCOUNT_PERCENT) {
            _begin("lm_setDiscountPercent");
            m.setDiscountPercent(DISCOUNT_PERCENT);
            _end();
        }
        if (fresh || m.burnPercent() != BURN_PERCENT) {
            _begin("lm_setBurnPercent");
            m.setBurnPercent(BURN_PERCENT);
            _end();
        }
        if (m.nftStaker() != NFT_STAKER) {
            _begin("lm_setNFTStaker");
            m.setNFTStaker(NFT_STAKER);
            _end();
        }
        if (address(m.mintDebtHook()) != MINT_DEBT_HOOK) {
            _begin("lm_setMintDebtHook");
            m.setMintDebtHook(IMintDebtRatio(MINT_DEBT_HOOK));
            _end();
        }
        if (address(m.psm()) != PSM) {
            _begin("lm_setPSM");
            m.setPSM(ISkyPSM(PSM));
            _end();
        }
        if (address(m.sUSDS()) != SUSDS) {
            _begin("lm_setSUSDS");
            m.setSUSDS(IERC4626(SUSDS));
            _end();
        }
        if (m.router() != UNI_ROUTER || m.pair() != PAIR || m.phUSD() != PHUSD) {
            _begin("lm_setSwapRoute");
            m.setSwapRoute(UNI_ROUTER, PAIR, PHUSD); // after setSUSDS
            _end();
        }
        if (m.buyerAuthVersion(OWNER) != m.authVersion()) {
            _begin("lm_setAuthorizedBuyerOwner");
            m.setAuthorizedBuyer(OWNER, true);
            _end();
        }
        if (fresh || m.maxFreePerBatch() != MAX_FREE_PER_BATCH) {
            _begin("lm_setMaxFreePerBatch");
            m.setMaxFreePerBatch(MAX_FREE_PER_BATCH);
            _end();
        }
        if (fresh || m.overflowNFTsPerBoostPoint() != OVERFLOW_NFTS_PER_BOOST_POINT) {
            _begin("lm_setOverflowNFTsPerBoostPoint");
            m.setOverflowNFTsPerBoostPoint(OVERFLOW_NFTS_PER_BOOST_POINT);
            _end();
        }
        if (fresh || m.maxBoost() != DAY1_MAX_BOOST) {
            _begin("lm_setMaxBoost");
            m.setMaxBoost(DAY1_MAX_BOOST);
            _end();
        }
        require(m.discountPercent() == DISCOUNT_PERCENT && m.burnPercent() == BURN_PERCENT, "step 3: discount/burn");
        require(m.nftStaker() == NFT_STAKER && address(m.mintDebtHook()) == MINT_DEBT_HOOK, "step 3: staker/hook");
        require(address(m.psm()) == PSM && address(m.sUSDS()) == SUSDS, "step 3: psm/sUSDS");
        require(m.router() == UNI_ROUTER && m.pair() == PAIR && m.phUSD() == PHUSD, "step 3: swap route");
        require(m.buyerAuthVersion(OWNER) == m.authVersion(), "step 3: OWNER not an authorised buyer");
        require(m.maxFreePerBatch() == MAX_FREE_PER_BATCH, "step 3: maxFreePerBatch");
        require(m.overflowNFTsPerBoostPoint() == OVERFLOW_NFTS_PER_BOOST_POINT, "step 3: perPoint");
        require(m.maxBoost() == DAY1_MAX_BOOST, "step 3: maxBoost");
        require(m.boostDonationSafe(), "step 3: boostDonationSafe() is false - refusing");
        address[] memory bonus = m.getBonusTokens();
        require(bonus.length == 2 && bonus[0] == PHUSD && bonus[1] == KENDU, "step 3: bonus tokens != phUSD, Kendu");
    }

    // =====================================================================
    // Step 4 - StepLockGate
    // =====================================================================

    function _step4_deployGate() internal {
        console.log("\n=== Step 4: StepLockGate (disabled) ===");
        if (address(gate) == address(0)) {
            uint256 n = vm.getNonce(OWNER);
            _begin("deploy_StepLockGate");
            gate = new StepLockGate(
                OWNER,
                IStepLockMinter(address(minter)),
                INFTMinterV2(NFT_MINTER),
                // nftToken_ (story 147, Configuration Safety): the ERC1155 the gate accepts locks from and pays
                // `withdraw` refunds in. Source: nft-staking:043 `StepLockGate` NatSpec ("In production it IS
                // `nftMinter` (NFTMinterV2 is the ERC1155); deploy scripts must assert `nftToken == nftMinter`")
                // and the book's NFTMinterV2 row (NFT_MINTER, pinned in NudgeDiscountMainnetBase). Read back below.
                IERC1155(NFT_MINTER),
                _acceptedIndices(),
                MAX_RESERVED_STEPS,
                MAX_PRICE_SPREAD_BPS,
                // relockCooldownHours_ (nft-staking:046, Configuration Safety): 1 h, relock-cooldown-plan R1/R5
                // (product owner, 2026-12-03); sourced in StepLockMainnetBase. Read back below.
                RELOCK_COOLDOWN_HOURS
            );
            _end();
            gateDeployedThisRun = true;
            _recordCreate(KEY_GATE, n);
            console.log("4.0 StepLockGate deployed:", address(gate));
        }
        StepLockGate g = gate;
        require(g.owner() == OWNER, "step 4: gate owner() != OWNER");
        require(address(g.minter()) == address(minter), "step 4: gate minter != lockable");
        require(address(g.nftMinter()) == NFT_MINTER, "step 4: gate nftMinter != NFTMinterV2");
        require(address(g.nftToken()) == NFT_MINTER, "step 4: gate nftToken != NFTMinterV2 (escrow ERC1155)");
        require(
            g.acceptedIndices().length == 3 && g.acceptedIndex(1) && g.acceptedIndex(2) && g.acceptedIndex(3),
            "step 4: accepted indices != 1/2/3"
        );
        require(g.maxReservedSteps() == MAX_RESERVED_STEPS, "step 4: maxReservedSteps != 10");
        require(g.maxPriceSpreadBps() == MAX_PRICE_SPREAD_BPS, "step 4: maxPriceSpreadBps != 10");
        if (gateDeployedThisRun) {
            require(g.relockCooldownHours() == RELOCK_COOLDOWN_HOURS, "step 4: relockCooldownHours != 1");
            require(g.lockEndedAt() == 0, "step 4: lockEndedAt != 0 on a gate deployed this run");
        } else {
            // Resume (run 2): the gate went live in run 1, so locks may have ended and the owner may have tuned it.
            require(
                g.relockCooldownHours() >= g.MIN_RELOCK_COOLDOWN_HOURS()
                    && g.relockCooldownHours() <= g.MAX_RELOCK_COOLDOWN_HOURS(),
                "step 4: relockCooldownHours outside 1-168"
            );
        }
        console.log("4.1 relockCooldownHours / lockEndedAt", g.relockCooldownHours(), g.lockEndedAt());
        if (g.pauser() != PAUSER_V2) {
            _begin("gate_setPauser");
            g.setPauser(PAUSER_V2);
            _end();
        }
        if (!IPauserV2ND(PAUSER_V2).isRegistered(address(g))) {
            _begin("gate_pauserV2Register");
            IPauserV2ND(PAUSER_V2).register(address(g));
            _end();
        }
        require(g.pauser() == PAUSER_V2 && IPauserV2ND(PAUSER_V2).isRegistered(address(g)), "step 4: gate PauserV2");
        if (address(minter.lockGate()) != address(g)) {
            _begin("lm_setLockGate");
            minter.setLockGate(address(g));
            _end();
        }
        require(address(minter.lockGate()) == address(g), "step 4: lockGate not set");
        _requirePauserHealthClean("after-step4");
    }

    // =====================================================================
    // Step 5 - NFTMinterV2 authorisations
    // =====================================================================

    function _step5_authorise() internal {
        console.log("\n=== Step 5: NFTMinterV2 minter + burner ===");
        if (!_nft().authorizedMinters(address(minter))) {
            _begin("nftMinter_setAuthorizedMinter_lockable");
            _nft().setAuthorizedMinter(address(minter), true);
            _end();
        }
        require(_nft().authorizedMinters(address(minter)), "step 5: lockable not an authorised minter");
        if (!_nft().authorizedBurners(address(gate))) {
            _begin("nftMinter_setAuthorizedBurner_gate");
            _nft().setAuthorizedBurner(address(gate), true);
            _end();
        }
        require(_nft().authorizedBurners(address(gate)), "step 5: gate not an authorised burner");
    }

    // =====================================================================
    // Step 6 - repoint donors (target + streamer)
    // =====================================================================

    function _step6_repointDonors() internal {
        console.log("\n=== Step 6: repoint donors to the lockable minter and NudgeStreamerV2 ===");
        address n = address(minter);
        // Donors of the OLD minter: streamer first, then the target, adjacent txs per donor.
        Donor[] memory donors = _donorInventory(OLD_ND_MINTER);
        for (uint256 i = 0; i < donors.length; i++) {
            Donor memory d = donors[i];
            _repointStreamer(d);
            _begin(string.concat("donor_", _setterName(d.kind), "_", vm.toString(d.addr)));
            if (d.kind == DonorKind.BatchMinter) IDonorBatchMinterND(d.addr).setBatchMinter(n);
            else if (d.kind == DonorKind.Recipient) IDonorRecipientND(d.addr).setRecipient(n);
            else IDonorNudgeND(d.addr).setNudgeAddress(n);
            _end();
            console.log(string.concat("REPOINTED|", d.label, "|", vm.toString(d.addr), "|", _setterName(d.kind)));
        }
        // Donors already on the new minter (a resume between a donor's two txs): their streamer.
        Donor[] memory live = _donorInventory(n);
        for (uint256 i = 0; i < live.length; i++) {
            _repointStreamer(live[i]);
        }
        Donor[] memory stale = _donorInventory(OLD_ND_MINTER);
        _printInventory("STALE_DONOR", stale);
        require(stale.length == 0, "step 6: a donor still targets the old minter");
        _requireDonorsOnV2(_addrs());
    }

    function _repointStreamer(Donor memory d) internal {
        (bool ok, address s) = _probe(d.addr, IDonorStreamerSL.nudgeStreamer.selector);
        require(ok, string.concat("step 6: donor ", d.label, " has no nudgeStreamer() - cannot route it through V2"));
        if (s == address(v2)) return;
        require(s == NUDGE_STREAMER, string.concat("step 6: donor ", d.label, " is on an unknown streamer"));
        _begin(string.concat("donor_setNudgeStreamerV2_", vm.toString(d.addr)));
        IDonorStreamerSL(d.addr).setNudgeStreamer(address(v2));
        _end();
        (, s) = _probe(d.addr, IDonorStreamerSL.nudgeStreamer.selector);
        require(s == address(v2), "step 6: donor streamer not V2 after setNudgeStreamer");
    }

    // =====================================================================
    // Step 7 - migrate the old minter's pot (contract to contract; metered via V2.collectNudge)
    // =====================================================================

    /// @dev `virtual` ONLY so a fork test can substitute the rejected OWNER-transit design and prove the per-tx OWNER
    ///      invariant refuses it. Production never overrides it.
    function _step7_migratePot() internal virtual {
        console.log("\n=== Step 7: migrate the old pot (V1 buffer + unreserved balance -> V2 stream) ===");
        address[3] memory toks = _nudgeTokens();
        _sweepForwarder(toks);
        for (uint256 i = 0; i < 3; i++) {
            _releaseOldBuffer(toks[i]);
            movedThisRun[i] += _rescueAndForward(toks[i]);
        }
        (uint256 dur, uint256 buf, uint256 rate, uint256 last) = v2.streams(address(minter), USDC);
        console.log("V2|USDC stream duration / buffer", dur, buf);
        console.log("V2|USDC stream rewardPerSecond / lastUpdate", rate, last);
        if (movedThisRun[0] >= USDC_MIN_RESTART) {
            // The deposit (>= minRestart, and the stream was idle with rate 0) restarted the window either way.
            require(rate > 0 && last == vm.getBlockTimestamp(), "step 7: migrated USDC did not (re)start the V2 window");
        }
    }

    function _releaseOldBuffer(address t) internal {
        INudgeStreamerND ns = INudgeStreamerND(NUDGE_STREAMER);
        (, uint256 buffer,,) = ns.streams(OLD_ND_MINTER, t);
        if (buffer == 0) return;
        require(
            BatchNFTMinterNudgeDiscount(OLD_ND_MINTER).isNudgeToken(t),
            "step 7: old minter no longer whitelists the token - cannot registerStream"
        );
        uint256 balBefore = IERC20(t).balanceOf(OLD_ND_MINTER);
        _begin(string.concat("old_bufferRelease1_", vm.toString(t)));
        ns.registerStream(OLD_ND_MINTER, t, 1);
        _end();
        _advanceOneBlock();
        (, uint256 left,,) = ns.streams(OLD_ND_MINTER, t);
        if (left > 0) {
            _begin(string.concat("old_bufferRelease2_", vm.toString(t)));
            ns.registerStream(OLD_ND_MINTER, t, 1);
            _end();
        }
        (, left,,) = ns.streams(OLD_ND_MINTER, t);
        require(left == 0, "step 7: old minter V1 stream buffer not released");
        require(IERC20(t).balanceOf(OLD_ND_MINTER) == balBefore + buffer, "step 7: released buffer did not land on old");
        console.log(string.concat("BUFFER_RELEASED|", vm.toString(t)), buffer);
    }

    /// @dev Unreserved balance only: the old minter's `rescueERC20` refuses reserved USDC (`Rescue__ReservedFunds`);
    ///      the reserve leaves only through the human's drain.
    function _rescueAndForward(address t) internal returns (uint256 amt) {
        BatchNFTMinterNudgeDiscount old = BatchNFTMinterNudgeDiscount(OLD_ND_MINTER);
        uint256 bal = IERC20(t).balanceOf(OLD_ND_MINTER);
        uint256 reserved = t == USDC ? old.pendingBuyUSDC() : 0;
        amt = bal - reserved;
        if (amt == 0) return 0;
        address f = _ensureForwarder();
        require(IERC20(t).balanceOf(f) == 0, "step 7: forwarder not empty before the rescue");
        _begin(string.concat("old_rescueToForwarder_", vm.toString(t)));
        old.rescueERC20(IERC20(t), f, amt);
        _end();
        require(IERC20(t).balanceOf(OLD_ND_MINTER) == reserved, "step 7: old minter balance != reserve after rescue");
        require(IERC20(t).balanceOf(f) == amt, "step 7: rescue did not reach the forwarder exactly");
        _forward(f, t, amt);
        console.log(string.concat("POT_MIGRATED|", vm.toString(t)), amt);
    }

    function _forward(address f, address token, uint256 amount) internal {
        address n = address(minter);
        uint256 settle = v2.pendingStream(n, token);
        (, uint256 buf0,,) = v2.streams(n, token);
        uint256 raw0 = IERC20(token).balanceOf(n);
        _begin(string.concat("forwarder_forward_", vm.toString(token)));
        uint256 sent = NudgePotForwarder(f).forward(token);
        _end();
        require(sent == amount, "forward: amount forwarded != amount rescued");
        (, uint256 buf1,,) = v2.streams(n, token);
        require(buf1 == buf0 - settle + amount, "forward: V2 buffer delta != amount");
        require(IERC20(token).balanceOf(n) == raw0 + settle, "forward: lockable raw balance jumped (direct transfer?)");
        require(IERC20(token).balanceOf(f) == 0, "forward: forwarder not empty");
        require(IERC20(token).allowance(f, address(v2)) == 0, "forward: forwarder allowance not returned to 0");
    }

    function _ensureForwarder() internal returns (address f) {
        f = _slForwarderAddress(address(v2), address(minter));
        if (f.code.length == 0) {
            _begin("deploy_NudgePotForwarder");
            (bool ok,) = CREATE2_FACTORY.call(
                abi.encodePacked(STEP_LOCK_FORWARDER_SALT, _slForwarderInitCode(address(v2), address(minter)))
            );
            _end();
            require(ok && f.code.length > 0, "step 7: NudgePotForwarder CREATE2 deploy failed");
            console.log("7.0 NudgePotForwarder deployed (CREATE2):", f);
        }
        NudgePotForwarder fw = NudgePotForwarder(f);
        require(fw.operator() == OWNER, "step 7: forwarder operator != OWNER");
        require(fw.streamer() == address(v2), "step 7: forwarder streamer != V2");
        require(fw.recipient() == address(minter), "step 7: forwarder recipient != lockable");
        require(fw.isBoundToken(USDC) && fw.isBoundToken(PHUSD) && fw.isBoundToken(KENDU), "step 7: forwarder tokens");
        potForwarder = f;
    }

    function _sweepForwarder(address[3] memory toks) internal {
        address f = _slForwarderAddress(address(v2), address(minter));
        if (f.code.length == 0) return;
        potForwarder = f;
        for (uint256 i = 0; i < 3; i++) {
            uint256 held = IERC20(toks[i]).balanceOf(f);
            if (held == 0) continue;
            _forward(f, toks[i], held);
            console.log(string.concat("FORWARDER_SWEPT|", vm.toString(toks[i])), held);
        }
    }

    /// @dev Local-pass model of the next block (story 119 Phase 4a): signs nothing.
    function _advanceOneBlock() internal {
        vm.warp(vm.getBlockTimestamp() + BLOCK_GAP_SECS);
        vm.roll(vm.getBlockNumber() + 1);
    }

    // =====================================================================
    // Step 8 - index 5 -> USDC (plan §4.8 order)
    // =====================================================================

    function _step8_convertIndex5() internal {
        console.log("\n=== Step 8: index 5 -> UsdcToWbtcAccumulator (USDC) ===");
        NFTMinterV2Like nm = NFTMinterV2Like(NFT_MINTER);
        address d5 = _dispatcher(WBTC_INDEX);
        if (d5 == GATHER_WBTC) {
            // 8.1 FIRST: its stored price is in WBTC sats and would sell for USDC dust once the prime token changes.
            if (!_disabled(WBTC_INDEX)) {
                _begin("nm_disableIndex5");
                nm.setDispatcherDisabled(WBTC_INDEX, true);
                _end();
            }
            require(_disabled(WBTC_INDEX), "step 8: index 5 not disabled");
        }
        // 8.2 deploy + configure
        if (address(acc) == address(0)) {
            require(_disabled(WBTC_INDEX), "step 8: refusing to deploy the accumulator while index 5 is enabled");
            uint256 n = vm.getNonce(OWNER);
            _begin("deploy_UsdcToWbtcAccumulator");
            acc = new UsdcToWbtcAccumulator(USDC, WBTC, UNI_V3_ROUTER, WBTC_POOL_FEE, OWNER);
            _end();
            _recordCreate(KEY_ACC, n);
            console.log("8.2 UsdcToWbtcAccumulator deployed:", address(acc));
        }
        UsdcToWbtcAccumulator a = acc;
        require(a.owner() == OWNER, "step 8: accumulator owner() != OWNER");
        require(a.primeToken() == USDC && a.targetToken() == WBTC, "step 8: accumulator tokens");
        require(a.router() == UNI_V3_ROUTER && a.poolFee() == WBTC_POOL_FEE, "step 8: accumulator route");
        if (_accMinter(address(a)) != NFT_MINTER) {
            _begin("acc_setMinter");
            a.setMinter(NFT_MINTER);
            _end();
        }
        require(_accMinter(address(a)) == NFT_MINTER, "step 8: accumulator minter != NFTMinterV2");
        ATokenDispatcherV2 g = ATokenDispatcherV2(GATHER_WBTC);
        if (!_metadataEqual(address(a), g.name(), g.image(), g.description())) {
            _begin("acc_setMetadata");
            a.setMetadata(g.name(), g.image(), g.description());
            _end();
        } else {
            console.log("8.2 metadata already equals GatherWBTC's (on 2026-11-28 all three are empty strings)");
        }
        require(_metadataEqual(address(a), g.name(), g.image(), g.description()), "step 8: metadata not copied");
        if (a.buyerAuthVersion(OWNER) != a.authVersion()) {
            _begin("acc_setAuthorizedBuyerOwner");
            a.setAuthorizedBuyer(OWNER, true);
            _end();
        }
        require(a.buyerAuthVersion(OWNER) == a.authVersion(), "step 8: OWNER not an accumulator buyer");
        require(a.treasuryRecipient() == address(0), "step 8: treasuryRecipient must stay unset (D1)");
        // 8.3 D4: never registered on PauserV2.
        require(!IPauserV2ND(PAUSER_V2).isRegistered(address(a)), "step 8: accumulator on PauserV2 (D4: never)");
        // 8.4 replace
        if (_dispatcher(WBTC_INDEX) != address(a)) {
            require(_dispatcher(WBTC_INDEX) == GATHER_WBTC, "step 8: index 5 is not GatherWBTC");
            require(_disabled(WBTC_INDEX), "step 8: refusing replaceDispatcher while index 5 is enabled");
            _begin("nm_replaceDispatcher5");
            nm.replaceDispatcher(WBTC_INDEX, address(a));
            _end();
        }
        require(_dispatcher(WBTC_INDEX) == address(a), "step 8: configs(5).dispatcher != accumulator");
        require(_nft().dispatcherToIndex(address(a)) == WBTC_INDEX, "step 8: dispatcherToIndex(acc) != 5");
        // 8.5 growth
        if (_growth(WBTC_INDEX) != PROTOCOL_GROWTH_BPS) {
            _begin("nm_setGrowth5");
            nm.setGrowthFactor(WBTC_INDEX, PROTOCOL_GROWTH_BPS);
            _end();
        }
        require(_growth(WBTC_INDEX) == PROTOCOL_GROWTH_BPS, "step 8: index 5 growth != 2");
    }

    function _metadataEqual(address d, string memory n, string memory i, string memory desc)
        internal
        view
        returns (bool)
    {
        ATokenDispatcherV2 x = ATokenDispatcherV2(d);
        return _eq(x.name(), n) && _eq(x.image(), i) && _eq(x.description(), desc);
    }

    // =====================================================================
    // Step 9 - equalise prices; re-enable index 5 only at the equal price
    // =====================================================================

    function _step9_equalise() internal {
        console.log("\n=== Step 9: equalise indices 1/2/3/5 ===");
        NFTMinterV2Like nm = NFTMinterV2Like(NFT_MINTER);
        if (gate.enabled()) {
            // After enable, mints move prices (2 bp each): never re-equalise a live system.
            require(!_disabled(WBTC_INDEX), "step 9: gate enabled but index 5 still disabled - investigate");
            equalPrice = _progressUint(".cutover.equalPrice");
            console.log("9. gate already enabled - equalisation skipped (recorded equal price)", equalPrice);
            return;
        }
        uint256 e = _maxProtocolPrice();
        require(e > 0, "step 9: protocol NFT prices unset");
        equalisedThisRun = true;
        require(e * PRICE_SCALE < _price(STEP_INDEX), "step 9: step price not above the equalised price (D8)");
        equalPrice = e;
        console.log("EQUAL_PRICE|USDC 6dp", e);
        if (!_skipEqualisation()) {
            for (uint256 i = 1; i <= 3; i++) {
                if (_price(i) != e) {
                    _begin(string.concat("nm_setPrice_", vm.toString(i)));
                    nm.setPrice(i, e);
                    _end();
                }
                if (_growth(i) != PROTOCOL_GROWTH_BPS) {
                    _begin(string.concat("nm_setGrowth_", vm.toString(i)));
                    nm.setGrowthFactor(i, PROTOCOL_GROWTH_BPS);
                    _end();
                }
            }
        }
        uint256 target5 = _index5TargetPrice(e);
        if (_price(WBTC_INDEX) != target5) {
            _begin("nm_setPrice_5");
            nm.setPrice(WBTC_INDEX, target5);
            _end();
        }
        // Index 5 is not a lock currency: this check (and the verifier) is its only guard.
        require(
            _price(WBTC_INDEX) == e && _growth(WBTC_INDEX) == PROTOCOL_GROWTH_BPS
                && _dispatcher(WBTC_INDEX) == address(acc),
            "step 9: refusing to re-enable index 5 - its price is not the equalised protocol price"
        );
        if (_disabled(WBTC_INDEX)) {
            _begin("nm_enableIndex5");
            nm.setDispatcherDisabled(WBTC_INDEX, false);
            _end();
        }
        require(!_disabled(WBTC_INDEX), "step 9: index 5 still disabled");
    }

    // =====================================================================
    // Step 10 - gate.enable()
    // =====================================================================

    function _step10_enable() internal {
        console.log("\n=== Step 10: gate.enable() ===");
        if (!gate.enabled()) {
            _begin("gate_enable");
            gate.enable();
            _end();
        }
        require(gate.enabled(), "step 10: gate not enabled");
    }

    // =====================================================================
    // Step 11 - retire the old minter (refused until its reserve is drained)
    // =====================================================================

    function _step11_retireOldMinter() internal {
        console.log("\n=== Step 11: retire the old nudge-discount minter ===");
        BatchNFTMinterNudgeDiscount old = BatchNFTMinterNudgeDiscount(OLD_ND_MINTER);
        uint256 pending = old.pendingBuyUSDC();
        console.log("OLD_ND|pendingBuyUSDC", pending);
        console.log("OLD_ND|pendingStakerPhUSD (logged, carried by the old minter)", old.pendingStakerPhUSD());
        if (pending > 0 && isPreview && _simulateDrainInPreview()) _simulateDrain();
        pending = old.pendingBuyUSDC();
        if (pending > 0) {
            stoppedAwaitingDrain = true;
            console.log("11. REFUSED: old.pendingBuyUSDC() > 0 - drain it and re-run");
            return;
        }
        // A drain leaves no unreserved balance behind on a frozen minter, but sweep anything that did land.
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            movedThisRun[i] += _rescueAndForward(toks[i]);
        }
        if (_nft().authorizedMinters(OLD_ND_MINTER)) {
            _begin("nftMinter_revokeOldMinter");
            _nft().setAuthorizedMinter(OLD_ND_MINTER, false);
            _end();
        }
        require(!_nft().authorizedMinters(OLD_ND_MINTER), "step 11: old minter still authorised");
        if (old.buyerAuthVersion(OWNER) == old.authVersion()) {
            _begin("old_incrementAuthVersion");
            old.incrementAuthVersion();
            _end();
        }
        require(old.buyerAuthVersion(OWNER) != old.authVersion(), "step 11: old authVersion not incremented");
    }

    /// @notice PREVIEW ONLY: the human's drain, modelled as an OWNER-prank `buyAndBurn(pendingBuyUSDC)` at a floor 1%
    ///         under the live route quote (the same maths as `nudge-discount:buy-and-burn`). OWNER receives nothing:
    ///         phUSD goes to NFTStaker and the burn. Never runs in a broadcast session.
    function _simulateDrain() internal {
        require(isPreview, "drain simulation is preview-only");
        BatchNFTMinterNudgeDiscount old = BatchNFTMinterNudgeDiscount(OLD_ND_MINTER);
        uint256 usdcIn = old.pendingBuyUSDC();
        uint256 quote = _quoteRoute(old, usdcIn);
        uint256 minOut = (quote * (10_000 - PREVIEW_DRAIN_TOLERANCE_BPS)) / 10_000;
        require(minOut > 0, "preview drain: zero floor");
        vm.prank(OWNER);
        (uint256 out,,) = old.buyAndBurn(usdcIn, minOut, vm.getBlockTimestamp() + 1800);
        _ownerInvariant("preview: simulated drain (buyAndBurn on the old minter)");
        drainSimulated = true;
        console.log("PREVIEW_DRAIN|usdcIn / phusdOut / quote", usdcIn, out, quote);
    }

    // =====================================================================
    // Phase 5 - PREVIEW-only smoke (snapshot-reverted; third parties, never OWNER)
    // =====================================================================

    function _phase5_smoke() internal {
        console.log("\n=== Phase 5: PREVIEW smoke (snapshot-reverted) ===");
        uint256 snap = vm.snapshotState();
        address holder = makeAddr("story142-smoke-holder");
        address stranger = makeAddr("story142-smoke-stranger");
        address donor = makeAddr("story142-smoke-donor");
        address minter5 = makeAddr("story142-smoke-index5");
        address lapser = makeAddr("story147-smoke-lapser");
        require(
            holder != OWNER && stranger != OWNER && donor != OWNER && minter5 != OWNER && lapser != OWNER,
            "smoke actor is OWNER"
        );

        _smokeDrainPot(stranger);
        uint256 checks0 = ownerInvariantChecks;
        _smokeLockAndHolderBatch(holder, stranger, donor);
        _smokePublicBatch(stranger, donor);
        _smokeLapse(lapser, stranger, donor);
        _smokeSweep(donor);
        uint256 escrowChecks = ownerInvariantChecks - checks0;
        _smokeIndex5(minter5);
        _smokePause(stranger);
        _ownerInvariant("smoke (before revert)");

        uint256[10] memory keep = [
            smokeHolderFree,
            smokePublicFree,
            smokeIndex5Paid,
            smokeSweptAmount,
            smokeLockBurned,
            smokeLockEscrowed,
            smokeClaimBurned,
            smokeClaimWithdrawn,
            smokeLapseForfeited,
            escrowChecks
        ];
        bool[6] memory keepB = [
            smokeDustLeft,
            smokeLockedOutReverted,
            smokeGlobalPause,
            smokeSettleNoop,
            smokeAccountingBalanced,
            smokeCooldownReverted
        ];
        vm.revertToState(snap);
        smokeHolderFree = keep[0];
        smokePublicFree = keep[1];
        smokeIndex5Paid = keep[2];
        smokeSweptAmount = keep[3];
        smokeLockBurned = keep[4];
        smokeLockEscrowed = keep[5];
        smokeClaimBurned = keep[6];
        smokeClaimWithdrawn = keep[7];
        smokeLapseForfeited = keep[8];
        smokeEscrowOwnerChecks = keep[9];
        smokeDustLeft = keepB[0];
        smokeLockedOutReverted = keepB[1];
        smokeGlobalPause = keepB[2];
        smokeSettleNoop = keepB[3];
        smokeAccountingBalanced = keepB[4];
        smokeCooldownReverted = keepB[5];
        smokeRan = true;
        console.log("Smoke OK (reverted).");
    }

    function _stepUSDC() internal view returns (uint256) {
        return Math.ceilDiv(_price(STEP_INDEX), ISkyPSMND(PSM).to18ConversionFactor());
    }

    function _warpPastWindow() internal {
        vm.warp(vm.getBlockTimestamp() + 2 * USDC_STREAM_DURATION + 1);
    }

    function _donate(address donor, uint256 amount) internal {
        deal(USDC, donor, amount);
        vm.startPrank(donor);
        IERC20(USDC).approve(address(v2), amount);
        v2.collectNudge(address(minter), USDC, amount);
        vm.stopPrank();
        _ownerInvariant("smoke: V2 collectNudge");
    }

    /// @dev Tops the pot up through V2 to `n` whole steps plus half a step, then meters it all in.
    function _fundSteps(address donor, uint256 n) internal {
        _warpPastWindow();
        uint256 target = n * _stepUSDC() + _stepUSDC() / 2;
        uint256 pot = minter.availablePotUSDC() + v2.pendingStream(address(minter), USDC);
        require(target > pot, "smoke: pot already above the target");
        _donate(donor, target - pot);
        _warpPastWindow();
        require(minter.potSteps() == n, "smoke: metered potSteps did not land at the target");
    }

    function _zeroMins() internal view returns (address[] memory tokens, uint256[] memory mins) {
        tokens = minter.getBonusTokens();
        mins = new uint256[](tokens.length);
    }

    function _smokeBatch(address who) internal returns (uint256 free) {
        (uint256 pFree, uint256 total,, uint256 paidCost,,,, bool lockedOut) = minter.previewBatchFor(who);
        require(!lockedOut && pFree > 0, "smoke: nothing batchable for the caller");
        uint256 budget = paidCost + paidCost / 100 + 1;
        deal(USDS, who, budget);
        (address[] memory tokens, uint256[] memory mins) = _zeroMins();
        (, uint8 boost,,) = minter.previewBoost();
        vm.startPrank(who);
        IERC20(USDS).approve(address(minter), budget);
        (, free,) = minter.batchMint(total, boost, who, budget, tokens, mins);
        vm.stopPrank();
        require(free == pFree, "smoke: preview free != batch outcome");
        _ownerInvariant("smoke: batchMint");
    }

    /// @dev Meter the migrated pot in and batch it away publicly so the lock starts from potSteps == 0.
    function _smokeDrainPot(address stranger) internal {
        for (uint256 guard; guard < 40; ++guard) {
            _warpPastWindow();
            (uint256 free,,,,,,,) = minter.previewBatchFor(stranger);
            if (free == 0) break;
            _smokeBatch(stranger);
        }
        require(minter.potSteps() == 0, "smoke: pot did not drain below one step");
    }

    function _mintProtocolNFT(address who, uint256 index) internal {
        uint256 price = _price(index);
        deal(USDC, who, price);
        vm.startPrank(who);
        IERC20(USDC).approve(NFT_MINTER, price);
        _nft().mint(index, who);
        vm.stopPrank();
        _ownerInvariant("smoke: protocol NFT mint");
    }

    function _supply(uint256 id) internal view returns (uint256) {
        return _nft().totalSupply(id);
    }

    /// @dev Escrow lock (nft-staking:043): `safeTransferFrom(locker, gate, id, n)` from the locker itself. Never OWNER.
    function _escrowLock(address locker, uint256 id, uint256 n) internal {
        require(locker != OWNER, "smoke actor is OWNER");
        vm.prank(locker);
        _nft().safeTransferFrom(locker, address(gate), id, n, "");
        _ownerInvariant("smoke: escrow lock (ERC1155 transfer to the gate)");
    }

    /// @dev The gate's invariant for every protocol id: `balanceOf(gate, id) == escrow + pendingBurn + totalOwed`.
    function _requireGateBalanced(string memory stage) internal view {
        for (uint256 id = 1; id <= WBTC_INDEX; id++) {
            (uint256 b, uint256 acct) = gate.accounting(id);
            require(b == acct, string.concat("smoke: gate accounting unbalanced (", stage, ") id ", vm.toString(id)));
        }
    }

    /// @dev Lock by transfer, early claim, withdraw (nft-staking:043 §11). The holder escrows 3 of id 1 (reserved 3:
    ///      one compulsory burn, 2 escrowed) and keeps an id-3 NFT that must stay untouched. The pot is metered to 2
    ///      steps (< reserved): a stranger reverts StepLock__Locked, the holder's batch delivers free == 2, so exactly
    ///      2 burn in total (the compulsory 1 + 1 from escrow) and 1 is owed; `withdraw([1])` pays it back.
    function _smokeLockAndHolderBatch(address holder, address stranger, address donor) internal {
        _mintProtocolNFT(holder, 1);
        _mintProtocolNFT(holder, 1);
        _mintProtocolNFT(holder, 1);
        _mintProtocolNFT(holder, 3);
        _smokeDrainPot(stranger); // the mints' Uniboost donations stream into the pot
        uint256 bal1 = _nft().balanceOf(holder, 1);
        uint256 bal3 = _nft().balanceOf(holder, 3);
        uint256 sup1 = _supply(1);
        uint256 sup3 = _supply(3);
        require(bal1 >= 3 && bal3 >= 1, "smoke: holder setup");

        _escrowLock(holder, 1, 3);
        require(_nft().balanceOf(holder, 1) == bal1 - 3, "smoke: lock did not take 3 id-1 NFTs from the holder");
        require(_supply(1) == sup1 - 1, "smoke: a new lock must burn exactly 1 NFT (the compulsory step)");
        require(gate.escrowOf(1) == 2 && _nft().balanceOf(address(gate), 1) == 2, "smoke: 2 id-1 NFTs not escrowed");
        require(_nft().balanceOf(holder, 3) == bal3 && _supply(3) == sup3, "smoke: lock touched the holder's id 3");
        _requireGateBalanced("after lock");
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == holder && reserved == 3 && live, "smoke: lock not live for the holder at reserved 3");
        smokeLockBurned = sup1 - _supply(1);
        smokeLockEscrowed = gate.escrowOf(1);
        console.log("SMOKE|escrow lock [1]x[3]: 1 burned, 2 escrowed, reserved 3, live");

        // Early claim: meter the pot to 2 steps (< reserved 3).
        _fundSteps(donor, 2);
        (,, live) = gate.lockInfo();
        require(live, "smoke: lock must stay live at potSteps < reserved");
        (uint256 freeS,,,,,,, bool lockedOut) = minter.previewBatchFor(stranger);
        require(lockedOut && freeS == 0, "smoke: stranger must be locked out");
        (, uint256 totalH,,,,,,) = minter.previewBatchFor(holder);
        (address[] memory tokens, uint256[] memory mins) = _zeroMins();
        deal(USDS, stranger, 1_000e18);
        vm.startPrank(stranger);
        IERC20(USDS).approve(address(minter), 1_000e18);
        (bool ok, bytes memory ret) = address(minter)
            .call(abi.encodeCall(minter.batchMint, (totalH, uint8(0), stranger, uint256(1_000e18), tokens, mins)));
        vm.stopPrank();
        require(
            !ok
                && keccak256(ret)
                    == keccak256(abi.encodeWithSelector(StepLockGate.StepLock__Locked.selector, holder, uint256(3))),
            "smoke: stranger batchMint must revert StepLock__Locked(holder, 3)"
        );
        smokeLockedOutReverted = true;

        smokeHolderFree = _smokeBatch(holder);
        require(smokeHolderFree == 2, "smoke: holder early-claim batch must deliver free == potSteps (2)");
        smokeClaimBurned = sup1 - _supply(1);
        require(smokeClaimBurned == smokeHolderFree, "smoke: burned in total (compulsory included) != free");
        require(gate.escrowOf(1) == 0 && gate.pendingBurn(1) == 0, "smoke: claim left escrow or a pending burn");
        require(gate.owed(holder, 1) == 1, "smoke: claim remainder (1) not owed to the holder");
        (h,,) = gate.lockInfo();
        // nft-staking:046 (story 149): the claim ends the lock and starts the relock cooldown.
        require(
            h == address(0) && gate.lockEndedAt() == vm.getBlockTimestamp(),
            "smoke: claim must end the lock (relock cooldown started)"
        );
        _requireGateBalanced("after claim");
        _smokeRelockCooldown(stranger);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.prank(holder);
        gate.withdraw(ids);
        _ownerInvariant("smoke: escrow withdraw (claim remainder to the holder)");
        require(_nft().balanceOf(holder, 1) == bal1 - 2, "smoke: withdraw did not return the 1 owed NFT");
        require(gate.owed(holder, 1) == 0 && _nft().balanceOf(address(gate), 1) == 0, "smoke: gate kept id-1 NFTs");
        smokeClaimWithdrawn = bal1 - 2 - (bal1 - 3);
        vm.prank(holder);
        try gate.withdraw(ids) {
            revert("smoke: a second withdraw must revert StepLock__NothingOwed");
        } catch (bytes memory err) {
            require(bytes4(err) == StepLockGate.StepLock__NothingOwed.selector, "smoke: second withdraw wrong error");
        }
        _requireGateBalanced("after withdraw");
        console.log("SMOKE|early claim: free 2 == burned 2 (compulsory + 1 escrow), 1 owed and withdrawn");
    }

    /// @dev Story 149 (nft-staking:046): right after the claim the relock cooldown runs. A stranger holding an accepted
    ///      id-1 NFT (minted here; its Uniboost donation streams into the pot, which `_smokePublicBatch` batches away)
    ///      tries to lock by transfer: it reverts `StepLock__RelockCooldown(relockAllowedAt())` and the NFT stays put.
    function _smokeRelockCooldown(address stranger) internal {
        uint256 allowedAt = gate.relockAllowedAt();
        require(
            allowedAt == gate.lockEndedAt() + gate.relockCooldownHours() * 1 hours && gate.relockCooldownHours() == 1,
            "smoke: relockAllowedAt != lockEndedAt + 1 h"
        );
        _mintProtocolNFT(stranger, 1);
        require(vm.getBlockTimestamp() < allowedAt, "smoke: cooldown must still be running");
        uint256 balS = _nft().balanceOf(stranger, 1);
        uint256 balG = _nft().balanceOf(address(gate), 1);
        uint256 sup1 = _supply(1);
        require(balS >= 1, "smoke: stranger setup (no accepted NFT)");
        vm.prank(stranger);
        (bool ok, bytes memory ret) = NFT_MINTER.call(
            abi.encodeWithSignature(
                "safeTransferFrom(address,address,uint256,uint256,bytes)", stranger, address(gate), 1, 1, bytes("")
            )
        );
        require(
            !ok
                && keccak256(ret)
                    == keccak256(abi.encodeWithSelector(StepLockGate.StepLock__RelockCooldown.selector, allowedAt)),
            "smoke: a lock inside the cooldown must revert StepLock__RelockCooldown(relockAllowedAt())"
        );
        require(
            _nft().balanceOf(stranger, 1) == balS && _nft().balanceOf(address(gate), 1) == balG && _supply(1) == sup1,
            "smoke: a refused lock moved or burned NFTs"
        );
        (address h,,) = gate.lockInfo();
        require(h == address(0), "smoke: a refused lock was recorded");
        _ownerInvariant("smoke: refused lock during the relock cooldown");
        smokeCooldownReverted = true;
        console.log("SMOKE|relock cooldown: stranger lock refused until", allowedAt);
    }

    function _smokePublicBatch(address stranger, address donor) internal {
        _warpPastWindow();
        if (minter.potSteps() == 0) _fundSteps(donor, 1);
        smokePublicFree = _smokeBatch(stranger);
        // No flag to clear (nft-staking:046): a public batch with no lock recorded writes nothing to the gate.
        require(smokePublicFree >= 1, "smoke: public batch delivered nothing");
        console.log("SMOKE|public batch free:", smokePublicFree);
    }

    /// @dev Lapse forfeits: a fresh lock [2]x[2] (1 burned, 1 escrowed) is left until the metered pot reaches
    ///      reserved + 1; the next public batch ends it and the WHOLE escrow burns (inline `_settle`), nothing owed.
    ///      `settle()` is then called by a stranger: permissionless, a no-op with nothing pending.
    function _smokeLapse(address lapser, address stranger, address donor) internal {
        _mintProtocolNFT(lapser, 2);
        _mintProtocolNFT(lapser, 2);
        _smokeDrainPot(stranger);
        // The relock cooldown started by the claim must have elapsed (the window warps since are far past 1 h).
        require(
            vm.getBlockTimestamp() >= gate.relockAllowedAt(),
            "smoke: relock cooldown still running before the lapse lock"
        );
        uint256 bal2 = _nft().balanceOf(lapser, 2);
        uint256 sup2 = _supply(2);
        _escrowLock(lapser, 2, 2);
        require(_supply(2) == sup2 - 1 && gate.escrowOf(2) == 1, "smoke: lapse lock != 1 burned + 1 escrowed");
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == lapser && reserved == 2 && live, "smoke: lapse lock not live");

        _fundSteps(donor, 3); // reserved + 1: lapsed
        (h,, live) = gate.lockInfo();
        require(h == lapser && !live, "smoke: lock must be recorded but lapsed at potSteps == reserved + 1");
        (, bool lo) = gate.previewCap(stranger, minter.potSteps());
        require(!lo, "smoke: a lapsed lock must not lock the public out");
        uint256 free = _smokeBatch(stranger);
        require(free >= 3, "smoke: public batch after the lapse delivered < 3");
        (h,,) = gate.lockInfo();
        // The lapse-ending public batch ends the lock and starts the relock cooldown (nft-staking:046, R2).
        require(
            h == address(0) && gate.lockEndedAt() == vm.getBlockTimestamp(),
            "smoke: public batch did not end the lapsed lock (cooldown not started)"
        );
        require(gate.escrowOf(2) == 0 && gate.pendingBurn(2) == 0, "smoke: lapse left escrow or a pending burn");
        require(gate.owed(lapser, 2) == 0, "smoke: a lapsed lock must owe nothing");
        require(_supply(2) == sup2 - 2 && _nft().balanceOf(address(gate), 2) == 0, "smoke: lapse escrow not burned");
        require(_nft().balanceOf(lapser, 2) == bal2 - 2, "smoke: the lapser got NFTs back");
        smokeLapseForfeited = sup2 - 1 - _supply(2);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 2;
        vm.prank(lapser);
        try gate.withdraw(ids) {
            revert("smoke: withdraw after a lapse must revert StepLock__NothingOwed");
        } catch (bytes memory err) {
            require(bytes4(err) == StepLockGate.StepLock__NothingOwed.selector, "smoke: lapse withdraw wrong error");
        }

        // settle(): permissionless, idempotent, never reverts; nothing is pending here.
        vm.prank(stranger);
        gate.settle();
        _ownerInvariant("smoke: permissionless settle()");
        require(gate.pendingBurnIndices().length == 0 && _supply(2) == sup2 - 2, "smoke: settle() changed state");
        smokeSettleNoop = true;
        _requireGateBalanced("after lapse + settle");
        console.log("SMOKE|lapse: whole escrow (1) forfeited and burned by the public batch; settle() no-op");
    }

    /// @dev Direct transfers: >= 1e6 is swept into V2 (metered, not counted in its own tx); < 1e6 stays parked.
    ///      An escrow lock is then admitted against the swept pot; preview == outcome; the claim burns its escrow.
    function _smokeSweep(address donor) internal {
        // The locker's NFTs first: their Uniboost donations stream into the pot and are drained below.
        address locker = makeAddr("story142-smoke-locker");
        require(locker != OWNER, "smoke actor is OWNER");
        _mintProtocolNFT(locker, 2);
        _mintProtocolNFT(locker, 2);
        _smokeDrainPot(donor);
        uint256 amount = 2 * _stepUSDC();
        require(amount >= minter.SWEEP_FLOOR_USDC(), "smoke: transfer below the sweep floor");
        (, uint256 buf0,,) = v2.streams(address(minter), USDC);
        uint256 pend0 = v2.pendingStream(address(minter), USDC);
        deal(USDC, donor, amount);
        vm.prank(donor);
        IERC20(USDC).transfer(address(minter), amount);
        _ownerInvariant("smoke: direct transfer");
        require(minter.potSteps() == 0, "smoke: a direct transfer advanced the metered pot");
        minter.sweepUnmetered();
        (, uint256 buf1,,) = v2.streams(address(minter), USDC);
        require(buf1 >= buf0 - pend0 + amount, "smoke: direct transfer not swept into V2");
        smokeSweptAmount = amount;

        uint256 dust = minter.SWEEP_FLOOR_USDC() - 1;
        uint256 avail0 = minter.availablePotUSDC();
        deal(USDC, donor, dust);
        vm.prank(donor);
        IERC20(USDC).transfer(address(minter), dust);
        _ownerInvariant("smoke: dust transfer");
        (, uint256 buf2,,) = v2.streams(address(minter), USDC);
        minter.sweepUnmetered();
        (, uint256 buf3,,) = v2.streams(address(minter), USDC);
        require(buf3 == buf2, "smoke: sub-floor dust must not be swept");
        smokeDustLeft = minter.availablePotUSDC() == avail0 + dust;
        require(smokeDustLeft, "smoke: dust not left in place");

        // Escrow lock admission against the swept pot (the hook sweeps first): nothing metered -> admitted. The
        // cooldown the lapse-ending batch started has elapsed (the drain's window warps).
        require(
            vm.getBlockTimestamp() >= gate.relockAllowedAt(),
            "smoke: relock cooldown still running before the sweep lock"
        );
        uint256 sup2 = _supply(2);
        _escrowLock(locker, 2, 2);
        (address h, uint256 r, bool live) = gate.lockInfo();
        require(h == locker && r == 2 && live, "smoke: lock not admitted against the swept pot");
        require(_supply(2) == sup2 - 1 && gate.escrowOf(2) == 1, "smoke: sweep lock != 1 burned + 1 escrowed");
        // The swept transfer meters in on schedule (2 steps: still live, lapse needs 3); the holder claims it.
        _warpPastWindow();
        (,, live) = gate.lockInfo();
        require(live && minter.potSteps() == 2, "smoke: swept transfer did not meter in as 2 steps");
        (uint256 pFree,,,,,,, bool lo) = minter.previewBatchFor(locker);
        require(!lo && pFree == 2, "smoke: holder preview after the sweep != 2");
        uint256 got = _smokeBatch(locker);
        require(got == pFree, "smoke: preview != outcome for the holder after the sweep");
        require(_supply(2) == sup2 - 2 && gate.owed(locker, 2) == 0, "smoke: full claim must burn the whole escrow");
        _requireGateBalanced("after sweep claim");
        smokeAccountingBalanced = true;
        console.log("SMOKE|swept direct transfer (raw):", amount);
    }

    function _smokeIndex5(address who) internal {
        uint256 p5 = _price(WBTC_INDEX);
        deal(USDC, who, p5);
        uint256 accBefore = IERC20(USDC).balanceOf(address(acc));
        vm.startPrank(who);
        IERC20(USDC).approve(NFT_MINTER, p5);
        _nft().mint(WBTC_INDEX, who);
        vm.stopPrank();
        _ownerInvariant("smoke: mint(5)");
        require(IERC20(USDC).balanceOf(who) == 0, "smoke: mint(5) did not pull the USDC price");
        require(IERC20(USDC).balanceOf(address(acc)) == accBefore + p5, "smoke: USDC did not stay on the accumulator");
        require(_nft().balanceOf(who, WBTC_INDEX) == 1, "smoke: no index-5 NFT minted");
        smokeIndex5Paid = p5;
        console.log("SMOKE|mint(5) paid USDC (6dp):", p5);
    }

    function _smokePause(address stranger) internal {
        _pauseViaPauserV2("story142-smoke-pauser");
        require(minter.paused() && gate.paused(), "smoke: PauserV2.pause() did not pause the lockable + gate");
        (address[] memory tokens, uint256[] memory mins) = _zeroMins();
        vm.prank(stranger);
        try minter.batchMint(1, 0, stranger, 1, tokens, mins) {
            revert("smoke: paused lockable accepted batchMint");
        } catch {}
        smokeGlobalPause = true;
        console.log("SMOKE|PauserV2.pause() paused the lockable minter and the gate");
    }

    // =====================================================================
    // Global pause proofs (PREVIEW only, snapshot-isolated)
    // =====================================================================

    function _pauseViaPauserV2(string memory actorName) internal {
        IPauserV2ND p = IPauserV2ND(PAUSER_V2);
        address actor = makeAddr(actorName);
        uint256 burnAmt = p.eyeBurnAmount();
        address eye = p.eyeToken();
        deal(eye, actor, burnAmt, false);
        vm.prank(actor);
        IERC20(eye).approve(PAUSER_V2, burnAmt);
        vm.prank(actor);
        p.pause();
        _ownerInvariant(string.concat("PauserV2.pause by ", actorName));
    }

    function _proveGlobalPause(string memory stage) internal {
        uint256 snap = vm.snapshotState();
        _pauseViaPauserV2(string.concat("story142-pause-", stage));
        vm.revertToState(snap);
        console.log(string.concat("GLOBAL_PAUSE|", stage, "|SUCCEEDED"));
    }

    function _finalGlobalPauseSweep() internal {
        IPauserV2ND p = IPauserV2ND(PAUSER_V2);
        require(!p.isRegistered(OLD_ND_MINTER), "sweep: old minter registered");
        address[] memory regs = p.getPausableContracts();
        bool sawMinter;
        bool sawGate;
        for (uint256 i = 0; i < regs.length; i++) {
            (bool ok, bytes memory d) = regs[i].staticcall(abi.encodeWithSignature("pauser()"));
            require(ok && abi.decode(d, (address)) == PAUSER_V2, "sweep: a registrant's pauser() != PauserV2");
            (ok, d) = regs[i].staticcall(abi.encodeWithSignature("paused()"));
            if (ok && d.length == 32) require(!abi.decode(d, (bool)), "sweep: a registrant is paused");
            if (regs[i] == address(minter)) sawMinter = true;
            if (regs[i] == address(gate)) sawGate = true;
        }
        require(sawMinter && sawGate, "sweep: lockable or gate not among PauserV2 registrants");
        _requirePauserHealthClean("final-sweep");
        uint256 snap = vm.snapshotState();
        _pauseViaPauserV2("story142-pause-final");
        require(minter.paused() && gate.paused(), "sweep: PauserV2.pause() did not pause the lockable and the gate");
        vm.revertToState(snap);
        console.log("GLOBAL_PAUSE|SUCCEEDED");
    }

    // =====================================================================
    // Broadcast plumbing
    // =====================================================================

    function _begin(string memory step) internal {
        txCount++;
        stepsSent.push(step);
        currentStep = step;
        _startTx();
    }

    /// @notice Closes one transaction and asserts the OWNER balance invariant right after it.
    function _end() internal {
        _stopTx();
        _ownerInvariant(currentStep);
    }

    function _ownerInvariant(string memory stage) internal virtual {
        ownerInvariantChecks++;
        _assertOwnerBalancesNotIncreased(stage);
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
        return vm.envOr("STEP_LOCK_GAS_PRICE_WEI", uint256(0));
    }

    function _requireBroadcastGasPriceHeadroom() internal view virtual {
        uint256 gasPriceWei = _gasPriceFromEnv();
        require(gasPriceWei > 0, "STEP_LOCK_GAS_PRICE_WEI unset or 0");
        console.log("Gas price (wei):", gasPriceWei, " block.basefee (wei):", block.basefee);
        require(gasPriceWei >= block.basefee * 2, "STEP_LOCK_GAS_PRICE_WEI < 2 x block.basefee: raise it");
    }

    function _ownerEthOnChain() internal virtual returns (uint256) {
        bytes memory raw = vm.rpc("eth_getBalance", string.concat('["', vm.toString(OWNER), '","latest"]'));
        require(raw.length <= 32, "eth_getBalance returned an unusable response");
        if (raw.length == 0) return 0;
        return uint256(bytes32(raw)) >> (8 * (32 - raw.length));
    }

    function _requiredOwnerEth(uint256 price) internal pure returns (uint256) {
        return (CUTOVER_GAS_BUDGET * price * 12) / 10;
    }

    function _logOwnerEthBudget() internal {
        uint256 price = _gasPriceFromEnv();
        if (price == 0) price = PREVIEW_DEFAULT_GAS_PRICE_WEI;
        uint256 required = _requiredOwnerEth(price);
        uint256 bal = _ownerEthOnChain();
        console.log("ETH_BUDGET|gasBudget / gasPriceWei / requiredWei:", CUTOVER_GAS_BUDGET, price, required);
        if (bal >= required) {
            console.log("ETH_BUDGET|OK|OWNER balance / surplus wei:", bal, bal - required);
        } else {
            console.log(
                "ETH_BUDGET|SHORTFALL|OWNER balance / shortfall wei (TOP UP BEFORE :broadcast):", bal, required - bal
            );
        }
    }

    function _requireBroadcastBudget() internal {
        uint256 price = _gasPriceFromEnv();
        require(price > 0, "STEP_LOCK_GAS_PRICE_WEI unset or 0");
        uint256 required = _requiredOwnerEth(price);
        uint256 bal = _ownerEthOnChain();
        console.log("ETH_BUDGET|gasBudget / gasPriceWei / requiredWei:", CUTOVER_GAS_BUDGET, price, required);
        require(bal >= required, "OWNER ETH below the cutover gas budget - top up before signing");
    }

    // =====================================================================
    // Progress file
    // =====================================================================

    /// @dev A CREATE this run made: written to the progress file at once (forge's LOCAL pass, before signing), as
    ///      `pending`, so a resume can tell a pending CREATE from a lost one.
    function _recordCreate(string memory key, uint256 nonce) internal {
        deployedThisRun++;
        createNonceOf[keccak256(bytes(key))] = nonce;
        if (!isPreview) _writeProgress();
    }

    function _loadPriorSteps() internal {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, ".configSteps")) return;
        string[] memory prev = vm.parseJsonStringArray(json, ".configSteps");
        for (uint256 i = 0; i < prev.length; i++) {
            priorSteps.push(prev[i]);
        }
    }

    function _allSteps() internal view returns (string[] memory all) {
        all = new string[](priorSteps.length + stepsSent.length);
        for (uint256 i = 0; i < priorSteps.length; i++) {
            all[i] = priorSteps[i];
        }
        for (uint256 i = 0; i < stepsSent.length; i++) {
            all[priorSteps.length + i] = stepsSent[i];
        }
    }

    function _contractEntry(string memory key, address addr, string memory name) internal returns (string memory) {
        string memory obj = string.concat("s142.", key);
        bytes32 h = keccak256(bytes(key));
        uint256 nonce = createNonceOf[h];
        bool deployed;
        if (nonce == 0 && _progressAddr(key) == addr) {
            nonce = _progressUint(string.concat(".contracts.", key, ".createNonce"));
            string memory json = _progressJson();
            string memory dp = string.concat(".contracts.", key, ".deployed");
            deployed = vm.keyExistsJson(json, dp) && vm.parseJsonBool(json, dp);
        }
        vm.serializeAddress(obj, "address", addr);
        vm.serializeString(obj, "contractName", name);
        vm.serializeUint(obj, "createNonce", nonce);
        return vm.serializeBool(obj, "deployed", deployed);
    }

    /// @notice Rewrite the progress file: every contract recorded so far, the stage, the equalised price, the steps.
    ///         Status: `pending` when this run deployed anything (the confirm step must see it), otherwise the
    ///         status already on file (the confirm step may have set `completed`). Fields the confirm step adds
    ///         (`cutover.enableBlock`, `cutover.enableTx`) are carried. Written only under STEP_LOCK_BROADCAST=true.
    function _writeProgress() internal {
        if (!_progressWriteEnabledFromEnv()) {
            console.log("STEP_LOCK_BROADCAST unset: dry run, progress file NOT written.");
            return;
        }
        string memory contracts;
        if (address(v2) != address(0)) {
            contracts =
                vm.serializeString("s142.contracts", KEY_V2, _contractEntry(KEY_V2, address(v2), "NudgeStreamerV2"));
        }
        if (address(minter) != address(0)) {
            contracts = vm.serializeString(
                "s142.contracts",
                KEY_LOCKABLE,
                _contractEntry(KEY_LOCKABLE, address(minter), "BatchNFTMinterNudgeDiscountLockable")
            );
        }
        if (address(gate) != address(0)) {
            contracts =
                vm.serializeString("s142.contracts", KEY_GATE, _contractEntry(KEY_GATE, address(gate), "StepLockGate"));
        }
        if (address(acc) != address(0)) {
            contracts = vm.serializeString(
                "s142.contracts", KEY_ACC, _contractEntry(KEY_ACC, address(acc), "UsdcToWbtcAccumulator")
            );
        }
        address fwd = potForwarder != address(0) ? potForwarder : _progressAddr(KEY_FWD);
        if (fwd != address(0)) {
            vm.serializeString("s142.fwd", "contractName", "NudgePotForwarder");
            string memory fEntry = vm.serializeAddress("s142.fwd", "address", fwd);
            contracts = vm.serializeString("s142.contracts", KEY_FWD, fEntry);
        }

        uint256 ep = equalPrice != 0 ? equalPrice : _progressUint(".cutover.equalPrice");
        vm.serializeUint("s142.cutover", "equalPrice", ep);
        vm.serializeUint("s142.cutover", "localPassBlock", vm.getBlockNumber());
        // 0 / "" until scripts/confirm-step-lock-progress.js records the enable() receipt (then carried).
        vm.serializeUint("s142.cutover", "enableBlock", _progressUint(".cutover.enableBlock"));
        vm.serializeString("s142.cutover", "enableTx", _progressString(".cutover.enableTx"));
        string memory cut = vm.serializeBool("s142.cutover", "drainRequired", stoppedAwaitingDrain);

        string memory status = _progressString(".deploymentStatus");
        if (deployedThisRun > 0 || bytes(status).length == 0) status = "pending";
        string memory stage = stoppedAwaitingDrain ? STAGE_AWAITING_DRAIN : STAGE_COMPLETE;
        if (address(gate) == address(0) || !gate.enabled()) stage = "in_progress";

        vm.serializeUint("s142.root", "chainId", CHAIN_ID);
        vm.serializeString("s142.root", "networkName", NETWORK_NAME);
        vm.serializeString("s142.root", "deploymentStatus", status);
        vm.serializeString("s142.root", "stage", stage);
        vm.serializeString("s142.root", "cutover", cut);
        vm.serializeString("s142.root", "configSteps", _allSteps());
        string memory json = vm.serializeString("s142.root", "contracts", contracts);
        vm.writeFile(_progressFile(), json);
    }

    /// @dev Set only by the :broadcast key. `virtual` so tests can pin it.
    function _progressWriteEnabledFromEnv() internal view virtual returns (bool) {
        return vm.envOr("STEP_LOCK_BROADCAST", false);
    }

    /// @dev The ONE reader of PREVIEW_MODE; `virtual` only so fork-test harnesses can pin it.
    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }

    /// @dev Preview simulates the drain unless STEP_LOCK_PREVIEW_DRAIN=false (to rehearse the run-1 stop).
    function _simulateDrainInPreview() internal view virtual returns (bool) {
        return vm.envOr("STEP_LOCK_PREVIEW_DRAIN", true);
    }

    /// @dev Always false in production; a harness sets it to prove `enable()` refuses unequalised prices.
    function _skipEqualisation() internal view virtual returns (bool) {
        return false;
    }

    /// @dev Always `e` in production; a harness returns another value to prove index 5 is never re-enabled unequal.
    function _index5TargetPrice(uint256 e) internal view virtual returns (uint256) {
        return e;
    }
}

/// @dev The NFTMinterV2 owner setters this script sends (the real contract type is used for views).
interface NFTMinterV2Like {
    function setDispatcherDisabled(uint256 index, bool disabled) external;
    function replaceDispatcher(uint256 index, address newDispatcher) external;
    function setGrowthFactor(uint256 index, uint256 newGrowthBasisPoints) external;
    function setPrice(uint256 index, uint256 newPrice) external;
}
