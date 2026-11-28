// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "@forge-std/Script.sol";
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
/// @notice Story 141. Anvil acceptance for DeployMocks Phase 11.21 (step lock), run against a live anvil
///         after `npm run dev` (`npm run step-lock:acceptance-local`). SIMULATION ONLY - never pass
///         --broadcast: forge forks the anvil state, so the chain is left exactly as DeployMocks left it,
///         and `vm.warp` / `vm.prank` act on the fork only. Nothing is sent to any owner EOA: the actors
///         are throwaway keys derived below; the deployer is only pranked as the NFT minter's owner.
///
///         The pot is filled ONLY through `NudgeStreamerV2.collectNudge` plus a warp past the stream
///         window, because with a streamer set the lockable minter sizes batches from the METERED pot
///         (nft-staking:042). Scenario (numbered as in the story):
///           1. the holder mints two index-1 NFTs and `lock(1, 2)`: both burned from msg.sender, lock live;
///           2. pot at 2 whole steps (`< reserved + 1`): a non-holder `batchMint` reverts
///              `StepLock__Locked(holder, 2)`; so does a same-transaction direct USDC transfer + batchMint
///              (the transfer never adds to the metered pot);
///           3. the holder's batch is capped at `reserved`, the leftover pot is NOT boost overflow, the lock
///              ends and `publicBatchRequired` is set;
///           4. a new `lock` reverts `StepLock__PublicBatchRequired` until a public batch runs; then it succeeds;
///           5. lapse: a separate-transaction direct transfer (>= 1 USDC) is swept into V2 (buffer grows,
///              raw pot == metered), and the 1-step lock lapses on schedule once the swept USDC meters in;
///              a public batch then mints the whole pot (`reserved + 1` free);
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
        _step3HolderCappedBatch();
        _step4GapRule();
        _step5SweepAndLapse();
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
    function _mintProtocolNFTs(address who, uint256 index, uint256 count) internal {
        for (uint256 i; i < count; ++i) {
            (, uint256 price,,) = nft.configs(index);
            usdc.mint(who, price);
            vm.startPrank(who);
            usdc.approve(address(nft), price);
            nft.mint(index, who);
            vm.stopPrank();
        }
    }

    // ------------------------------------------------------------------ scenario

    function _step1Lock() internal {
        _mintProtocolNFTs(holder, 1, 2);
        _drain(); // the mints' Uniboost donations stream into the pot; clear it before locking
        uint256 balBefore = IERC1155(address(nft)).balanceOf(holder, 1);
        require(balBefore >= 2, "holder lacks index-1 NFTs");
        vm.prank(holder);
        gate.lock(1, 2);
        require(IERC1155(address(nft)).balanceOf(holder, 1) == balBefore - 2, "lock must burn 2 NFTs from msg.sender");
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == holder && reserved == 2 && live, "lock not recorded live for the holder");
        console.log("1. lock(1, 2): 2 index-1 NFTs burned from msg.sender, lock live");
    }

    function _step2NonHolderLocked() internal {
        _fundSteps(2); // potSteps == reserved: still live (lapse needs reserved + 1)
        (,, bool live) = gate.lockInfo();
        require(live, "lock must stay live at potSteps == reserved");

        (uint256 freeS,,,,,,, bool lockedOut) = m.previewBatchFor(stranger);
        require(lockedOut && freeS == 0, "previewBatchFor(stranger) must report lockedOut");
        (, uint256 totalH,,,,,,) = m.previewBatchFor(holder);
        (address[] memory tokens, uint256[] memory mins) = _zeroMins();
        bytes memory want = abi.encodeWithSelector(StepLockGate.StepLock__Locked.selector, holder, uint256(2));

        usds.mint(stranger, 1_000e18);
        vm.startPrank(stranger);
        usds.approve(address(m), 1_000e18);
        (bool ok, bytes memory ret) =
            address(m).call(abi.encodeCall(m.batchMint, (totalH, uint8(0), stranger, uint256(1_000e18), tokens, mins)));
        vm.stopPrank();
        require(
            !ok && keccak256(ret) == keccak256(want), "non-holder batchMint must revert StepLock__Locked(holder, 2)"
        );

        // Same transaction: a direct USDC transfer of 3 whole steps, then batchMint. The transfer is
        // swept into the stream at entry and never counts toward the metered pot, so the lock holds.
        StepLockDirectTransferBatcher b = new StepLockDirectTransferBatcher();
        uint256 amount = 3 * _stepUSDC();
        usdc.mint(address(b), amount);
        (ok, ret) = address(b)
            .call(abi.encodeCall(b.transferAndBatch, (m, IERC20(address(usdc)), amount, totalH, tokens, mins)));
        require(!ok && keccak256(ret) == keccak256(want), "same-tx transfer + batchMint must revert StepLock__Locked");
        console.log(
            "2. non-holder batchMint reverts StepLock__Locked(holder, 2); same-tx transfer case: StepLock__Locked"
        );
    }

    function _step3HolderCappedBatch() internal {
        (uint256 free, uint256 total,,,,,, bool lockedOut) = m.previewBatchFor(holder);
        require(!lockedOut && free == 2, "holder preview must be capped at reserved (2)");
        (uint256 overflowFree,,,) = m.previewBoost();
        require(overflowFree == 0, "the lock cap must never feed overflow");
        uint256 potBefore = _rawPotUSDC();
        uint256 reserveBefore = m.pendingBuyUSDC();

        uint256 got = _batch(holder, total);
        require(got == 2, "holder batch must mint exactly reserved free NFTs");
        uint256 reservedUSDC = m.pendingBuyUSDC() - reserveBefore;
        require(reservedUSDC < potBefore, "a capped batch must not reserve the whole pot");
        require(m.availablePotUSDC() > 0, "leftover pot must stay for the next batch");
        (address h,,) = gate.lockInfo();
        require(h == address(0) && gate.publicBatchRequired(), "claim must end the lock and set publicBatchRequired");
        console.log("3. holder batch capped at 2, leftover pot kept (no overflow), lock ended, gap rule armed");
    }

    function _step4GapRule() internal {
        _mintProtocolNFTs(holder, 2, 1);
        _mintProtocolNFTs(stranger, 3, 1);
        vm.prank(holder);
        (bool ok, bytes memory ret) = address(gate).call(abi.encodeCall(gate.lock, (2, 1)));
        require(
            !ok
                && keccak256(ret)
                    == keccak256(abi.encodeWithSelector(StepLockGate.StepLock__PublicBatchRequired.selector)),
            "a new lock must revert StepLock__PublicBatchRequired before a public batch"
        );
        // The leftover pot plus the mints' Uniboost donations usually already hold >= 1 step; top up only if not.
        _warpPastWindow();
        if (m.potSteps() == 0) _fundSteps(1);
        (, uint256 total,,,,,,) = m.previewBatchFor(stranger);
        require(_batch(stranger, total) >= 1, "public batch must mint");
        require(!gate.publicBatchRequired(), "the public batch must clear publicBatchRequired");
        _drain();
        vm.prank(stranger);
        gate.lock(3, 1);
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == stranger && reserved == 1 && live, "new lock after the public batch");
        console.log("4. gap rule: lock reverts StepLock__PublicBatchRequired, public batch, new lock(3, 1) ok");
    }

    function _step5SweepAndLapse() internal {
        // A separate-transaction direct transfer of 2 whole steps (>= SWEEP_FLOOR_USDC) is swept into V2
        // by the next sweep (batchMint / lock / the permissionless sweepUnmetered), not left in the pot.
        uint256 amount = 2 * _stepUSDC();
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
        require(m.potSteps() >= 2, "swept USDC did not meter back in");
        (,, live) = gate.lockInfo();
        require(!live, "the 1-step lock must lapse at reserved + 1 metered steps");

        uint256 potSteps = m.potSteps();
        (, uint256 total,,,,,,) = m.previewBatchFor(holder);
        uint256 got = _batch(holder, total); // the former holder may mint too; the public mints the whole pot
        require(got == Math.min(potSteps, m.maxFreePerBatch()), "a lapsed lock: public batch mints the whole pot");
        (address h,,) = gate.lockInfo();
        require(h == address(0) && !gate.publicBatchRequired(), "the public batch ends the lapsed lock");
        console.log("5. swept transfer meters in, 1-step lock lapses on schedule; public batch free:", got);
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
