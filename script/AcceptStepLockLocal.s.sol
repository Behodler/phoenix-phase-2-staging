// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "@forge-std/Script.sol";
import {Vm} from "@forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {MockRewardToken} from "../src/mocks/MockRewardToken.sol";
import {MockUSDS} from "../src/mocks/MockUSDS.sol";
import {MockSkyPSM} from "../src/mocks/MockSkyPSM.sol";

/// @dev One-transaction "direct USDC transfer + batchMint" (the same-tx donation case of nft-staking:038/042).
contract StepLockDirectTransferBatcher {
    function transferAndBatch(
        BatchNFTMinterNudgeDiscountLockable m,
        IERC20 usdc,
        uint256 amount,
        uint256 expectedTotal,
        address[] calldata bonusTokens,
        uint256[] calldata mins
    ) external {
        usdc.transfer(address(m), amount);
        m.batchMint(expectedTotal, 0, address(this), type(uint256).max, bonusTokens, mins);
    }
}

/// @title  AcceptStepLockLocal
/// @notice Story 141, rewritten for the ESCROW gate by story 146 (nft-staking:043/044). Anvil acceptance for
///         DeployMocks Phase 11.21 (step lock), run against a live anvil after `npm run dev`
///         (`npm run step-lock:acceptance-local`). SIMULATION ONLY - never pass --broadcast: forge forks the
///         anvil state, so the chain is left exactly as DeployMocks left it, and `vm.warp` / `vm.prank` act
///         on the fork only. Nothing is sent to any owner EOA: the actors are throwaway keys derived below;
///         the deployer is never an actor.
///
///         A lock is an ERC1155 transfer of protocol NFTs to the gate
///         (`nft.safeBatchTransferFrom(holder, gate, ids, amounts, "")`, `operator == from`); a NEW lock burns
///         one NFT of `ids[0]` at once and escrows the rest. Every step asserts the locker's, the bystander's
///         and the gate's balance of every protocol id, and that `gate.accounting(id)` balances
///         (`balanceOf(gate, id) == escrow + pendingBurn + totalOwed`).
///
///         The pot is filled ONLY through `NudgeStreamerV2.collectNudge` plus a warp past the stream
///         window, because with a streamer set the lockable minter sizes batches from the METERED pot
///         (nft-staking:042). Scenario:
///           1. NEW lock of mixed ids [1, 3] x [2, 1] (reserved 3): one index-1 NFT burned at once, one
///              index-1 and one index-3 escrowed;
///           2. pot at 2 whole steps (< reserved): a non-holder `batchMint` reverts `StepLock__Locked`; so does
///              a same-transaction direct USDC transfer + batchMint; a non-holder TRANSFER to the gate reverts
///              `StepLock__Locked` and the NFT stays with the sender;
///           3. early claim: the holder's batch delivers `free` = 2 (< reserved); exactly `free` NFTs are
///              burned in total (the compulsory one plus one from escrow, ascending index: id 1), the
///              remainder (id 3) shows in `owed`, and `withdraw(ids)` returns it; a second withdraw reverts
///              `StepLock__NothingOwed`; the lock ends and `lockEndedAt` is the claim's timestamp (story 148,
///              nft-staking:046: the relock cooldown starts);
///           4. relock cooldown (replaces the public-batch gap rule): a new lock transfer reverts
///              `StepLock__RelockCooldown(allowedAt)` with `allowedAt == claim + 1 h` (NFTs stay with the
///              sender); it still reverts at `allowedAt - 1`; at exactly `allowedAt` (pot handled at that
///              timestamp, never by a warp) the bystander locks [2] x [2] (one burned, one escrowed);
///           4a. owner setter: during the running cooldown `setRelockCooldownHours(2)` moves `relockAllowedAt()`
///              out by 1 h at once (R3), `RelockCooldownSet(1, 2)` is emitted, 0 and 169 revert
///              `StepLock__RelockCooldownOutOfRange`, and setting it back to 1 restores `allowedAt`;
///           5. lapse: a separate-transaction direct transfer (>= 1 USDC) is swept into V2, the lock lapses on
///              schedule once the swept USDC meters in to `reserved + 1` steps, and the public batch forfeits
///              the WHOLE escrow, burned in that same transaction (nothing owed, nothing pending); that
///              lapse-ending batch starts the relock cooldown (`lockEndedAt` == its timestamp, R2);
///           5a. `settle()` with nothing pending is a no-op (no event, no balance change);
///           5b. dust below `SWEEP_FLOOR_USDC` stays unswept (`availablePotUSDC` shows it, raw - metered
///              < 1e6), a sub-`minRestart` `collectNudge` credits the buffer without changing
///              `rewardPerSecond`, and `previewBatch` equals the batch outcome after a direct transfer;
///           6. index 5: `mint(5)` pulls USDC at the equalised price and leaves it on the accumulator.
contract AcceptStepLockLocal is Script {
    uint256 internal constant STEP_INDEX = 4;
    uint256 internal constant WBTC_INDEX = 5;

    BatchNFTMinterNudgeDiscountLockable internal m;
    StepLockGate internal gate;
    NudgeStreamerV2 internal v2;
    NFTMinterV2 internal nft;
    UsdcToWbtcAccumulator internal acc;
    MockRewardToken internal usdc;
    MockUSDS internal usds;
    MockSkyPSM internal psm;

    address internal holder = vm.addr(uint256(keccak256("story-141 step-lock holder")));
    address internal stranger = vm.addr(uint256(keccak256("story-141 step-lock stranger")));
    address internal donor = vm.addr(uint256(keccak256("story-141 step-lock donor")));
    address internal minter5 = vm.addr(uint256(keccak256("story-141 index-5 minter")));

    function run() external {
        require(block.chainid == 31337, "AcceptStepLockLocal: local only");
        _load();

        _step1Lock();
        _step2NonHolderLocked();
        _step3EarlyClaimAndWithdraw();
        _step4RelockCooldown();
        _step5SweepAndLapse();
        _step5aSettleNoOp();
        _step5bDustRestartPreview();
        _step6Index5();
        console.log("ACCEPTANCE PASSED");
    }

    // ------------------------------------------------------------------ setup

    function _load() internal {
        string memory json = vm.readFile("server/deployments/progress.31337.json");
        m = BatchNFTMinterNudgeDiscountLockable(_addr(json, "NudgeDiscountLockableBatchMinter"));
        gate = StepLockGate(_addr(json, "StepLockGate"));
        v2 = NudgeStreamerV2(_addr(json, "NudgeStreamerV2"));
        nft = NFTMinterV2(_addr(json, "NFTMinterV2"));
        acc = UsdcToWbtcAccumulator(_addr(json, "UsdcToWbtcAccumulator"));
        usdc = MockRewardToken(_addr(json, "MockUSDC"));
        usds = MockUSDS(_addr(json, "MockUSDS"));
        psm = MockSkyPSM(_addr(json, "MockSkyPSM"));

        require(address(m.lockGate()) == address(gate) && gate.enabled(), "gate not wired + enabled");
        require(m.nudgeStreamer() == address(v2), "lockable minter does not stream from V2");
        require(v2.minRestart(address(usdc)) == m.SWEEP_FLOOR_USDC(), "V2 minRestart(USDC) != SWEEP_FLOOR_USDC");
        require(psm.tin() == 0, "MockSkyPSM tin must be 0 for the step maths below");
        (address d5,,,) = nft.configs(WBTC_INDEX);
        require(d5 == address(acc) && acc.primeToken() == address(usdc), "index 5 is not the USDC accumulator");
        console.log("NudgeDiscountLockableBatchMinter:", address(m));
        console.log("StepLockGate:", address(gate));
    }

    function _addr(string memory json, string memory key) internal pure returns (address) {
        return vm.parseJsonAddress(json, string.concat(".contracts.", key, ".address"));
    }

    // ------------------------------------------------------------------ pot control

    /// @dev USDC (6dp) for one whole step: P0 (USDS 18dp) / conversion factor, rounded up (tin == 0).
    function _stepUSDC() internal view returns (uint256) {
        (, uint256 p0,,) = nft.configs(STEP_INDEX);
        return Math.ceilDiv(p0, psm.to18ConversionFactor());
    }

    function _warpPastWindow() internal {
        (uint256 duration,,,) = v2.streams(address(m), address(usdc));
        require(duration > 0 && duration <= 30 days, "V2 USDC stream duration out of range");
        vm.warp(vm.getBlockTimestamp() + 2 * duration + 1);
    }

    /// @dev Raw pot the minter sees for sizing, stream accrual included.
    function _rawPotUSDC() internal view returns (uint256) {
        return m.availablePotUSDC() + v2.pendingStream(address(m), address(usdc));
    }

    /// @dev Drain the pot below one step with throwaway public batches (only when no lock is live).
    function _drain() internal {
        _warpPastWindow();
        for (uint256 guard; guard < 12; ++guard) {
            (uint256 free, uint256 total,,,,,,) = m.previewBatchFor(stranger);
            if (free == 0) break;
            _batch(stranger, total);
            _warpPastWindow();
        }
        require(m.potSteps() == 0, "pot did not drain below one step");
    }

    /// @dev Tops the pot up through V2 to `n` whole steps plus half a step, then meters it all in.
    function _fundSteps(uint256 n) internal {
        _warpPastWindow();
        uint256 target = n * _stepUSDC() + _stepUSDC() / 2;
        uint256 pot = _rawPotUSDC();
        require(target > pot, "organic pot already above the scenario target");
        _donate(target - pot);
        _warpPastWindow();
        require(m.potSteps() == n, "metered potSteps did not land at the scenario target");
        require(m.batchPotSteps() == n, "batchPotSteps must equal potSteps with a streamer set");
    }

    function _donate(uint256 amount) internal {
        usdc.mint(donor, amount);
        vm.startPrank(donor);
        usdc.approve(address(v2), amount);
        v2.collectNudge(address(m), address(usdc), amount);
        vm.stopPrank();
    }

    function _zeroMins() internal view returns (address[] memory tokens, uint256[] memory mins) {
        tokens = m.getBonusTokens();
        mins = new uint256[](tokens.length);
    }

    /// @dev `who` batch-mints with the live boost quote and a USDS budget; returns `free`.
    function _batch(address who, uint256 total) internal returns (uint256 free) {
        (,,, uint256 paidCost,,,,) = m.previewBatchFor(who);
        uint256 budget = paidCost + paidCost / 100 + 1;
        usds.mint(who, budget);
        (address[] memory tokens, uint256[] memory mins) = _zeroMins();
        (, uint8 boost,,) = m.previewBoost();
        vm.startPrank(who);
        usds.approve(address(m), budget);
        (, free,) = m.batchMint(total, boost, who, budget, tokens, mins);
        usds.approve(address(m), 0);
        vm.stopPrank();
    }

    /// @dev Mints `count` NFTs of `index` to `who`, paying the live USDC price each time.
    ///      Story 154 (protocol-nft-v2): DeployMocks Phase 11.23 disables V1 minting (indices 1/2/3) while V1
    ///      NFTs stay lockable. This scenario still locks V1 ids, so a disabled index is re-enabled by its owner
    ///      for these fixture mints only and disabled again straight after. This is a SIMULATION (no --broadcast):
    ///      the fork is thrown away and the chain keeps index 1/2/3 disabled.
    function _mintProtocolNFTs(address who, uint256 index, uint256 count) internal {
        (,,, bool disabled) = nft.configs(index);
        if (disabled) {
            vm.prank(nft.owner());
            nft.setDispatcherDisabled(index, false);
        }
        for (uint256 i; i < count; ++i) {
            (, uint256 price,,) = nft.configs(index);
            usdc.mint(who, price);
            vm.startPrank(who);
            usdc.approve(address(nft), price);
            nft.mint(index, who);
            vm.stopPrank();
        }
        if (disabled) {
            vm.prank(nft.owner());
            nft.setDispatcherDisabled(index, true);
        }
    }

    // ------------------------------------------------------------------ scenario

    // ------------------------------------------------------------------ escrow bookkeeping

    /// @dev Balances of the protocol lock ids 1-3 for the locker, the bystander and the gate.
    struct Snap {
        uint256[4] holder;
        uint256[4] stranger;
        uint256[4] gate;
        uint256[4] supply;
    }

    function _snap() internal view returns (Snap memory x) {
        for (uint256 id = 1; id <= 3; ++id) {
            x.holder[id] = nft.balanceOf(holder, id);
            x.stranger[id] = nft.balanceOf(stranger, id);
            x.gate[id] = nft.balanceOf(address(gate), id);
            x.supply[id] = nft.totalSupply(id);
        }
    }

    /// @dev `balanceOf(gate, id) == escrow + pendingBurn + totalOwed` for every protocol id (and 4/5, which the
    ///      gate must never hold).
    function _requireBalanced(string memory step) internal view {
        for (uint256 id = 1; id <= WBTC_INDEX; ++id) {
            (uint256 bal, uint256 acct) = gate.accounting(id);
            require(bal == acct, string.concat(step, ": gate accounting unbalanced"));
            require(bal == gate.escrowOf(id) + gate.pendingBurn(id) + gate.totalOwed(id), step);
        }
    }

    function _requireNothingPending(string memory step) internal view {
        require(gate.pendingBurnIndices().length == 0, string.concat(step, ": burns left pending"));
        for (uint256 id = 1; id <= 3; ++id) {
            require(gate.pendingBurn(id) == 0, string.concat(step, ": pendingBurn non-zero"));
        }
    }

    function _one(uint256 v) internal pure returns (uint256[] memory a) {
        a = new uint256[](1);
        a[0] = v;
    }

    function _two(uint256 x, uint256 y) internal pure returns (uint256[] memory a) {
        a = new uint256[](2);
        a[0] = x;
        a[1] = y;
    }

    /// @dev A lock transfer by `who` (operator == from) that must revert with `want`.
    function _lockReverts(address who, uint256[] memory ids, uint256[] memory amounts, bytes memory want)
        internal
        returns (bool)
    {
        vm.prank(who);
        (bool ok, bytes memory ret) = address(nft).call(
            abi.encodeCall(IERC1155.safeBatchTransferFrom, (who, address(gate), ids, amounts, bytes("")))
        );
        return !ok && keccak256(ret) == keccak256(want);
    }

    // ------------------------------------------------------------------ scenario

    function _step1Lock() internal {
        // Everyone's protocol NFTs up front: the mints' Uniboost donations stream into the pot, drained below.
        _mintProtocolNFTs(holder, 1, 2);
        _mintProtocolNFTs(holder, 3, 1);
        _mintProtocolNFTs(stranger, 3, 1); // for the non-holder transfer of step 2
        _mintProtocolNFTs(stranger, 2, 2); // the bystander's own lock in step 4
        _drain();
        Snap memory b = _snap();
        require(b.holder[1] >= 2 && b.holder[3] >= 1, "holder lacks the NFTs to lock");
        require(b.gate[1] == 0 && b.gate[2] == 0 && b.gate[3] == 0, "gate must start empty");

        vm.prank(holder);
        nft.safeBatchTransferFrom(holder, address(gate), _two(1, 3), _two(2, 1), "");

        Snap memory a = _snap();
        require(a.holder[1] == b.holder[1] - 2 && a.holder[3] == b.holder[3] - 1, "locker must send [2, 1]");
        require(a.holder[2] == b.holder[2], "locker id 2 untouched");
        for (uint256 id = 1; id <= 3; ++id) {
            require(a.stranger[id] == b.stranger[id], "bystander balances untouched by the lock");
        }
        require(a.supply[1] == b.supply[1] - 1, "a new lock burns exactly one NFT of ids[0] (id 1)");
        require(a.supply[3] == b.supply[3] && a.supply[2] == b.supply[2], "no other id burned");
        require(a.gate[1] == 1 && a.gate[3] == 1 && a.gate[2] == 0, "gate escrows the rest: 1 x id1, 1 x id3");
        require(gate.escrowOf(1) == 1 && gate.escrowOf(3) == 1, "escrow view");
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == holder && reserved == 3 && live, "lock not recorded live for the holder with reserved 3");
        _requireBalanced("1");
        console.log("1. lock [1,3] x [2,1]: reserved 3, one id-1 burned at once, id-1 + id-3 escrowed");
    }

    function _step2NonHolderLocked() internal {
        _fundSteps(2); // potSteps 2 < reserved 3: live, and the holder will claim early
        (,, bool live) = gate.lockInfo();
        require(live, "lock must stay live below reserved + 1");

        (uint256 freeS,,,,,,, bool lockedOut) = m.previewBatchFor(stranger);
        require(lockedOut && freeS == 0, "previewBatchFor(stranger) must report lockedOut");
        (, uint256 totalH,,,,,,) = m.previewBatchFor(holder);
        (address[] memory tokens, uint256[] memory mins) = _zeroMins();
        bytes memory want = abi.encodeWithSelector(StepLockGate.StepLock__Locked.selector, holder, uint256(3));

        usds.mint(stranger, 1_000e18);
        vm.startPrank(stranger);
        usds.approve(address(m), 1_000e18);
        (bool ok, bytes memory ret) =
            address(m).call(abi.encodeCall(m.batchMint, (totalH, uint8(0), stranger, uint256(1_000e18), tokens, mins)));
        usds.approve(address(m), 0);
        vm.stopPrank();
        require(
            !ok && keccak256(ret) == keccak256(want), "non-holder batchMint must revert StepLock__Locked(holder, 3)"
        );

        // Same transaction: a direct USDC transfer of 3 whole steps, then batchMint. The transfer is
        // swept into the stream at entry and never counts toward the metered pot, so the lock holds.
        StepLockDirectTransferBatcher bt = new StepLockDirectTransferBatcher();
        uint256 amount = 3 * _stepUSDC();
        usdc.mint(address(bt), amount);
        (ok, ret) = address(bt)
            .call(abi.encodeCall(bt.transferAndBatch, (m, IERC20(address(usdc)), amount, totalH, tokens, mins)));
        require(!ok && keccak256(ret) == keccak256(want), "same-tx transfer + batchMint must revert StepLock__Locked");

        // A non-holder lock transfer during the live lock reverts; the NFT stays with the sender.
        Snap memory b = _snap();
        vm.prank(stranger);
        (ok, ret) = address(nft).call(
            abi.encodeCall(IERC1155.safeTransferFrom, (stranger, address(gate), uint256(3), uint256(1), bytes("")))
        );
        require(!ok && keccak256(ret) == keccak256(want), "non-holder transfer must revert StepLock__Locked");
        Snap memory a = _snap();
        for (uint256 id = 1; id <= 3; ++id) {
            require(a.stranger[id] == b.stranger[id], "the non-holder keeps its NFTs");
            require(a.holder[id] == b.holder[id] && a.gate[id] == b.gate[id], "nothing moved on a rejected lock");
        }
        _requireBalanced("2");
        console.log("2. non-holder batchMint, same-tx transfer + batchMint and non-holder lock transfer all revert");
    }

    function _step3EarlyClaimAndWithdraw() internal {
        (uint256 free, uint256 total,,,,,, bool lockedOut) = m.previewBatchFor(holder);
        require(!lockedOut && free == 2, "holder preview: free = min(pot 2, reserved 3) = 2");
        (uint256 overflowFree,,,) = m.previewBoost();
        require(overflowFree == 0, "the lock cap must never feed overflow");
        uint256 potBefore = _rawPotUSDC();
        uint256 reserveBefore = m.pendingBuyUSDC();
        Snap memory b = _snap();

        uint256 got = _batch(holder, total);
        require(got == 2, "holder batch must mint free == 2");
        uint256 reservedUSDC = m.pendingBuyUSDC() - reserveBefore;
        require(reservedUSDC < potBefore, "the batch must not reserve the whole pot");
        require(m.availablePotUSDC() > 0, "leftover pot must stay for the next batch");

        Snap memory a = _snap();
        // k == free == 2 burned in total: the compulsory id-1 at lock time plus k - 1 = 1 from escrow, in
        // ascending index order, so escrowed id 1 is burned now and id 3 is owed back.
        uint256 burnedAtLock = 1;
        uint256 burnedAtClaim = (b.supply[1] - a.supply[1]) + (b.supply[3] - a.supply[3]);
        require(burnedAtLock + burnedAtClaim == got, "burned in total == free delivered");
        require(b.supply[1] - a.supply[1] == 1 && a.supply[3] == b.supply[3], "ascending order: escrowed id 1 burns");
        require(a.gate[1] == 0 && a.gate[3] == 1, "gate keeps only the owed id 3");
        require(gate.owed(holder, 3) == 1 && gate.owed(holder, 1) == 0, "remainder owed to the holder");
        require(gate.totalOwed(3) == 1 && gate.escrowOf(1) == 0 && gate.escrowOf(3) == 0, "escrow emptied");
        _requireNothingPending("3 claim");
        (address h,,) = gate.lockInfo();
        require(
            h == address(0) && gate.lockEndedAt() == vm.getBlockTimestamp(),
            "claim must end the lock and start the relock cooldown (lockEndedAt == claim timestamp)"
        );
        require(
            gate.relockAllowedAt() == vm.getBlockTimestamp() + gate.relockCooldownHours() * 1 hours,
            "relockAllowedAt must be the claim timestamp + relockCooldownHours"
        );
        _requireBalanced("3 claim");

        // Pull the refund.
        vm.prank(holder);
        gate.withdraw(_two(1, 3));
        Snap memory w = _snap();
        require(w.holder[3] == a.holder[3] + 1 && w.holder[1] == a.holder[1], "withdraw returns the owed id 3 only");
        require(w.gate[3] == 0 && gate.owed(holder, 3) == 0 && gate.totalOwed(3) == 0, "nothing owed after withdraw");
        for (uint256 id = 1; id <= 3; ++id) {
            require(w.stranger[id] == b.stranger[id], "bystander untouched by the claim and withdraw");
        }
        vm.prank(holder);
        (bool ok, bytes memory ret) = address(gate).call(abi.encodeCall(gate.withdraw, (_two(1, 3))));
        require(
            !ok
                && keccak256(ret) == keccak256(abi.encodeWithSelector(StepLockGate.StepLock__NothingOwed.selector)),
            "a second withdraw must revert StepLock__NothingOwed"
        );
        _requireBalanced("3 withdraw");
        console.log("3. early claim: free 2 == burned 2 (id 1 x2), id 3 owed then withdrawn; lock ended");
    }

    function _step4RelockCooldown() internal {
        // Story 148 (nft-staking:046): the claim in step 3 started a 1 h relock cooldown. No warp since.
        require(gate.relockCooldownHours() == 1, "the local gate deploys with a 1 h relock cooldown");
        uint256 claimTs = gate.lockEndedAt();
        uint256 allowedAt = gate.relockAllowedAt();
        require(claimTs != 0 && allowedAt == claimTs + 3600, "relockAllowedAt must be the claim timestamp + 3600");
        require(vm.getBlockTimestamp() < allowedAt, "the cooldown must still be running");
        bytes memory want = abi.encodeWithSelector(StepLockGate.StepLock__RelockCooldown.selector, allowedAt);

        Snap memory b = _snap();
        require(
            _lockReverts(stranger, _one(2), _one(2), want),
            "a new lock inside the cooldown must revert StepLock__RelockCooldown(claim + 3600)"
        );
        Snap memory a = _snap();
        require(
            a.stranger[2] == b.stranger[2] && a.gate[2] == 0 && a.supply[2] == b.supply[2],
            "rejected lock: NFTs stay with the sender, nothing burned"
        );

        _step4aOwnerSetter(allowedAt);

        // One second short of the boundary: still refused, with the same allowedAt.
        vm.warp(allowedAt - 1);
        require(_lockReverts(stranger, _one(2), _one(2), want), "a lock at allowedAt - 1 must still revert");
        a = _snap();
        require(a.stranger[2] == b.stranger[2] && a.gate[2] == 0, "rejected lock at allowedAt - 1: NFTs stay");

        // Exactly at the boundary. The 2-step lock still hits `WouldBeLapsed` if the pot is above 2 steps,
        // so bring it down with a public batch AT THIS TIMESTAMP (no warp; with no lock recorded the batch
        // writes nothing to the gate, so `lockEndedAt` is unchanged).
        vm.warp(allowedAt);
        if (m.potSteps() > 0 || m.batchPotSteps() > 0) {
            (, uint256 total,,,,,,) = m.previewBatchFor(holder);
            _batch(holder, total);
        }
        require(m.potSteps() <= 2 && m.batchPotSteps() <= 2, "pot must be at most 2 steps for the 2-step lock");
        require(gate.lockEndedAt() == claimTs && gate.relockAllowedAt() == allowedAt, "public batch moved the cooldown");

        b = _snap();
        vm.prank(stranger);
        nft.safeTransferFrom(stranger, address(gate), 2, 2, "");
        a = _snap();
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == stranger && reserved == 2 && live, "new lock at exactly allowedAt");
        require(a.stranger[2] == b.stranger[2] - 2 && a.supply[2] == b.supply[2] - 1, "one id-2 burned at once");
        require(a.gate[2] == 1 && gate.escrowOf(2) == 1, "one id-2 escrowed");
        for (uint256 id = 1; id <= 3; ++id) {
            require(a.holder[id] == b.holder[id], "the former holder is a bystander now");
        }
        require(gate.lockEndedAt() == claimTs, "a new lock does not touch lockEndedAt");
        _requireBalanced("4");
        console.log("4. relock cooldown: lock reverts RelockCooldown(allowedAt) until claim + 1 h, at allowedAt:", allowedAt);
        console.log("   new lock [2] x [2] at exactly allowedAt ok");
    }

    /// @dev Owner setter during a running cooldown (R3: applies at once, the gate stores `lockEndedAt`, not a
    ///      deadline). Leaves the cooldown at 1 h and `relockAllowedAt() == allowedAt`, as it found it.
    function _step4aOwnerSetter(uint256 allowedAt) internal {
        address owner_ = gate.owner();
        require(gate.MIN_RELOCK_COOLDOWN_HOURS() == 1 && gate.MAX_RELOCK_COOLDOWN_HOURS() == 168, "bounds 1-168");

        vm.recordLogs();
        vm.prank(owner_);
        gate.setRelockCooldownHours(2);
        require(_cooldownSetEmitted(1, 2), "setRelockCooldownHours(2) must emit RelockCooldownSet(1, 2)");
        require(gate.relockCooldownHours() == 2, "relockCooldownHours must read 2");
        require(gate.relockAllowedAt() == allowedAt + 3600, "2 h must extend the running cooldown by 3600 s");

        for (uint256 i; i < 2; ++i) {
            uint256 bad = i == 0 ? 0 : 169;
            vm.prank(owner_);
            (bool ok, bytes memory ret) = address(gate).call(abi.encodeCall(gate.setRelockCooldownHours, (bad)));
            require(
                !ok
                    && keccak256(ret)
                        == keccak256(
                            abi.encodeWithSelector(StepLockGate.StepLock__RelockCooldownOutOfRange.selector, bad)
                        ),
                "an out-of-range cooldown (0 / 169) must revert StepLock__RelockCooldownOutOfRange"
            );
        }
        vm.prank(stranger);
        (bool ok2,) = address(gate).call(abi.encodeCall(gate.setRelockCooldownHours, (1)));
        require(!ok2, "a non-owner must not set the cooldown");

        vm.recordLogs();
        vm.prank(owner_);
        gate.setRelockCooldownHours(1);
        require(_cooldownSetEmitted(2, 1), "setRelockCooldownHours(1) must emit RelockCooldownSet(2, 1)");
        require(gate.relockCooldownHours() == 1 && gate.relockAllowedAt() == allowedAt, "back to 1 h restores allowedAt");
        console.log("4a. owner setter: 2 h extends relockAllowedAt by 3600, 0/169 refused, back to 1 h");
    }

    function _cooldownSetEmitted(uint256 previous, uint256 current) internal view returns (bool) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (
                logs[i].emitter == address(gate) && logs[i].topics.length == 1
                    && logs[i].topics[0] == StepLockGate.RelockCooldownSet.selector
                    && keccak256(logs[i].data) == keccak256(abi.encode(previous, current))
            ) return true;
        }
        return false;
    }

    function _step5SweepAndLapse() internal {
        // A separate-transaction direct transfer of 3 whole steps (>= SWEEP_FLOOR_USDC) is swept into V2
        // by the next sweep (batchMint / lock / the permissionless sweepUnmetered), not left in the pot.
        uint256 amount = 3 * _stepUSDC();
        require(amount >= m.SWEEP_FLOOR_USDC(), "transfer must be >= the sweep floor");
        (, uint256 bufBefore,,) = v2.streams(address(m), address(usdc));
        // collectNudge (inside the sweep) first settles the accrued stream OUT of the buffer to the minter.
        uint256 pendingBefore = v2.pendingStream(address(m), address(usdc));
        usdc.mint(donor, amount);
        vm.prank(donor);
        usdc.transfer(address(m), amount);
        m.sweepUnmetered();
        (, uint256 bufAfter,,) = v2.streams(address(m), address(usdc));
        require(bufAfter >= bufBefore - pendingBefore + amount, "V2 buffer must grow by the swept transfer");
        require(m.batchPotSteps() == m.potSteps(), "raw (sizing) pot == metered after the sweep");
        (,, bool live) = gate.lockInfo();
        require(live, "the swept transfer must not lapse the lock in its own transaction");

        // On schedule: once the swept USDC meters in, the pot holds >= reserved + 1 steps -> lapsed.
        _warpPastWindow();
        require(m.potSteps() >= 3, "swept USDC did not meter back in");
        (,, live) = gate.lockInfo();
        require(!live, "the 2-step lock must lapse at reserved + 1 metered steps");

        Snap memory b = _snap();
        uint256 potSteps = m.potSteps();
        (, uint256 total,,,,,,) = m.previewBatchFor(holder);
        uint256 got = _batch(holder, total); // the public (here the former holder) mints the whole pot
        require(got == Math.min(potSteps, m.maxFreePerBatch()), "a lapsed lock: public batch mints the whole pot");
        (address h,,) = gate.lockInfo();
        require(h == address(0), "the public batch ends the lapsed lock");
        // R2 (story 148, nft-staking:046): the lapse-ending public batch starts the relock cooldown.
        require(gate.lockEndedAt() == vm.getBlockTimestamp(), "the lapse-ending batch must set lockEndedAt");
        require(gate.relockAllowedAt() == vm.getBlockTimestamp() + 3600, "lapse: relockAllowedAt == batch + 3600");

        // Forfeit: the whole escrow (one id 2) burned in this transaction; nothing owed back to the locker.
        Snap memory a = _snap();
        require(a.supply[2] == b.supply[2] - 1 && a.gate[2] == 0, "lapse forfeits and burns the whole escrow");
        require(a.stranger[2] == b.stranger[2], "the lapsed locker gets nothing back");
        require(gate.owed(stranger, 2) == 0 && gate.totalOwed(2) == 0 && gate.escrowOf(2) == 0, "nothing owed");
        for (uint256 id = 1; id <= 3; ++id) {
            require(a.holder[id] == b.holder[id], "the public minter's protocol NFTs untouched");
        }
        _requireNothingPending("5");
        _requireBalanced("5");
        console.log("5. swept transfer meters in, 2-step lock lapses; public batch free:", got);
        console.log("   lapse forfeited the escrow: burned in the same transaction, nothing owed; cooldown started");
    }

    function _step5aSettleNoOp() internal {
        _requireNothingPending("5a pre");
        Snap memory b = _snap();
        vm.recordLogs();
        gate.settle();
        require(vm.getRecordedLogs().length == 0, "settle() with nothing pending must emit nothing");
        Snap memory a = _snap();
        for (uint256 id = 1; id <= 3; ++id) {
            require(
                a.gate[id] == b.gate[id] && a.supply[id] == b.supply[id] && a.holder[id] == b.holder[id]
                    && a.stranger[id] == b.stranger[id],
                "settle() with nothing pending must change nothing"
            );
        }
        _requireBalanced("5a");
        console.log("5a. settle() with nothing pending: no-op");
    }

    function _step5bDustRestartPreview() internal {
        _drain();
        // Dust below the sweep floor stays where it is.
        (, uint256 bufBefore,,) = v2.streams(address(m), address(usdc));
        uint256 availBefore = m.availablePotUSDC();
        uint256 dust = m.SWEEP_FLOOR_USDC() / 2;
        usdc.mint(donor, dust);
        vm.prank(donor);
        usdc.transfer(address(m), dust);
        m.sweepUnmetered();
        (, uint256 bufAfter,,) = v2.streams(address(m), address(usdc));
        require(bufAfter == bufBefore, "sub-floor dust must not be swept");
        require(m.availablePotUSDC() == availBefore + dust, "availablePotUSDC must reflect the unswept dust");
        require(m.potSteps() == 0, "dust never counts toward the metered pot");

        // A sub-minRestart deposit on a running stream credits the buffer, leaves rewardPerSecond alone.
        _donate(_stepUSDC());
        (, uint256 buf1, uint256 rate1,) = v2.streams(address(m), address(usdc));
        _donate(m.SWEEP_FLOOR_USDC() - 1);
        (, uint256 buf2, uint256 rate2,) = v2.streams(address(m), address(usdc));
        require(rate2 == rate1 && buf2 > buf1, "sub-minRestart collectNudge: buffer up, rate unchanged");

        // Preview == outcome after a direct transfer (the preview models the entry sweep).
        _fundSteps(2);
        uint256 direct = 3 * _stepUSDC(); // computed BEFORE the prank (a view call would consume it)
        usdc.mint(donor, direct);
        vm.prank(donor);
        usdc.transfer(address(m), direct);
        (uint256 pFree, uint256 pTotal,,,,,,) = m.previewBatchFor(stranger);
        require(pFree == 2, "a direct transfer must not change the previewed batch");
        uint256 got = _batch(stranger, pTotal);
        require(got == pFree, "preview == outcome after a direct transfer");
        console.log("5b. dust unswept, sub-minRestart keeps the rate, preview == outcome after a transfer");
    }

    function _step6Index5() internal {
        (, uint256 p5, uint256 g5, bool disabled5) = nft.configs(WBTC_INDEX);
        require(!disabled5 && g5 == 2, "index 5 must be enabled with growth 2 bp");
        usdc.mint(minter5, p5);
        uint256 accBefore = usdc.balanceOf(address(acc));
        uint256 nftBefore = IERC1155(address(nft)).balanceOf(minter5, WBTC_INDEX);
        vm.startPrank(minter5);
        usdc.approve(address(nft), p5);
        nft.mint(WBTC_INDEX, minter5);
        vm.stopPrank();
        require(usdc.balanceOf(minter5) == 0, "mint(5) must pull exactly the USDC price");
        require(usdc.balanceOf(address(acc)) == accBefore + p5, "the USDC must stay on the accumulator");
        require(IERC1155(address(nft)).balanceOf(minter5, WBTC_INDEX) == nftBefore + 1, "one index-5 NFT minted");
        console.log("6. mint(5) paid USDC at", p5, "and the USDC stayed on UsdcToWbtcAccumulator");
    }
}
