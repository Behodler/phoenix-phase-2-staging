// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "@forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {NFTBonfire} from "@yield-claim-nft/NFTBonfire.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {DefaultDispatchHook} from "@yield-claim-nft/hooks/DefaultDispatchHook.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {NFTStakerDepletionV2} from "nft-staking/NFTStakerDepletionV2.sol";
import {MockRewardToken} from "../src/mocks/MockRewardToken.sol";
import {MockUSDS} from "../src/mocks/MockUSDS.sol";
import {ViewRouter} from "../src/views/ViewRouter.sol";

/// @title  AcceptProtocolNftV2Local
/// @notice Story 154 (epic protocol-nft-v2). Anvil acceptance for DeployMocks Phase 11.23, run against the
///         human's running anvil after `npm run dev` (`npm run protocol-nft-v2:acceptance-local`).
///         SIMULATION ONLY - never pass --broadcast: forge forks the anvil state, so the chain is left exactly
///         as DeployMocks left it (stronger than an evm_snapshot / evm_revert pair: nothing is ever sent), and
///         `vm.warp` / `vm.prank` act on the fork only. The same contract also runs in-process, on a fresh
///         chain 31337 with no node, from `test/ProtocolNftV2LocalAcceptance.t.sol`.
///         Actors are throwaway keys derived below. The deployer (the anvil mock deployer, never the mainnet
///         OWNER) only hands its pre-disable V1 NFTs to the V1 actor. Nothing is minted, sent or credited to
///         the mainnet OWNER address. Asserts:
///           1. V1 mint (indices 1/2/3) reverts "dispatcher is disabled", also through the Eye batch minter's
///              old index (it now loops index 8);
///           2. V1: stake on its NFTStakerDepletionV2, claim after a day (> 0 phUSD), unstake; burn on Bonfire;
///           3. V2 mint (8/9/10, direct and via the repointed Eye/Scx/Flx batch minters) works and accrues NO mint
///              debt: phUSD supply and every V1 staker's phUSD balance unchanged, hook is DefaultDispatchHook,
///              half the price to the nudge stream and half retained for pooling;
///           4. a V2 id cannot be staked: every V1 staker's `stakedId` is its V1 index and a V2-only holder's
///              `stake` reverts; a V2 id burns on Bonfire;
///           5. Ratchet V2 (index 11, direct and via RatchetV2BatchNFTMinter): 100% of the price reaches the
///              stream / lockable minter and the Uniboost retains nothing. Story 157: once DeployMocks Phase 11.24
///              has swapped `RatchetTreasurySplit` in at index 11, the step instead asserts that pot + treasury
///              receive 100% of the price and that neither the splitter nor the retired Uniboost retains anything
///              (the exact 25/75 split is AcceptRatchetTreasurySplitLocal's job);
///           6. one NEW lock of ids [8, 9, 10, 11] x [1, 1, 1, 1] on StepLockGate: reserved 4, one id-8 burned at
///              once, ids 9/10/11 escrowed;
///           7. MintPageView (via ViewRouter, page keccak256("mint")) rows 8-11 at offsets 39/45/51/57 read the
///              live price, growth, NFT balance and index.
contract AcceptProtocolNftV2Local is Script {
    uint256 internal constant NUM = 3; // EYE / SCX / FLX
    uint256 internal constant RATCHET_V2_INDEX = 11;
    bytes32 internal constant DISABLED_REASON = keccak256("NFTMinterV2: dispatcher is disabled");

    NFTMinterV2 internal nft;
    NFTBonfire internal bonfire;
    StepLockGate internal gate;
    BatchNFTMinterNudgeDiscountLockable internal lockable;
    NudgeStreamerV2 internal streamer;
    MockRewardToken internal usdc;
    MockUSDS internal usds;
    IERC20 internal phUSD;
    ViewRouter internal viewRouter;
    Uniboost[NUM] internal v2;
    Uniboost internal ratchetV2;
    /// @dev Story 157: the RatchetTreasurySplit at index 11 after Phase 11.24 (address(0) on an older anvil).
    address internal ratchetSplit;
    NFTStakerDepletionV2[NUM] internal stakers;
    BatchNFTMinter[NUM] internal batchMinters;
    BatchNFTMinter internal ratchetV2Batch;
    address internal deployer;

    address internal v1Actor = vm.addr(uint256(keccak256("story-154 protocol-nft-v2 V1 actor")));
    address internal minter = vm.addr(uint256(keccak256("story-154 protocol-nft-v2 minter")));
    address internal locker = vm.addr(uint256(keccak256("story-154 protocol-nft-v2 locker")));
    address internal drainer = vm.addr(uint256(keccak256("story-154 protocol-nft-v2 drainer")));
    /// @dev The mainnet owner Ledger: asserted untouched (it must hold nothing on this chain).
    address internal constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;

    function run() external {
        require(block.chainid == 31337, "AcceptProtocolNftV2Local: local only");
        _load();
        uint256 ownerUsdc = usdc.balanceOf(OWNER);
        uint256 ownerPhUSD = phUSD.balanceOf(OWNER);

        _step1V1MintRefused();
        _step2V1StakeClaimBurn();
        _step3V2MintNoDebt();
        _step4V2NotStakeableButBurnable();
        _step5RatchetV2AllToStream();
        _step6LockV2AndRatchetV2();
        _step7MintPageRows();

        require(usdc.balanceOf(OWNER) == ownerUsdc && phUSD.balanceOf(OWNER) == ownerPhUSD, "OWNER was credited");
        for (uint256 id = 1; id <= RATCHET_V2_INDEX; ++id) {
            require(nft.balanceOf(OWNER, id) == 0, "OWNER holds a protocol NFT");
        }
        console.log("\nPROTOCOL NFT V2 ACCEPTANCE: ALL CHECKS PASSED (simulation; chain untouched)");
    }

    // ------------------------------------------------------------------ setup

    function _load() internal {
        string memory json = vm.readFile("server/deployments/progress.31337.json");
        nft = NFTMinterV2(_addr(json, "NFTMinterV2"));
        bonfire = NFTBonfire(_addr(json, "NFTBonfire"));
        gate = StepLockGate(_addr(json, "StepLockGate"));
        lockable = BatchNFTMinterNudgeDiscountLockable(_addr(json, "NudgeDiscountLockableBatchMinter"));
        streamer = NudgeStreamerV2(_addr(json, "NudgeStreamerV2"));
        usdc = MockRewardToken(_addr(json, "MockUSDC"));
        usds = MockUSDS(_addr(json, "MockUSDS"));
        phUSD = IERC20(_addr(json, "MockPhUSD"));
        viewRouter = ViewRouter(_addr(json, "ViewRouter"));
        v2[0] = Uniboost(_addr(json, "UniboostEYEV2"));
        v2[1] = Uniboost(_addr(json, "UniboostSCXV2"));
        v2[2] = Uniboost(_addr(json, "UniboostFLXV2"));
        ratchetV2 = Uniboost(_addr(json, "UniboostRatchetV2"));
        stakers[0] = NFTStakerDepletionV2(_addr(json, "UniboostStakerEYE"));
        stakers[1] = NFTStakerDepletionV2(_addr(json, "UniboostStakerSCX"));
        stakers[2] = NFTStakerDepletionV2(_addr(json, "UniboostStakerFLX"));
        batchMinters[0] = BatchNFTMinter(_addr(json, "EyeBatchNFTMinter"));
        batchMinters[1] = BatchNFTMinter(_addr(json, "ScxBatchNFTMinter"));
        batchMinters[2] = BatchNFTMinter(_addr(json, "FlxBatchNFTMinter"));
        ratchetV2Batch = BatchNFTMinter(_addr(json, "RatchetV2BatchNFTMinter"));
        deployer = nft.owner();
        require(deployer != OWNER, "deployer must not be the mainnet OWNER");
        for (uint256 i; i < NUM; ++i) {
            (address d,,,) = nft.configs(8 + i);
            require(d == address(v2[i]), "index 8/9/10 is not its V2 Uniboost - Phase 11.23 did not run");
        }
        if (vm.keyExistsJson(json, ".contracts.RatchetTreasurySplit.address")) {
            ratchetSplit = _addr(json, "RatchetTreasurySplit");
        }
        (address d11,,,) = nft.configs(RATCHET_V2_INDEX);
        if (d11 != address(ratchetV2)) {
            require(
                ratchetSplit != address(0) && d11 == ratchetSplit,
                "index 11 is neither Ratchet V2 nor the RatchetTreasurySplit - Phase 11.23/11.24 did not run"
            );
        } else {
            ratchetSplit = address(0); // Phase 11.24 not run on this chain: index 11 is still the stock Ratchet V2
        }
        console.log("NFTMinterV2:", address(nft));
        console.log("StepLockGate:", address(gate));
    }

    function _addr(string memory json, string memory key) internal pure returns (address) {
        return vm.parseJsonAddress(json, string.concat(".contracts.", key, ".address"));
    }

    function _price(uint256 index) internal view returns (uint256 p) {
        (, p,,) = nft.configs(index);
    }

    function _mint(address who, uint256 index) internal {
        uint256 p = _price(index);
        usdc.mint(who, p);
        vm.startPrank(who);
        usdc.approve(address(nft), p);
        nft.mint(index, who);
        vm.stopPrank();
    }

    function _requireDisabledRevert(bool ok, bytes memory ret, string memory what) internal pure {
        require(!ok, string.concat(what, " succeeded with V1 minting disabled"));
        require(ret.length >= 68, string.concat(what, " reverted without a reason string"));
        bytes memory body = new bytes(ret.length - 4);
        for (uint256 i = 0; i < body.length; i++) {
            body[i] = ret[i + 4];
        }
        require(keccak256(bytes(abi.decode(body, (string)))) == DISABLED_REASON, string.concat(what, " wrong reason"));
    }

    /// @dev USDC that left a dispatch for the nudge pot: whatever the streamer and the lockable minter gained.
    function _potUsdc() internal view returns (uint256) {
        return usdc.balanceOf(address(streamer)) + usdc.balanceOf(address(lockable));
    }

    // ------------------------------------------------------------------ scenario

    function _step1V1MintRefused() internal {
        for (uint256 index = 1; index <= NUM; ++index) {
            uint256 p = _price(index);
            usdc.mint(minter, p);
            vm.startPrank(minter);
            usdc.approve(address(nft), p);
            (bool ok, bytes memory ret) =
                address(nft).call(abi.encodeWithSignature("mint(uint256,address)", index, minter));
            usdc.approve(address(nft), 0);
            vm.stopPrank();
            _requireDisabledRevert(ok, ret, "NFTMinterV2.mint(V1)");
            require(nft.balanceOf(minter, index) == 0, "V1 NFT minted while disabled");
        }
        console.log("1. mint(1/2/3) reverted: NFTMinterV2: dispatcher is disabled");
    }

    function _step2V1StakeClaimBurn() internal {
        // The deployer's pre-disable V1 NFTs (Phase 11.23) go to the throwaway V1 actor.
        for (uint256 i; i < NUM; ++i) {
            uint256 id = 1 + i;
            require(nft.balanceOf(deployer, id) >= 2, "deployer lacks pre-disable V1 NFTs");
            vm.prank(deployer);
            nft.safeTransferFrom(deployer, v1Actor, id, 2, "");
            NFTStakerDepletionV2 s = stakers[i];
            require(s.stakedId() == id, "V1 staker is not on its V1 id");
            vm.startPrank(v1Actor);
            nft.setApprovalForAll(address(s), true);
            s.stake(1);
            vm.stopPrank();
            require(nft.balanceOf(v1Actor, id) == 1, "V1 stake did not take the NFT");
        }
        vm.warp(block.timestamp + 1 days);
        for (uint256 i; i < NUM; ++i) {
            uint256 ph0 = phUSD.balanceOf(v1Actor);
            vm.prank(v1Actor);
            stakers[i].claim();
            require(phUSD.balanceOf(v1Actor) > ph0, "V1 claim paid no phUSD after a day staked");
            vm.prank(v1Actor);
            stakers[i].unstake(1);
            require(nft.balanceOf(v1Actor, 1 + i) == 2, "V1 unstake did not return the NFT");
            vm.prank(v1Actor);
            bonfire.burn(1 + i, 0);
            require(nft.balanceOf(v1Actor, 1 + i) == 1, "V1 Bonfire burn did not take the NFT");
        }
        console.log("2. V1 1/2/3: stake -> claim (> 0 phUSD) -> unstake, and Bonfire burn, all work");
    }

    function _step3V2MintNoDebt() internal {
        bytes32 noOp = keccak256(type(DefaultDispatchHook).runtimeCode);
        uint256 supply0 = phUSD.totalSupply();
        uint256[NUM] memory stakerPh;
        for (uint256 i; i < NUM; ++i) {
            stakerPh[i] = phUSD.balanceOf(address(stakers[i]));
        }
        for (uint256 i; i < NUM; ++i) {
            uint256 index = 8 + i;
            Uniboost u = v2[i];
            require(address(u.hook()).codehash == noOp, "V2 hook is not DefaultDispatchHook");
            uint256 p = _price(index);
            uint256 pot0 = _potUsdc();
            uint256 kept0 = usdc.balanceOf(address(u));
            _mint(minter, index);
            require(nft.balanceOf(minter, index) == 1, "V2 mint did not deliver the NFT");
            uint256 toPot = _potUsdc() - pot0;
            require(toPot == p * 50 / 100, "V2 mint did not send half the price to the nudge stream");
            require(usdc.balanceOf(address(u)) - kept0 == p - toPot, "V2 mint did not retain the rest for pooling");

            // The UI's batch path: the repointed batch minter now loops the V2 index.
            BatchNFTMinter bm = batchMinters[i];
            require(bm.dispatcherIndex() == index, "batch minter does not loop the V2 index");
            uint256 bp = _price(index);
            usdc.mint(minter, bp);
            vm.startPrank(minter);
            usdc.approve(address(bm), bp);
            bm.batchMint(1, minter, bp, 0);
            vm.stopPrank();
            require(nft.balanceOf(minter, index) == 2, "V2 batch mint did not deliver the NFT");
        }
        require(phUSD.totalSupply() == supply0, "a V2 mint created phUSD (mint debt)");
        for (uint256 i; i < NUM; ++i) {
            require(phUSD.balanceOf(address(stakers[i])) == stakerPh[i], "a V2 mint funded a V1 staker");
        }
        console.log("3. V2 8/9/10 mint (direct + batch): 50% to the stream, 50% retained, no phUSD minted");
    }

    function _step4V2NotStakeableButBurnable() internal {
        for (uint256 i; i < NUM; ++i) {
            NFTStakerDepletionV2 s = stakers[i];
            require(s.stakedId() == 1 + i, "a V1 staker accepts a non-V1 id");
            require(nft.balanceOf(minter, 1 + i) == 0 && nft.balanceOf(minter, 8 + i) > 0, "minter must hold V2 only");
            vm.startPrank(minter);
            nft.setApprovalForAll(address(s), true);
            (bool ok,) = address(s).call(abi.encodeCall(NFTStakerDepletionV2.stake, (1)));
            vm.stopPrank();
            require(!ok, "a V2-only holder staked");
            require(nft.balanceOf(minter, 8 + i) == 2, "the V2 NFT left the holder");
        }
        uint256 before = nft.balanceOf(minter, 8);
        vm.prank(minter);
        bonfire.burn(8, 0);
        require(nft.balanceOf(minter, 8) == before - 1, "V2 Bonfire burn did not take the NFT");
        console.log("4. V2 ids cannot be staked (stakedId is V1; V2-only stake reverts); V2 Bonfire burn works");
    }

    function _step5RatchetV2AllToStream() internal {
        if (ratchetSplit != address(0)) {
            _step5RatchetSplitAllAccountedFor();
            return;
        }
        require(ratchetV2.donationSplit() == 100, "Ratchet V2 split is not 100");
        require(usdc.balanceOf(address(ratchetV2)) == 0, "Ratchet V2 starts holding USDC");
        uint256 p = _price(RATCHET_V2_INDEX);
        uint256 pot0 = _potUsdc();
        _mint(minter, RATCHET_V2_INDEX);
        require(_potUsdc() - pot0 == p, "Ratchet V2 mint did not send 100% to the stream");
        require(usdc.balanceOf(address(ratchetV2)) == 0, "Ratchet V2 retained USDC");

        require(ratchetV2Batch.dispatcherIndex() == RATCHET_V2_INDEX, "RatchetV2BatchNFTMinter index");
        uint256 budget = _price(RATCHET_V2_INDEX) * 3;
        usdc.mint(locker, budget);
        pot0 = _potUsdc();
        vm.startPrank(locker);
        usdc.approve(address(ratchetV2Batch), budget);
        uint256 paid = ratchetV2Batch.batchMint(2, locker, budget, 0);
        usdc.approve(address(ratchetV2Batch), 0);
        vm.stopPrank();
        require(nft.balanceOf(locker, RATCHET_V2_INDEX) == 2, "Ratchet V2 batch mint did not deliver 2");
        require(_potUsdc() - pot0 == paid, "Ratchet V2 batch did not send 100% to the stream");
        require(usdc.balanceOf(address(ratchetV2)) == 0, "Ratchet V2 retained USDC after a batch");
        console.log("5. Ratchet V2 mint (direct + batch): 100% to the stream, Uniboost retains 0");
    }

    /// @dev Story 157: index 11 is the RatchetTreasurySplit. Every USDC of the price reaches the pot or the treasury.
    function _step5RatchetSplitAllAccountedFor() internal {
        (bool ok, bytes memory ret) = ratchetSplit.staticcall(abi.encodeWithSignature("treasury()"));
        require(ok, "RatchetTreasurySplit.treasury() failed");
        address treasury = abi.decode(ret, (address));
        require(treasury != OWNER, "treasury is the mainnet OWNER");
        uint256 p = _price(RATCHET_V2_INDEX);
        uint256 pot0 = _potUsdc();
        uint256 t0 = treasury == address(0) ? 0 : usdc.balanceOf(treasury);
        _mint(minter, RATCHET_V2_INDEX);
        uint256 t1 = treasury == address(0) ? 0 : usdc.balanceOf(treasury);
        require((_potUsdc() - pot0) + (t1 - t0) == p, "Ratchet V2 (split) mint: pot + treasury != price");
        require(usdc.balanceOf(ratchetSplit) == 0, "RatchetTreasurySplit retained USDC");
        require(usdc.balanceOf(address(ratchetV2)) == 0, "retired Ratchet V2 Uniboost holds USDC");

        require(ratchetV2Batch.dispatcherIndex() == RATCHET_V2_INDEX, "RatchetV2BatchNFTMinter index");
        uint256 budget = _price(RATCHET_V2_INDEX) * 3;
        usdc.mint(locker, budget);
        pot0 = _potUsdc();
        t0 = treasury == address(0) ? 0 : usdc.balanceOf(treasury);
        vm.startPrank(locker);
        usdc.approve(address(ratchetV2Batch), budget);
        uint256 paid = ratchetV2Batch.batchMint(2, locker, budget, 0);
        usdc.approve(address(ratchetV2Batch), 0);
        vm.stopPrank();
        t1 = treasury == address(0) ? 0 : usdc.balanceOf(treasury);
        require(nft.balanceOf(locker, RATCHET_V2_INDEX) == 2, "Ratchet V2 batch mint did not deliver 2");
        require((_potUsdc() - pot0) + (t1 - t0) == paid, "Ratchet V2 (split) batch: pot + treasury != paid");
        require(usdc.balanceOf(ratchetSplit) == 0, "RatchetTreasurySplit retained USDC after a batch");
        console.log("5. Ratchet V2 (RatchetTreasurySplit, story 157) mint direct + batch: pot + treasury = 100%");
    }

    function _step6LockV2AndRatchetV2() internal {
        for (uint256 i; i < NUM; ++i) {
            _mint(locker, 8 + i);
        }
        _drain();
        uint256[] memory ids = new uint256[](4);
        uint256[] memory amounts = new uint256[](4);
        for (uint256 i; i < 4; ++i) {
            ids[i] = 8 + i;
            amounts[i] = 1;
        }
        uint256 supply8 = nft.totalSupply(8);
        vm.prank(locker);
        nft.safeBatchTransferFrom(locker, address(gate), ids, amounts, "");
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == locker && reserved == 4 && live, "V2 + Ratchet V2 lock not recorded (reserved 4)");
        require(nft.totalSupply(8) == supply8 - 1, "a new lock burns one NFT of ids[0] (id 8)");
        require(nft.balanceOf(address(gate), 8) == 0, "id 8 must not stay escrowed");
        for (uint256 id = 9; id <= RATCHET_V2_INDEX; ++id) {
            require(nft.balanceOf(address(gate), id) == 1 && gate.escrowOf(id) == 1, "V2 / Ratchet V2 id not escrowed");
            (uint256 bal, uint256 acct) = gate.accounting(id);
            require(bal == acct, "gate accounting unbalanced for a new id");
        }
        console.log("6. lock [8,9,10,11] x [1,1,1,1]: reserved 4, id 8 burned, 9/10/11 escrowed");
    }

    /// @dev Drain the pot below one step with throwaway public batches (AcceptStepLockLocal's `_drain`).
    function _drain() internal {
        (address lockHolder,,) = gate.lockInfo();
        require(lockHolder == address(0), "a lock is already recorded");
        _warpPastWindow();
        for (uint256 guard; guard < 12; ++guard) {
            (uint256 free, uint256 total,,,,,,) = lockable.previewBatchFor(drainer);
            if (free == 0) break;
            _batch(drainer, total);
            _warpPastWindow();
        }
        require(lockable.potSteps() == 0 && lockable.batchPotSteps() == 0, "pot did not drain below one step");
    }

    function _warpPastWindow() internal {
        (uint256 duration,,,) = streamer.streams(address(lockable), address(usdc));
        require(duration > 0 && duration <= 30 days, "V2 USDC stream duration out of range");
        vm.warp(block.timestamp + 2 * duration + 1);
    }

    function _batch(address who, uint256 total) internal {
        (,,, uint256 paidCost,,,,) = lockable.previewBatchFor(who);
        uint256 budget = paidCost + paidCost / 100 + 1;
        usds.mint(who, budget);
        address[] memory tokens = lockable.getBonusTokens();
        uint256[] memory mins = new uint256[](tokens.length);
        (, uint8 boost,,) = lockable.previewBoost();
        vm.startPrank(who);
        usds.approve(address(lockable), budget);
        lockable.batchMint(total, boost, who, budget, tokens, mins);
        usds.approve(address(lockable), 0);
        vm.stopPrank();
    }

    function _step7MintPageRows() internal view {
        uint256[] memory data = viewRouter.getData(keccak256("mint"), locker);
        require(data.length == 63, "mint page is not the 63-field view");
        uint256[4] memory offsets = [uint256(39), 45, 51, 57];
        for (uint256 i; i < 4; ++i) {
            uint256 index = 8 + i;
            (, uint256 p, uint256 g,) = nft.configs(index);
            uint256 o = offsets[i];
            require(data[o + 1] == p, "row price");
            require(data[o + 2] == g, "row growth");
            require(data[o + 3] == usdc.balanceOf(locker), "row balance (USDC prime)");
            require(data[o + 4] == nft.balanceOf(locker, index), "row nftBalance");
            require(data[o + 5] == index, "row dispatcherIndex");
        }
        require(data[39 + 2] == 2 && data[57 + 2] == 1, "growth 2 bp (V2) / 1 bp (Ratchet V2)");
        console.log("7. MintPageView rows 8-11 (offsets 39/45/51/57) read price/growth/balances/index");
    }
}
