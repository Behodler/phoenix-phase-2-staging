// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "@forge-std/Test.sol";
import {DeployMocksSepolia} from "../script/DeployMocksSepolia.s.sol";
import {StepLockLocalWiring} from "../script/helpers/StepLockLocalWiring.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {GatherV2} from "@yield-claim-nft/dispatchers/GatherV2.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {PauserV2} from "@pauser/PauserV2.sol";
import {BatchNFTMinterNudgeDiscount} from "nft-staking/BatchNFTMinterNudgeDiscount.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {MockRewardToken} from "../src/mocks/MockRewardToken.sol";
import {MockUSDS} from "../src/mocks/MockUSDS.sol";
import {MockPhUSD} from "../src/mocks/MockPhUSD.sol";
import {MockKendu} from "../src/mocks/MockKendu.sol";
import {MockWBTC} from "../src/mocks/MockWBTC.sol";
import {MockEYE} from "../src/mocks/MockEYE.sol";
import {MockUniswapV3SwapRouter} from "../src/mocks/MockUniswapV3SwapRouter.sol";

/// @dev The two `token0()/token1()` reads the minter's `setSwapRoute` pair check makes.
contract StepLockFixturePair {
    address public token0;
    address public token1;

    constructor(address a, address b) {
        token0 = a;
        token1 = b;
    }
}

/// @title DeployMocksSepoliaStepLockParamsTest
/// @notice Story 141: pins the step-lock parameters DeployMocksSepolia (and DeployMocks) wire through
///         `StepLockLocalWiring` - the D1 values (maxReservedSteps 10, maxPriceSpreadBps 10, accepted
///         indices 1/2/3, treasuryRecipient unset), growth 2 bp, `minRestart(USDC) == 1e6 ==
///         SWEEP_FLOOR_USDC`, the lock gate set and the old minter frozen - by running the library's
///         sequence against a minimal NFTMinterV2 / PauserV2 fixture priced like mainnet on 2026-11-25
///         (plan §2: EYE/SCX/FLX $10.957/$10.716/$10.036, LSP $18.60, index 5 at 17,624 sats).
contract DeployMocksSepoliaStepLockParamsTest is Test {
    DeployMocksSepolia internal sepolia;

    MockRewardToken internal usdc;
    MockUSDS internal usds;
    MockPhUSD internal phUSD;
    MockKendu internal kendu;
    MockWBTC internal wbtc;
    NFTMinterV2 internal nft;
    PauserV2 internal pauser;
    GatherV2 internal gatherWBTC;
    BatchNFTMinterNudgeDiscount internal oldMinter;

    address internal owner;
    address internal susds = makeAddr("sUSDS");
    address internal staker = makeAddr("NFTStaker");
    address internal hook = makeAddr("mintDebtHook");
    address internal psm = makeAddr("psm");
    address internal uniRouter = makeAddr("uniV2Router");
    StepLockFixturePair internal pair;

    function setUp() public {
        owner = address(this);
        sepolia = new DeployMocksSepolia();
        usdc = new MockRewardToken();
        usds = new MockUSDS();
        phUSD = new MockPhUSD();
        kendu = new MockKendu();
        wbtc = new MockWBTC();
        pauser = new PauserV2(address(new MockEYE()));
        nft = new NFTMinterV2(owner);
        pair = new StepLockFixturePair(susds, address(phUSD));

        nft.registerDispatcher(address(new GatherV2(address(usdc), owner, owner)), 10_957_000, 2); // 1 EYE
        nft.registerDispatcher(address(new GatherV2(address(usdc), owner, owner)), 10_716_000, 2); // 2 SCX
        nft.registerDispatcher(address(new GatherV2(address(usdc), owner, owner)), 10_036_000, 2); // 3 FLX
        nft.registerDispatcher(address(new GatherV2(address(usds), owner, owner)), 18.6e18, 1); // 4 LSP
        gatherWBTC = new GatherV2(address(wbtc), owner, owner);
        gatherWBTC.setMetadata("WBTC NFT", "ipfs://wbtc", "Accumulates WBTC");
        nft.registerDispatcher(address(gatherWBTC), 17_624, 1200); // 5 WBTC (sats)

        oldMinter = new BatchNFTMinterNudgeDiscount(owner);
        oldMinter.setPauser(address(pauser));
        pauser.register(address(oldMinter));
    }

    function _inputs() internal view returns (StepLockLocalWiring.MinterInputs memory) {
        return StepLockLocalWiring.MinterInputs({
            owner: owner,
            nftMinter: nft,
            pauser: pauser,
            usdc: address(usdc),
            phUSD: address(phUSD),
            kendu: address(kendu),
            nftStaker: staker,
            mintDebtHook: hook,
            psm: psm,
            susds: susds,
            uniV2Router: uniRouter,
            phusdSusdsPair: address(pair),
            streamDuration: sepolia.SEPOLIA_NUDGE_DISCOUNT_STREAM_DURATION(),
            registerBonusStreams: true
        });
    }

    function test_d1ParametersArePinned() public pure {
        assertEq(StepLockLocalWiring.MAX_RESERVED_STEPS, 10, "maxReservedSteps (D1)");
        assertEq(StepLockLocalWiring.MAX_PRICE_SPREAD_BPS, 10, "maxPriceSpreadBps (D1)");
        assertEq(StepLockLocalWiring.RELOCK_COOLDOWN_HOURS, 1, "relockCooldownHours (story 148, R1/R5: 1 h)");
        assertEq(StepLockLocalWiring.PROTOCOL_GROWTH_BPS, 2, "protocol + index-5 growth (2 bp)");
        assertEq(StepLockLocalWiring.USDC_MIN_RESTART, 1e6, "minRestart(USDC) (nft-staking:040/042)");
        uint256[] memory a = StepLockLocalWiring.acceptedIndices();
        assertEq(a.length, 3, "three accepted indices");
        assertEq(a[0], 1);
        assertEq(a[1], 2);
        assertEq(a[2], 3);
        assertLt(StepLockLocalWiring.MAX_RESERVED_STEPS, StepLockLocalWiring.MAX_FREE_PER_BATCH, "reserve < cap");
    }

    function test_sepoliaWiringEndState() public {
        (NudgeStreamerV2 v2, BatchNFTMinterNudgeDiscountLockable m) =
            StepLockLocalWiring.deployStreamerAndMinter(_inputs());
        StepLockLocalWiring.freezeOldMinter(oldMinter, pauser, owner);
        StepLockGate gate = StepLockLocalWiring.deployGate(owner, m, nft, pauser);
        UsdcToWbtcAccumulator acc = StepLockLocalWiring.convertIndex5(
            owner, nft, address(usdc), address(wbtc), address(new MockUniswapV3SwapRouter()), gatherWBTC
        );
        uint256 equalPrice = StepLockLocalWiring.equaliseAndEnable(nft, gate);

        // NudgeStreamerV2 + lockable minter.
        assertEq(v2.minRestart(address(usdc)), 1e6, "minRestart(USDC)");
        assertEq(v2.minRestart(address(usdc)), m.SWEEP_FLOOR_USDC(), "minRestart(USDC) == SWEEP_FLOOR_USDC");
        assertEq(v2.minRestart(address(phUSD)), 0, "phUSD minRestart left at 0");
        assertEq(v2.minRestart(address(kendu)), 0, "Kendu minRestart left at 0");
        assertEq(m.nudgeStreamer(), address(v2), "lockable streams from V2");
        assertEq(m.maxFreePerBatch(), 50);
        assertEq(m.overflowNFTsPerBoostPoint(), 3);
        assertEq(m.maxBoost(), 0);
        assertEq(m.discountPercent(), sepolia.NUDGE_DISCOUNT_PERCENT(), "discount percent == Sepolia/mainnet");
        assertEq(m.burnPercent(), sepolia.NUDGE_DISCOUNT_BURN_PERCENT(), "burn percent == Sepolia/mainnet");
        assertTrue(nft.authorizedMinters(address(m)), "lockable has mintFor");
        assertTrue(pauser.isRegistered(address(m)) && m.pauser() == address(pauser), "lockable on PauserV2");
        for (uint256 i; i < 3; ++i) {
            address t = i == 0 ? address(usdc) : i == 1 ? address(phUSD) : address(kendu);
            (uint256 d,,,) = v2.streams(address(m), t);
            assertEq(d, sepolia.SEPOLIA_NUDGE_DISCOUNT_STREAM_DURATION(), "V2 stream registered at the Sepolia window");
        }

        // Old minter frozen in the D6 order's end state.
        assertFalse(pauser.isRegistered(address(oldMinter)), "old minter off PauserV2");
        assertEq(oldMinter.pauser(), owner, "old minter pauser == owner");
        assertTrue(oldMinter.paused(), "old minter paused");

        // Gate.
        assertEq(address(m.lockGate()), address(gate), "lockGate set");
        assertTrue(gate.enabled(), "gate enabled");
        assertEq(gate.maxReservedSteps(), 10);
        assertEq(gate.maxPriceSpreadBps(), 10);
        // Story 148 (nft-staking:046): 1 h relock cooldown, and none running on a fresh gate.
        assertEq(gate.relockCooldownHours(), 1, "relockCooldownHours == 1");
        assertEq(gate.lockEndedAt(), 0, "lockEndedAt == 0 (no lock has ever ended)");
        assertEq(gate.relockAllowedAt(), 0, "relockAllowedAt == 0 before the first lock end");
        assertTrue(gate.acceptedIndex(1) && gate.acceptedIndex(2) && gate.acceptedIndex(3), "1/2/3 accepted");
        assertFalse(gate.acceptedIndex(5), "index 5 never locks");
        assertTrue(nft.authorizedBurners(address(gate)), "gate is a burner");
        assertTrue(pauser.isRegistered(address(gate)) && gate.pauser() == address(pauser), "gate on PauserV2");
        // Story 146 (escrow gate, nft-staking:043): the lock token is NFTMinterV2 itself (production equality),
        // and the freshly wired gate holds nothing: every id balanced at (0, 0), no lock, nothing pending.
        assertEq(address(gate.nftToken()), address(nft), "gate nftToken == NFTMinterV2 (the ERC1155)");
        assertEq(address(gate.nftMinter()), address(nft), "gate burns through NFTMinterV2");
        assertEq(address(gate.minter()), address(m), "gate minter == lockable");
        for (uint256 id = 1; id <= 5; ++id) {
            (uint256 bal, uint256 acct) = gate.accounting(id);
            assertEq(bal, 0, "gate holds no NFTs after wiring");
            assertEq(acct, 0, "gate accounts for no NFTs after wiring");
        }
        StepLockLocalWiring.requireEmptyBalancedGate(gate);

        // Index 5 -> USDC.
        (address d5, uint256 p5, uint256 g5, bool disabled5) = nft.configs(5);
        assertEq(d5, address(acc), "index 5 dispatcher is the accumulator");
        assertEq(acc.primeToken(), address(usdc), "index 5 pays USDC");
        assertEq(acc.treasuryRecipient(), address(0), "treasuryRecipient unset (D1)");
        assertFalse(pauser.isRegistered(address(acc)), "accumulator not on PauserV2 (D4)");
        assertEq(acc.name(), "WBTC NFT", "metadata copied");
        assertEq(acc.image(), "ipfs://wbtc", "metadata copied");
        assertFalse(disabled5, "index 5 re-enabled");
        assertEq(g5, 2, "index 5 growth 2 bp");
        assertEq(p5, equalPrice, "index 5 priced at the equalised price");

        // Prices equalised at the max of 1-3, growth 2.
        assertEq(equalPrice, 10_957_000, "equalised to the max protocol price");
        for (uint256 i = 1; i <= 3; ++i) {
            (, uint256 p, uint256 g,) = nft.configs(i);
            assertEq(p, equalPrice, "protocol price equalised");
            assertEq(g, 2, "protocol growth 2 bp");
        }
    }

    /// @dev D8 on a never-minted mock stack (DeployMocksSepolia): step price == protocol price x 1e12. The
    ///      gate itself still refuses (`NoMargin`); the wiring raises the mock step price to 1.7x, then enables.
    function test_d8NoMarginOnMocksRaisesTheStepPriceNeverTheGuard() public {
        (, BatchNFTMinterNudgeDiscountLockable m) = StepLockLocalWiring.deployStreamerAndMinter(_inputs());
        StepLockGate gate = StepLockLocalWiring.deployGate(owner, m, nft, pauser);
        StepLockLocalWiring.convertIndex5(
            owner, nft, address(usdc), address(wbtc), address(new MockUniswapV3SwapRouter()), gatherWBTC
        );
        for (uint256 i = 1; i <= 3; ++i) {
            nft.setPrice(i, 10e6);
        }
        nft.setPrice(4, 10e18); // == 10 USDC x 1e12: no margin
        vm.expectRevert(abi.encodeWithSelector(StepLockGate.StepLock__NoMargin.selector, 10e18, 10e18));
        gate.enable();

        uint256 equalPrice = this.equaliseAndEnableExternal(gate);
        (, uint256 stepPrice,,) = nft.configs(4);
        assertEq(equalPrice, 10e6, "equalised price");
        assertEq(stepPrice, 17e18, "mock step price raised to 1.7x the protocol price");
        assertTrue(gate.enabled(), "gate enabled once the margin exists");
    }

    /// @dev With a real margin (anvil, plan §2 prices) the step price is left exactly as it was.
    function test_stepPriceUntouchedWhenTheMarginExists() public {
        (, BatchNFTMinterNudgeDiscountLockable m) = StepLockLocalWiring.deployStreamerAndMinter(_inputs());
        StepLockGate gate = StepLockLocalWiring.deployGate(owner, m, nft, pauser);
        StepLockLocalWiring.convertIndex5(
            owner, nft, address(usdc), address(wbtc), address(new MockUniswapV3SwapRouter()), gatherWBTC
        );
        this.equaliseAndEnableExternal(gate);
        (, uint256 stepPrice,,) = nft.configs(4);
        assertEq(stepPrice, 18.6e18, "step price untouched");
    }

    function equaliseAndEnableExternal(StepLockGate gate) external returns (uint256) {
        return StepLockLocalWiring.equaliseAndEnable(nft, gate);
    }
}
