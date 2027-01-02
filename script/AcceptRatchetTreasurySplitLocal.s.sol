// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "@forge-std/Script.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {MockRewardToken} from "../src/mocks/MockRewardToken.sol";
import {MockTreasurySafe} from "../src/mocks/MockTreasurySafe.sol";
import {ViewRouter} from "../src/views/ViewRouter.sol";
import {RatchetTreasurySplitWiring} from "./helpers/RatchetTreasurySplitWiring.sol";

/// @title  AcceptRatchetTreasurySplitLocal
/// @notice Story 157 (epic ratchet-treasury-split). Anvil acceptance for DeployMocks Phase 11.24, run against the
///         human's running anvil after `npm run dev` (`npm run ratchet-treasury-split:acceptance-local`).
///         SIMULATION ONLY - never pass --broadcast: forge forks the anvil state, so the chain is left exactly as it
///         was (stronger than an evm_snapshot / evm_revert pair: nothing is ever sent). The same contract also runs
///         in-process, on a fresh chain 31337 with no node, from `test/RatchetTreasurySplitLocalAcceptance.t.sol`.
///         If the anvil was deployed before Phase 11.24 existed (index 11 is still the stock Ratchet V2 Uniboost),
///         the script first SIMULATES Phase 11.24 through `RatchetTreasurySplitWiring`, as the anvil deployer, so the
///         split can be checked on any anvil that has the protocol-nft-v2 layout. Asserts:
///           1. index 11 is a RatchetTreasurySplit at nudgeSplit 60 with a contract treasury (never OWNER);
///           2. a direct mint at index 11 sends 40% (floored) to the treasury and the rest (60% + dust) to the nudge
///              stream; the splitter retains nothing;
///           3. the same through RatchetV2BatchNFTMinter (index-based, carried over by `replaceDispatcher`);
///           4. StepLockGate still accepts 11; MintPageView row 11 reads the price and the user's USDC (the
///              splitter's primeToken());
///           5. the mainnet OWNER address is never credited.
contract AcceptRatchetTreasurySplitLocal is Script {
    uint256 internal constant RATCHET_V2_INDEX = 11;
    uint256 internal constant EXPECTED_SPLIT = 60;
    /// @dev The mainnet owner Ledger: asserted untouched (it must hold nothing on this chain).
    address internal constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;

    NFTMinterV2 internal nft;
    StepLockGate internal gate;
    address internal lockable;
    NudgeStreamerV2 internal streamer;
    MockRewardToken internal usdc;
    ViewRouter internal viewRouter;
    BatchNFTMinter internal ratchetV2Batch;
    RatchetTreasurySplit internal splitter;
    address internal treasury;
    address internal deployer;

    address internal buyer = vm.addr(uint256(keccak256("story-157 ratchet-treasury-split buyer")));

    function run() external {
        require(block.chainid == 31337, "AcceptRatchetTreasurySplitLocal: local only");
        _load();
        uint256 ownerUsdc = usdc.balanceOf(OWNER);

        _step1Layout();
        _step2DirectMintSplits();
        _step3BatchMintSplits();
        _step4GateAndMintPage();

        require(usdc.balanceOf(OWNER) == ownerUsdc, "OWNER was credited");
        require(nft.balanceOf(OWNER, RATCHET_V2_INDEX) == 0, "OWNER holds a Ratchet V2 NFT");
        console.log("\nRATCHET TREASURY SPLIT ACCEPTANCE: ALL CHECKS PASSED (simulation; chain untouched)");
    }

    // ------------------------------------------------------------------ setup

    function _load() internal {
        string memory json = vm.readFile("server/deployments/progress.31337.json");
        nft = NFTMinterV2(_addr(json, "NFTMinterV2"));
        gate = StepLockGate(_addr(json, "StepLockGate"));
        lockable = _addr(json, "NudgeDiscountLockableBatchMinter");
        streamer = NudgeStreamerV2(_addr(json, "NudgeStreamerV2"));
        usdc = MockRewardToken(_addr(json, "MockUSDC"));
        viewRouter = ViewRouter(_addr(json, "ViewRouter"));
        ratchetV2Batch = BatchNFTMinter(_addr(json, "RatchetV2BatchNFTMinter"));
        address stock = _addr(json, "UniboostRatchetV2");
        deployer = nft.owner();
        require(deployer != OWNER, "deployer must not be the mainnet OWNER");
        require(nft.nextIndex() > RATCHET_V2_INDEX, "index 11 not registered - Phase 11.23 did not run");

        (address d11,,,) = nft.configs(RATCHET_V2_INDEX);
        if (d11 == stock) {
            console.log("index 11 is still the stock Ratchet V2: simulating Phase 11.24 as the deployer (fork only)");
            _simulatePhase1124();
        } else {
            require(
                vm.keyExistsJson(json, ".contracts.RatchetTreasurySplit.address")
                    && d11 == _addr(json, "RatchetTreasurySplit"),
                "index 11 is neither the stock Ratchet V2 nor the booked RatchetTreasurySplit"
            );
            splitter = RatchetTreasurySplit(d11);
        }
        treasury = splitter.treasury();
        console.log("RatchetTreasurySplit:", address(splitter));
        console.log("treasury:", treasury);
    }

    /// @dev DeployMocks `_deployRatchetTreasurySplit`, the same library calls, on the fork only.
    function _simulatePhase1124() internal {
        vm.startPrank(deployer);
        MockTreasurySafe t = new MockTreasurySafe(deployer);
        RatchetTreasurySplitWiring.Inputs memory i = RatchetTreasurySplitWiring.Inputs({
            owner: deployer,
            nftMinter: nft,
            gate: gate,
            lockableMinter: lockable,
            streamer: streamer,
            usdc: address(usdc),
            treasury: address(t),
            nudgeSplit: RatchetTreasurySplitWiring.LOCAL_NUDGE_SPLIT
        });
        RatchetTreasurySplitWiring.Snapshot memory snap = RatchetTreasurySplitWiring.snapshot(i);
        RatchetTreasurySplitWiring.requireStreamReady(i);
        splitter = RatchetTreasurySplitWiring.deployAndWire(i, snap);
        RatchetTreasurySplitWiring.swap(i, splitter);
        RatchetTreasurySplitWiring.requireEndState(i, snap, splitter);
        vm.stopPrank();
    }

    function _addr(string memory json, string memory key) internal pure returns (address) {
        return vm.parseJsonAddress(json, string.concat(".contracts.", key, ".address"));
    }

    function _price() internal view returns (uint256 p) {
        (, p,,) = nft.configs(RATCHET_V2_INDEX);
    }

    function _pot() internal view returns (uint256) {
        return usdc.balanceOf(address(streamer)) + usdc.balanceOf(lockable);
    }

    // ------------------------------------------------------------------ scenario

    function _step1Layout() internal view {
        (address d11,,, bool dis) = nft.configs(RATCHET_V2_INDEX);
        require(d11 == address(splitter) && !dis, "index 11 is not the enabled splitter");
        require(
            splitter.nudgeSplit() == EXPECTED_SPLIT,
            "nudgeSplit is not 60 (an anvil deployed before story 161 has 25: restart npm run dev)"
        );
        require(treasury != address(0) && treasury.code.length > 0, "treasury is not a contract");
        require(treasury != OWNER && treasury != splitter.owner(), "treasury is an owner");
        require(splitter.recipient() == lockable, "splitter recipient is not the lockable minter");
        require(splitter.nudgeStreamer() == address(streamer), "splitter streamer is not NudgeStreamerV2");
        console.log("1. index 11 = RatchetTreasurySplit, nudgeSplit 60, contract treasury");
    }

    function _step2DirectMintSplits() internal {
        uint256 p = _price();
        uint256 pot0 = _pot();
        uint256 t0 = usdc.balanceOf(treasury);
        usdc.mint(buyer, p);
        vm.startPrank(buyer);
        usdc.approve(address(nft), p);
        nft.mint(RATCHET_V2_INDEX, buyer);
        vm.stopPrank();
        uint256 toTreasury = (p * (100 - EXPECTED_SPLIT)) / 100;
        require(usdc.balanceOf(treasury) - t0 == toTreasury, "direct mint: treasury did not get 40%");
        require(_pot() - pot0 == p - toTreasury, "direct mint: pot did not get 60% (+dust)");
        require(usdc.balanceOf(address(splitter)) == 0, "direct mint: splitter retained USDC");
        require(nft.balanceOf(buyer, RATCHET_V2_INDEX) == 1, "direct mint: no NFT");
        console.log("2. direct mint at 11: price / treasury / pot (6dp):", p, toTreasury, p - toTreasury);
    }

    function _step3BatchMintSplits() internal {
        require(ratchetV2Batch.dispatcherIndex() == RATCHET_V2_INDEX, "RatchetV2BatchNFTMinter index");
        uint256 budget = _price() * 3;
        usdc.mint(buyer, budget);
        uint256 pot0 = _pot();
        uint256 t0 = usdc.balanceOf(treasury);
        vm.startPrank(buyer);
        usdc.approve(address(ratchetV2Batch), budget);
        uint256 paid = ratchetV2Batch.batchMint(2, buyer, budget, 0);
        usdc.approve(address(ratchetV2Batch), 0);
        vm.stopPrank();
        uint256 tGot = usdc.balanceOf(treasury) - t0;
        uint256 pGot = _pot() - pot0;
        require(nft.balanceOf(buyer, RATCHET_V2_INDEX) == 3, "batch: did not deliver 2");
        require(tGot + pGot == paid, "batch: pot + treasury != paid");
        // Each mint floors the treasury share separately, so allow one unit of dust per mint.
        uint256 want = (paid * (100 - EXPECTED_SPLIT)) / 100;
        require(tGot <= want && want - tGot <= 2, "batch: treasury did not get ~40%");
        require(usdc.balanceOf(address(splitter)) == 0, "batch: splitter retained USDC");
        console.log("3. batch mint x2 at 11: paid / treasury / pot (6dp):", paid, tGot, pGot);
    }

    function _step4GateAndMintPage() internal view {
        require(gate.acceptedIndex(RATCHET_V2_INDEX), "StepLockGate no longer accepts 11");
        uint256[] memory data = viewRouter.getData(keccak256("mint"), buyer);
        require(data.length == 73, "mint page is not the 73-field view");
        require(data[57 + 1] == _price(), "row 11 price");
        require(data[57 + 3] == usdc.balanceOf(buyer), "row 11 balance is not the splitter's prime (USDC)");
        require(data[57 + 4] == nft.balanceOf(buyer, RATCHET_V2_INDEX), "row 11 nftBalance");
        require(data[57 + 5] == RATCHET_V2_INDEX, "row 11 index");
        console.log("4. StepLockGate accepts 11; MintPageView row 11 reads the splitter's prime (USDC)");
    }
}
