// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BatchNFTMinterNudgeDiscount} from "nft-staking/BatchNFTMinterNudgeDiscount.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {NudgeDiscountMainnetBase} from "../script/helpers/NudgeDiscountMainnetBase.sol";
import {
    DeployStepLockHarness,
    DeployStepLockOwnerTransitHarness,
    VerifyStepLockHarness,
    BuyAndBurnTargetHarness,
    VerifyPauserV2WithStepLock,
    StepLockConstants,
    GateEnabledChecker
} from "./helpers/StepLockHarnesses.sol";

interface INFTMinterSLFork {
    function configs(uint256 index) external view returns (address, uint256, uint256, bool);
    function authorizedMinters(address m) external view returns (bool);
    function authorizedBurners(address m) external view returns (bool);
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

interface IERC1155SLFork {
    function safeTransferFrom(address from, address to, uint256 id, uint256 amount, bytes calldata data) external;
}

interface IPauserV2SLFork {
    function isRegistered(address c) external view returns (bool);
}

interface INudgeStreamerSLFork {
    function streams(address m, address t) external view returns (uint256, uint256, uint256, uint256);
}

interface IDonorSLFork {
    function nudgeStreamer() external view returns (address);
}

/**
 * @title StepLockMainnetConfigTest  (phStaging2:142) - no RPC needed
 * @notice The pinned addresses equal the book; the step-lock keys are the contracts the completed 142 broadcast
 *         recorded (story 158); WBTC is in the OWNER-invariant watch list.
 */
contract StepLockMainnetConfigTest is Test {
    function test_bookMatchesPinned_keysAreTheBroadcastOnes_wbtcWatched() public {
        StepLockConstants c = new StepLockConstants();
        c.checkBook();
        string[4] memory keys =
            ["NudgeStreamerV2", "NudgeDiscountLockableBatchMinter", "StepLockGate", "UsdcToWbtcAccumulator"];
        string memory progress = vm.readFile("server/deployments/progress.step-lock.1.json");
        assertEq(vm.parseJsonString(progress, ".deploymentStatus"), "completed", "142 broadcast confirmed");
        for (uint256 i = 0; i < 4; i++) {
            string memory entry = string.concat(".contracts.", keys[i]);
            assertTrue(vm.parseJsonBool(progress, string.concat(entry, ".deployed")), "deployed");
            address recorded = vm.parseJsonAddress(progress, string.concat(entry, ".address"));
            assertTrue(recorded != address(0), "progress records the deployed contract");
            assertEq(c.bookKey(keys[i]), recorded, string.concat("book == the broadcast one: ", keys[i]));
        }
        address[] memory w = c.watched();
        assertEq(w[w.length - 1], 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599, "WBTC appended to the watched set");
        assertEq(w.length, 7, "119's six tokens + WBTC");
    }

    /// @dev nft-staking:040-042 items: the cutover never calls the streamer's rescues or the lockable's rescueERC20,
    ///      and sends `setDiscountToken(USDC)` only while the discount token is unset (never a re-run).
    function test_source_noForbiddenCalls() public view {
        string memory src = vm.readFile("script/DeployMainnetStepLock.s.sol");
        string[5] memory banned =
            [".rescueFromStream(", "v2.rescueERC20(", "minter.rescueERC20(", "m.rescueERC20(", "a.rescueERC20("];
        for (uint256 i = 0; i < banned.length; i++) {
            assertEq(vm.indexOf(src, banned[i]), type(uint256).max, banned[i]);
        }
        uint256 at = vm.indexOf(src, "m.setDiscountToken(USDC);");
        assertTrue(at != type(uint256).max, "setDiscountToken present");
        string memory guard = "if (address(m.discountToken()) == address(0)) {";
        uint256 g = vm.indexOf(src, guard);
        assertTrue(g != type(uint256).max && g < at && at - g < 120, "setDiscountToken sent only while unset");
        assertEq(vm.indexOf(src, "rescueERC20(IERC20(t), OWNER"), type(uint256).max, "no rescue to OWNER");
    }
}

/**
 * @title DeployMainnetStepLockForkTest  (phStaging2:142, sprint step-lock)
 * @notice Mainnet-fork rehearsal of the step-lock cutover against the LIVE old minter 0xD412, NFTMinterV2, the V1
 *         NudgeStreamer, the six donors and PauserV2. Needs RPC_MAINNET: without it the suite SKIPS, and a skip is
 *         NOT a pass for story 142 (the story records the passing run).
 */
contract DeployMainnetStepLockForkTest is Test {
    uint256 constant FORK_BLOCK = 26_514_000;
    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F;
    address constant NUDGE_STREAMER = 0xF7e26179D6971985107AF66b078932D6484eBEAA;
    address constant OLD_ND = 0xD41235bC400BAEDD23aA416Db1F62c944981C42a;
    address constant OLD_0683 = 0x068395556b8c43eDf257DC54D109EA5910aE15c7;
    address constant GATHER_WBTC = 0xfd3775f2ccFB94b532B34B2B683e210bA4449880;
    address constant PAUSER_V2 = 0x669Ebfa5309db66683c199Cfe22516DECBe1a154;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605;
    address constant KENDU = 0xaa95f26e30001251fb905d264Aa7b00eE9dF6C18;
    address constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;
    address constant SUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD;
    address constant EYE = 0x155ff1A85F440EE0A382eA949f24CE4E0b751c65;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    string constant TMP_PREFIX = "server/deployments/progress.step-lock.1.forktest-";

    function _fork() internal returns (bool) {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return false;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        return true;
    }

    function _tmp(string memory name) internal returns (string memory path) {
        path = string.concat(TMP_PREFIX, name, ".json");
        if (vm.exists(path)) vm.removeFile(path);
    }

    function _watched() internal pure returns (address[] memory t) {
        t = new address[](7);
        t[0] = USDC;
        t[1] = PHUSD;
        t[2] = KENDU;
        t[3] = USDS;
        t[4] = SUSDS;
        t[5] = EYE;
        t[6] = WBTC;
    }

    /// @dev What scripts/confirm-step-lock-progress.js does: completed, deployed, and the enable() block.
    function _markCompleted(string memory path) internal {
        vm.writeJson('"completed"', path, ".deploymentStatus");
        string[4] memory keys =
            ["NudgeStreamerV2", "NudgeDiscountLockableBatchMinter", "StepLockGate", "UsdcToWbtcAccumulator"];
        for (uint256 i = 0; i < 4; i++) {
            vm.writeJson("true", path, string.concat(".contracts.", keys[i], ".deployed"));
        }
        vm.writeJson(vm.toString(block.number), path, ".cutover.enableBlock");
        vm.writeJson('"0xstub"', path, ".cutover.enableTx");
    }

    /// @dev The human's drain, as the story-142 `BUY_AND_BURN_MINTER=old` buy-and-burn sent it (the switch is now
    ///      removed; the harness injects the old book key). OWNER-prank mode: a forge test cannot sign with the Ledger.
    function _humanDrain() internal returns (uint256 out) {
        BuyAndBurnTargetHarness b = new BuyAndBurnTargetHarness("NudgeDiscountBatchMinter", true);
        assertEq(b.resolved(), OLD_ND, "the old book key resolves the book's NudgeDiscountBatchMinter");
        uint256 usdcIn = BatchNFTMinterNudgeDiscount(OLD_ND).pendingBuyUSDC();
        uint256 q = b.quote(OLD_ND, usdcIn);
        b.setInputs(usdcIn, (q * 9950) / 10000);
        b.run();
        out = b.lastPhusdOut();
        assertEq(BatchNFTMinterNudgeDiscount(OLD_ND).pendingBuyUSDC(), 0, "drain emptied the reserve");
    }

    function _setBooked(DeployStepLockHarness s, DeployStepLockHarness from) internal {
        s.setBooked("NudgeStreamerV2", address(from.v2()));
        s.setBooked("NudgeDiscountLockableBatchMinter", address(from.minter()));
        s.setBooked("StepLockGate", address(from.gate()));
        s.setBooked("UsdcToWbtcAccumulator", address(from.acc()));
    }

    // ---------------- preview: full run with the simulated drain, smoke, nothing written ----------------

    function test_fork_preview_fullRun_simulatedDrain_smoke_writesNothing() public {
        if (!_fork()) return;
        string memory path = _tmp("preview");
        uint256 usdcOwner = IERC20(USDC).balanceOf(OWNER);
        uint256 ethOwner = OWNER.balance;
        (, uint256 oldBuf,,) = INudgeStreamerSLFork(NUDGE_STREAMER).streams(OLD_ND, USDC);
        assertGt(oldBuf, 0, "fork block has an old V1 USDC buffer to migrate");
        assertGt(BatchNFTMinterNudgeDiscount(OLD_ND).pendingBuyUSDC(), 0, "fork block has an old reserve");

        DeployStepLockHarness s = new DeployStepLockHarness(true, path);
        s.run();
        assertTrue(s.drainSimulated(), "preview simulated the drain between runs");
        assertFalse(s.stoppedAwaitingDrain(), "preview reached the end state");
        assertTrue(s.smokeRan(), "smoke ran");
        assertEq(s.smokeHolderFree(), 2, "holder early claim delivers free == potSteps (2 < reserved 3)");
        assertGe(s.smokePublicFree(), 1, "public batch after the claim");
        assertGt(s.smokeIndex5Paid(), 1e6, "mint(5) paid a real USDC price, not sats-as-USDC dust");
        assertGe(s.smokeSweptAmount(), 1e6, "a >= 1 USDC direct transfer was swept");
        assertTrue(s.smokeDustLeft(), "sub-1e6 dust was left in place");
        assertTrue(s.smokeLockedOutReverted(), "non-holder reverted StepLock__Locked");
        assertTrue(s.smokeCooldownReverted(), "story 149: a stranger's lock in the relock cooldown reverted");
        assertTrue(s.smokeGlobalPause(), "PauserV2.pause() paused the lockable + gate");
        assertFalse(vm.exists(path), "preview must not write the progress file");
        assertEq(IERC20(USDC).balanceOf(OWNER), usdcOwner, "OWNER USDC unchanged");
        assertLe(OWNER.balance, ethOwner, "OWNER ETH non-increasing");
        console.log("PREVIEW txs:", s.txCount());
        console.log("PREVIEW exec gas (prank, excl. intrinsic):", s.gasExecTotal());
    }

    // ---------------- story 147: the escrow gate (nft-staking:043/044) ----------------

    /// @dev The preview smoke's escrow scenarios on the fork: lock by transfer (1 burned, 2 escrowed), early claim
    ///      (burned == free == 2, 1 owed) + withdraw (1 returned), lapse (whole escrow forfeited, nothing owed),
    ///      permissionless settle() no-op, the sweep lock's full claim, accounting balanced throughout.
    function test_fork_escrow_earlyClaimRefunds_lapseForfeits() public {
        if (!_fork()) return;
        string memory path = _tmp("escrow");
        DeployStepLockHarness s = new DeployStepLockHarness(true, path);
        s.run();
        assertTrue(s.smokeRan(), "smoke ran");
        assertEq(s.smokeLockBurned(), 1, "a new escrow lock burns exactly the compulsory NFT");
        assertEq(s.smokeLockEscrowed(), 2, "the rest of the transfer is escrowed (reserved 3 = 1 + 2)");
        assertTrue(s.smokeLockedOutReverted(), "non-holder reverted StepLock__Locked(holder, 3)");
        assertEq(s.smokeHolderFree(), 2, "early claim: free == potSteps (2)");
        assertEq(s.smokeClaimBurned(), 2, "early claim: burned in total (compulsory included) == free");
        assertEq(s.smokeClaimWithdrawn(), 1, "early claim: the remainder (1) is owed and withdraw() returns it");
        assertEq(s.smokeLapseForfeited(), 1, "lapse: the whole escrow (1) is forfeited and burned");
        assertTrue(s.smokeSettleNoop(), "settle() is permissionless and a no-op with nothing pending");
        assertTrue(s.smokeAccountingBalanced(), "gate accounting balanced through every escrow scenario");
        assertGe(s.smokeSweptAmount(), 1e6, "the sweep property still holds on the transfer-based lock");
        assertFalse(vm.exists(path), "preview must not write the progress file");
    }

    /// @dev OWNER's balance of EVERY NFTMinterV2 id is unchanged (not merely not-increased) after every tx AND every
    ///      smoke call of a full preview run, the escrow lock / withdraw / lapse / settle paths included. The
    ///      harness's own check runs inside each `_ownerInvariant`, so a credit reverts the run at that call.
    function test_fork_escrow_ownerNeverReceivesNfts() public {
        if (!_fork()) return;
        string memory path = _tmp("escrowowner");
        uint256[6] memory before;
        for (uint256 id = 0; id < 6; id++) {
            before[id] = INFTMinterSLFork(NFT_MINTER).balanceOf(OWNER, id);
        }
        DeployStepLockHarness s = new DeployStepLockHarness(true, path);
        s.watchOwner(_watched());
        s.watchOwnerNfts();
        s.run();
        assertTrue(s.smokeRan(), "smoke ran");
        assertEq(s.stepsWatched(), s.txCount(), "the ERC20/ETH watch saw every tx");
        assertEq(s.nftWatchChecks(), s.ownerInvariantChecks(), "the NFT watch ran at every OWNER-invariant check");
        assertGt(s.ownerInvariantChecks(), s.txCount(), "invariant ran after every tx and the post-cutover checks");
        assertGe(s.smokeEscrowOwnerChecks(), 10, "the per-call invariant ran on the escrow smoke paths");
        for (uint256 id = 0; id < 6; id++) {
            assertEq(INFTMinterSLFork(NFT_MINTER).balanceOf(OWNER, id), before[id], "OWNER NFT balance changed");
        }
    }

    /// @dev Run 1 (broadcast mode) deploys the escrow gate with nftToken == nftMinter == NFTMinterV2 and leaves it
    ///      fresh; the verifier's escrow checks pass at stage awaiting_drain.
    function test_fork_gateNftTokenIsNftMinter() public {
        if (!_fork()) return;
        string memory path = _tmp("nfttoken");
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.run();
        StepLockGate g = s.gate();
        assertTrue(s.gateDeployedThisRun(), "run 1 deployed the gate");
        assertEq(address(g.nftToken()), NFT_MINTER, "gate.nftToken() == NFTMinterV2");
        assertEq(address(g.nftMinter()), NFT_MINTER, "gate.nftMinter() == NFTMinterV2");
        assertTrue(INFTMinterSLFork(NFT_MINTER).authorizedBurners(address(g)), "gate is an authorised burner");
        (address h,,) = g.lockInfo();
        assertEq(h, address(0), "no lock on a fresh gate");
        assertEq(g.pendingBurnIndices().length, 0, "no pending burn");
        for (uint256 id = 1; id <= 5; id++) {
            (uint256 b, uint256 acct) = g.accounting(id);
            assertEq(b, 0, "fresh gate holds no NFT");
            assertEq(acct, 0, "fresh gate accounts no NFT");
        }
        _markCompleted(path);
        VerifyStepLockHarness v = new VerifyStepLockHarness(path);
        v.setBooked("NudgeStreamerV2", address(s.v2()));
        v.setBooked("NudgeDiscountLockableBatchMinter", address(s.minter()));
        v.setBooked("StepLockGate", address(g));
        v.setBooked("UsdcToWbtcAccumulator", address(s.acc()));
        v.run(); // awaiting_drain: fresh escrow gate required
        vm.removeFile(path);
    }

    // ---------------- story 149: the relock cooldown (nft-staking:046) on the cutover state ----------------

    /// @dev Run 1 deploys the gate with the 1 h cooldown (step 4 read-back) and no lock ever ended.
    function test_fork_cutoverGate_relockCooldown1h_lockEndedAtZero() public {
        if (!_fork()) return;
        string memory path = _tmp("cooldown1h");
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.run();
        StepLockGate g = s.gate();
        assertTrue(s.gateDeployedThisRun(), "run 1 deployed the gate");
        assertTrue(g.enabled(), "gate enabled in run 1");
        assertEq(g.relockCooldownHours(), 1, "relockCooldownHours == 1 (RELOCK_COOLDOWN_HOURS)");
        assertEq(g.lockEndedAt(), 0, "lockEndedAt == 0 on the fresh cutover gate");
        assertEq(g.relockAllowedAt(), 0, "relockAllowedAt == 0: no cooldown running");
        assertEq(g.MIN_RELOCK_COOLDOWN_HOURS(), 1, "MIN 1");
        assertEq(g.MAX_RELOCK_COOLDOWN_HOURS(), 168, "MAX 168");
        vm.removeFile(path);
    }

    /// @dev After a claim on the cutover state the cooldown runs: a stranger's lock transfer reverts
    ///      `StepLock__RelockCooldown(allowedAt)` (NFTs stay put) at the claim and at allowedAt - 1, and succeeds at
    ///      exactly allowedAt.
    function test_fork_relockCooldown_blocksAfterClaim_admitsAtAllowedAt() public {
        if (!_fork()) return;
        string memory path = _tmp("cooldownclaim");
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.run();
        StepLockGate g = s.gate();
        address holder = makeAddr("story149-holder");
        address stranger = makeAddr("story149-stranger");
        address donor = makeAddr("story149-donor");
        s.mintNftForTest(stranger, 2);
        s.mintNftForTest(stranger, 2);
        uint256 endedAt = s.claimForTest(holder, stranger, donor);
        uint256 allowedAt = g.relockAllowedAt();
        assertEq(allowedAt, endedAt + 1 hours, "relockAllowedAt == claim + 1 h");
        bytes memory want = abi.encodeWithSelector(StepLockGate.StepLock__RelockCooldown.selector, allowedAt);

        uint256 bal = INFTMinterSLFork(NFT_MINTER).balanceOf(stranger, 2);
        assertGe(bal, 2, "stranger holds 2 accepted id-2 NFTs");
        _expectLockRevert(address(g), stranger, 2, 2, want);
        assertEq(INFTMinterSLFork(NFT_MINTER).balanceOf(stranger, 2), bal, "refused lock: NFTs stay with the sender");

        vm.warp(allowedAt - 1);
        _expectLockRevert(address(g), stranger, 2, 2, want);
        assertEq(INFTMinterSLFork(NFT_MINTER).balanceOf(stranger, 2), bal, "refused at allowedAt - 1: NFTs stay");

        vm.warp(allowedAt);
        assertLe(s.minter().potSteps(), 2, "pot below the 2-step lock (no WouldBeLapsed)");
        assertLe(s.minter().batchPotSteps(), 2, "sizing pot below the 2-step lock");
        vm.prank(stranger);
        IERC1155SLFork(NFT_MINTER).safeTransferFrom(stranger, address(g), 2, 2, "");
        (address h, uint256 reserved, bool live) = g.lockInfo();
        assertEq(h, stranger, "new lock at exactly allowedAt");
        assertEq(reserved, 2, "reserved 2");
        assertTrue(live, "live");
        assertEq(g.lockEndedAt(), endedAt, "a new lock does not touch lockEndedAt");
        vm.removeFile(path);
    }

    /// @dev `_requireGateEnabled` accepts an owner-tuned cooldown (24 h) at stage complete; the awaiting-drain
    ///      fresh check (exact 1 h) refuses it - the documented drain-window caveat.
    function test_fork_requireGateEnabled_acceptsTunedValue_atStageComplete() public {
        if (!_fork()) return;
        string memory path = _tmp("tuned");
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.run();
        StepLockGate g = s.gate();
        vm.prank(OWNER);
        g.setRelockCooldownHours(24);
        assertEq(g.relockCooldownHours(), 24, "tuned to 24 h");

        GateEnabledChecker c = new GateEnabledChecker();
        address v2a = address(s.v2());
        address ma = address(s.minter());
        address aa = address(s.acc());
        c.check(v2a, ma, address(g), aa);
        vm.expectRevert(bytes("post: gate relockCooldownHours != RELOCK_COOLDOWN_HOURS (1) on a fresh deployment"));
        c.checkFresh(v2a, ma, address(g), aa);

        // Verifier at stage awaiting_drain fails on the tuned gate (caveat); stage complete passes.
        _markCompleted(path);
        VerifyStepLockHarness v = new VerifyStepLockHarness(path);
        v.setBooked("NudgeStreamerV2", address(s.v2()));
        v.setBooked("NudgeDiscountLockableBatchMinter", address(s.minter()));
        v.setBooked("StepLockGate", address(g));
        v.setBooked("UsdcToWbtcAccumulator", address(s.acc()));
        vm.expectRevert(bytes("post: gate relockCooldownHours != RELOCK_COOLDOWN_HOURS (1) on a fresh deployment"));
        v.run();

        _humanDrain();
        DeployStepLockHarness s2 = new DeployStepLockHarness(false, path);
        _setBooked(s2, s);
        s2.run(); // resume: step 4 accepts the tuned value within 1-168
        assertFalse(s2.stoppedAwaitingDrain(), "run 2 completes");
        assertEq(vm.parseJsonString(vm.readFile(path), ".stage"), "complete");
        v.run(); // stage complete: bounds only, 24 h accepted
        vm.removeFile(path);
    }

    function _expectLockRevert(address gate, address who, uint256 id, uint256 n, bytes memory want) internal {
        vm.expectRevert(want);
        vm.prank(who);
        IERC1155SLFork(NFT_MINTER).safeTransferFrom(who, gate, id, n, "");
    }

    // ---------------- broadcast mode: run 1 stops at step 11, drain, run 2 retires, run 3 sends 0 ----------------

    function test_fork_broadcast_twoRuns_drain_rerunZero_verifiersPass() public {
        if (!_fork()) return;
        string memory path = _tmp("broadcast");
        (, uint256 oldBuf,,) = INudgeStreamerSLFork(NUDGE_STREAMER).streams(OLD_ND, USDC);
        uint256 oldBal = IERC20(USDC).balanceOf(OLD_ND);
        uint256 reserve = BatchNFTMinterNudgeDiscount(OLD_ND).pendingBuyUSDC();

        // ---- run 1 ----
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.watchOwner(_watched());
        s.run();
        assertTrue(s.stoppedAwaitingDrain(), "run 1 refuses step 11 while the reserve is not drained");
        assertFalse(s.smokeRan(), "no smoke outside preview");
        assertEq(s.stepsWatched(), s.txCount(), "the test's own OWNER watch saw every tx");
        assertGe(s.ownerInvariantChecks(), s.txCount(), "the script asserted the OWNER invariant after every tx");
        console.log("RUN1 txs:", s.txCount());
        console.log("RUN1 exec gas (prank, excl. intrinsic):", s.gasExecTotal());
        assertTrue(INFTMinterSLFork(NFT_MINTER).authorizedMinters(OLD_ND), "step 11 not run: old still authorised");
        assertTrue(BatchNFTMinterNudgeDiscount(OLD_ND).paused(), "old frozen");
        assertFalse(IPauserV2SLFork(PAUSER_V2).isRegistered(OLD_ND), "old unregistered");

        BatchNFTMinterNudgeDiscountLockable m = s.minter();
        NudgeStreamerV2 v2 = s.v2();
        StepLockGate g = s.gate();
        UsdcToWbtcAccumulator a = s.acc();
        // Whole unreserved old pot now in the V2 USDC stream (metered), nothing transferred straight onto the minter.
        (uint256 dur, uint256 buf,,) = v2.streams(address(m), USDC);
        assertEq(dur, 30 days, "V2 USDC stream 30 days");
        assertEq(buf, oldBuf + oldBal - reserve, "V2 buffer == old V1 buffer + unreserved old balance");
        assertEq(IERC20(USDC).balanceOf(address(m)), 0, "nothing transferred straight onto the lockable");
        assertEq(IERC20(USDC).balanceOf(OLD_ND), reserve, "only the reserve stays on the old minter");
        assertEq(v2.minRestart(USDC), 1e6, "minRestart(USDC) == 1e6");
        assertTrue(g.enabled(), "gate enabled in run 1");
        (address d5,, uint256 g5, bool dis5) = INFTMinterSLFork(NFT_MINTER).configs(5);
        assertEq(d5, address(a), "index 5 -> accumulator");
        assertEq(g5, 2, "index 5 growth 2");
        assertFalse(dis5, "index 5 re-enabled");
        assertEq(INFTMinterSLFork(NFT_MINTER).balanceOf(OWNER, 5), 0, "nothing minted to OWNER");
        assertEq(
            IDonorSLFork(0x56997ea45091CBc01DB8a09E60DEDB8b3706a3D2).nudgeStreamer(), address(v2), "UniPooler on V2"
        );
        assertTrue(IPauserV2SLFork(PAUSER_V2).isRegistered(OLD_0683), "0x0683 untouched and registered");

        string memory json = vm.readFile(path);
        assertEq(vm.parseJsonString(json, ".deploymentStatus"), "pending", "pending until confirmed");
        assertEq(vm.parseJsonString(json, ".stage"), "awaiting_drain");
        assertEq(vm.parseJsonAddress(json, ".contracts.StepLockGate.address"), address(g));
        assertEq(vm.parseJsonStringArray(json, ".configSteps").length, s.txCount(), "every step recorded once");

        // ---- verifiers after run 1 (confirm + patch simulated) ----
        _markCompleted(path);
        VerifyStepLockHarness v = new VerifyStepLockHarness(path);
        vm.expectRevert(); // book still zero: "run the patcher"
        v.run();
        v.setBooked("NudgeStreamerV2", address(v2));
        v.setBooked("NudgeDiscountLockableBatchMinter", address(m));
        v.setBooked("StepLockGate", address(g));
        v.setBooked("UsdcToWbtcAccumulator", address(a));
        v.run(); // awaiting_drain: passes with the INCOMPLETE banner
        VerifyPauserV2WithStepLock pv = new VerifyPauserV2WithStepLock();
        vm.expectRevert();
        pv.run();
        pv.add(address(m));
        pv.add(address(g));
        pv.remove(OLD_ND);
        pv.run();

        // ---- the human's drain, then run 2 ----
        _humanDrain();
        DeployStepLockHarness s2 = new DeployStepLockHarness(false, path);
        _setBooked(s2, s);
        s2.watchOwner(_watched());
        s2.run();
        assertFalse(s2.stoppedAwaitingDrain(), "run 2 completes");
        assertEq(s2.deployedThisRun(), 0, "run 2 adopts, deploys nothing");
        assertEq(s2.txCount(), 2, "run 2 sends only step 11 (revoke + incrementAuthVersion)");
        assertFalse(INFTMinterSLFork(NFT_MINTER).authorizedMinters(OLD_ND), "old minter retired");
        json = vm.readFile(path);
        assertEq(vm.parseJsonString(json, ".stage"), "complete");
        assertEq(vm.parseJsonString(json, ".deploymentStatus"), "completed", "status preserved (nothing deployed)");

        // ---- run 3: nothing ----
        DeployStepLockHarness s3 = new DeployStepLockHarness(false, path);
        _setBooked(s3, s);
        s3.run();
        assertEq(s3.txCount(), 0, "finished cutover: re-run sends 0 transactions");

        // ---- verifier, stage complete ----
        v.run();
        pv.run();

        // ---- buy-and-burn targeting after the cutover ----
        _buyAndBurnLockable(m);
        vm.removeFile(path);
    }

    /// @dev A public batch reserves pot USDC on the lockable; the production buy-and-burn then buys with it.
    function _buyAndBurnLockable(BatchNFTMinterNudgeDiscountLockable m) internal {
        vm.warp(vm.getBlockTimestamp() + 61 days);
        address batcher = makeAddr("story142-test-batcher");
        (uint256 free, uint256 total,, uint256 paidCost,,,, bool lockedOut) = m.previewBatchFor(batcher);
        assertFalse(lockedOut);
        assertGt(free, 0, "metered migrated pot is batchable");
        deal(USDS, batcher, paidCost * 2);
        address[] memory tokens = m.getBonusTokens();
        uint256[] memory mins = new uint256[](tokens.length);
        (, uint8 boost,,) = m.previewBoost();
        vm.startPrank(batcher);
        IERC20(USDS).approve(address(m), paidCost * 2);
        m.batchMint(total, boost, batcher, paidCost * 2, tokens, mins);
        vm.stopPrank();
        uint256 reserve = m.pendingBuyUSDC();
        assertGt(reserve, 0, "batch reserved pot USDC");

        BuyAndBurnTargetHarness lk = new BuyAndBurnTargetHarness("NudgeDiscountLockableBatchMinter", true);
        lk.setLockableBooked(address(m));
        assertEq(lk.resolved(), address(m), "the lockable key resolves the (fork-deployed) lockable minter");
        uint256 q = lk.quote(address(m), reserve);
        lk.setInputs(reserve, (q * 9950) / 10000);
        uint256 ownerPh = IERC20(PHUSD).balanceOf(OWNER);
        lk.run();
        assertEq(m.pendingBuyUSDC(), 0, "lockable reserve bought");
        assertEq(IERC20(PHUSD).balanceOf(OWNER), ownerPh, "OWNER received no phUSD");
    }

    // ---------------- negative: a design that credits OWNER for one tx is refused at that tx ----------------

    function test_fork_ownerTransit_refusedPerTx() public {
        if (!_fork()) return;
        string memory path = _tmp("transit");
        DeployStepLockOwnerTransitHarness s = new DeployStepLockOwnerTransitHarness(false, path);
        vm.expectPartialRevert(NudgeDiscountMainnetBase.OwnerBalanceIncreased.selector);
        s.run();
        if (vm.exists(path)) vm.removeFile(path);
    }

    // ---------------- the enable() guard: skipping equalisation reverts at gate.enable() ----------------

    function test_fork_enableGuard_revertsWithoutEqualisation() public {
        if (!_fork()) return;
        string memory path = _tmp("noequal");
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.setSkipEqualisation(true);
        vm.expectPartialRevert(StepLockGate.StepLock__PriceSpread.selector);
        s.run();
        if (vm.exists(path)) vm.removeFile(path);
    }

    // ---------------- index 5 is never re-enabled at an unequal price ----------------

    function test_fork_index5_unequalPrice_reenableRefused() public {
        if (!_fork()) return;
        string memory path = _tmp("unequal5");
        DeployStepLockHarness s = new DeployStepLockHarness(false, path);
        s.setIndex5PriceOffset(1);
        vm.expectRevert(bytes("step 9: refusing to re-enable index 5 - its price is not the equalised protocol price"));
        s.run();
        if (vm.exists(path)) vm.removeFile(path);
    }

    // ---------------- step 11 refusal in preview without the simulated drain ----------------

    function test_fork_preview_withoutDrain_stopsAtStep11() public {
        if (!_fork()) return;
        string memory path = _tmp("nodrain");
        DeployStepLockHarness s = new DeployStepLockHarness(true, path);
        s.setPreviewDrain(false);
        s.run();
        assertTrue(s.stoppedAwaitingDrain(), "step 11 refused with a non-zero reserve");
        assertFalse(s.smokeRan(), "no smoke before the end state");
        assertTrue(INFTMinterSLFork(NFT_MINTER).authorizedMinters(OLD_ND), "old minter not retired");
        assertTrue(s.gate().enabled(), "steps 0-10 still ran");
    }
}
