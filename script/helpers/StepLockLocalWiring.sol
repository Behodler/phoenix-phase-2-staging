// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {ITokenMinterV2} from "@yield-claim-nft/interfaces/ITokenMinterV2.sol";
import {INFTMinterV2} from "@yield-claim-nft/interfaces/INFTMinterV2.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import {ATokenDispatcherV2} from "@yield-claim-nft/dispatchers/ATokenDispatcherV2.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {PauserV2} from "@pauser/PauserV2.sol";
import {BatchNFTMinterNudgeDiscount} from "nft-staking/BatchNFTMinterNudgeDiscount.sol";
import {BatchNFTMinterNudgeDiscountLockable} from "nft-staking/BatchNFTMinterNudgeDiscountLockable.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {IStepLockMinter} from "nft-staking/interfaces/IStepLockMinter.sol";
import {ISkyPSM} from "nft-staking/interfaces/ISkyPSM.sol";
import {IMintDebtRatio} from "nft-staking/interfaces/IMintDebtRatio.sol";

/// @title  StepLockLocalWiring
/// @notice Story 141 (step-lock). The mock-chain rehearsal of the step-lock mainnet cutover
///         (phase-2-staging `docs/NudgeLock/step-lock-plan.md` §4), shared by `DeployMocks` (Phase
///         11.21, anvil) and `DeployMocksSepolia` (Phase 11.21, Sepolia mock stack, dry run only in
///         this story), and pinned by `test/DeployMocksSepoliaStepLockParams.t.sol`, so the forge test
///         drives exactly the wiring both scripts run.
///
///         The scripts call the steps in this order (plan §4 order, D6 freeze order):
///           1. `deployStreamerAndMinter`: NudgeStreamerV2 (`setMinRestart(USDC, 1e6)`), the lockable
///              minter configured exactly as the current nudge-discount minter, mintFor authority,
///              PauserV2 (setPauser THEN register), the USDC/phUSD/Kendu streams on V2 (whitelist
///              BEFORE `registerStream`), then `setNudgeStreamer(V2)` LAST. No batch can run between
///              `setNudgeStreamer` and `registerStream` because the stream is registered first
///              (nft-staking:042 fails closed: `BatchMint__NoDiscountAvailable`).
///           2. `freezeOldMinter`: `PauserV2.unregister(old)` -> `old.setPauser(owner)` -> `old.pause()`.
///              The old minter keeps its `NudgeDiscountBatchMinter` address key and its mintFor right
///              (mainnet step 11 retires it only once its reserve is drained; out of scope here).
///           3. `deployGate`: `StepLockGate` (accepted 1/2/3, maxReservedSteps 10, maxPriceSpreadBps 10,
///              1 h relock cooldown (story 148, nft-staking:046: replaces the public-batch gap rule;
///              `lockEndedAt` 0 on a fresh gate), enabled false; story 146: escrow gate, `nftToken_` =
///              NFTMinterV2, which IS the ERC1155),
///              PauserV2 (setPauser THEN register), `lockable.setLockGate(gate)`,
///              `NFTMinterV2.setAuthorizedBurner(gate, true)` (the escrow gate burns from its own balance).
///           4. (in the script) every donor is repointed to the lockable minter AND to V2.
///           5. `convertIndex5`: plan §4.8 order: disable 5 -> deploy accumulator -> `setMinter` ->
///              copy metadata -> deployer as buyer, `treasuryRecipient` left unset -> `replaceDispatcher`
///              -> growth 2. Not registered on PauserV2 (D4).
///           6. `equaliseAndEnable`: indices 1-3 and 5 priced at the max of 1-3, growth 2 bp on 1/2/3/5,
///              index 5 re-enabled only after its price equals the others, then `gate.enable()`. If the
///              mock index-4 step price does not exceed the equalised price (D8), it is raised to 1.7x
///              first (mocks only; the guard itself is never weakened).
/// @dev    Internal functions, inlined into the caller like `NFTBonfireLocalWiring`: every `new` and every
///         call is made by the calling contract (the broadcasting deployer in a script). The caller must
///         own NFTMinterV2, PauserV2 and the old minter, and is made owner of everything deployed here.
///         Nothing here sends a token to any owner EOA: the deployer is the Anvil/Sepolia mock deployer.
library StepLockLocalWiring {
    // ---------------------------------------------------------------- D1 parameters (plan §5)
    /// @dev Plan §5 recommendation, adopted as D1: below `maxFreePerBatch` 50 for gas.
    uint256 internal constant MAX_RESERVED_STEPS = 10;
    /// @dev Plan §5 recommendation, adopted as D1: covers mints between the price read and setPrice.
    uint256 internal constant MAX_PRICE_SPREAD_BPS = 10;
    /// @dev relock-cooldown-plan.md decision R1/R5: global relock cooldown, whole hours; 1 h at deploy (product owner, 2026-12-03).
    uint256 internal constant RELOCK_COOLDOWN_HOURS = 1;
    /// @dev The mainnet target growth for the protocol NFTs (and index 5 at cutover), 2 bp.
    uint256 internal constant PROTOCOL_GROWTH_BPS = 2;
    /// @dev nft-staking:040/042: `minRestart(USDC)` MUST equal the lockable's `SWEEP_FLOOR_USDC` (1 USDC raw).
    uint256 internal constant USDC_MIN_RESTART = 1e6;
    /// @dev Index-5 WBTC NFT, and the index-4 nudge-discount NFT the lock reserves steps of.
    uint256 internal constant WBTC_INDEX = 5;
    uint256 internal constant STEP_INDEX = 4;
    /// @dev Plan §5 route: the USDC/WBTC 0.3% V3 pool tier. On the mocks the router is the story-110
    ///      `MockUniswapV3SwapRouter`, which honours any tier; the buy itself is phStaging2:143's.
    uint24 internal constant WBTC_POOL_FEE = 3000;
    /// @dev The cap/boost terms the current nudge-discount minter runs (nft-staking:034 defaults).
    uint256 internal constant MAX_FREE_PER_BATCH = 50;
    uint256 internal constant OVERFLOW_NFTS_PER_BOOST_POINT = 3;
    uint8 internal constant MAX_BOOST = 0;
    uint8 internal constant DISCOUNT_PERCENT = 50;
    uint8 internal constant BURN_PERCENT = 100;
    /// @dev Mock-only D8 fallback: step price = 1.7 x the equalised protocol price (mainnet ratio, plan §2).
    uint256 internal constant MOCK_STEP_PRICE_RATIO_X10 = 17;

    /// @notice Accepted lock currencies: EYE / SCX / FLX (indices 1, 2, 3). Index 5 never locks.
    function acceptedIndices() internal pure returns (uint256[] memory a) {
        a = new uint256[](3);
        a[0] = 1;
        a[1] = 2;
        a[2] = 3;
    }

    /// @dev Everything `deployStreamerAndMinter` needs, read off the calling script.
    struct MinterInputs {
        address owner; // the broadcasting deployer
        NFTMinterV2 nftMinter;
        PauserV2 pauser;
        address usdc; // discount token (6dp)
        address phUSD; // bonus
        address kendu; // bonus
        address nftStaker;
        address mintDebtHook; // BalancerPoolerMintDebtHook (ratio 50, recipient NFTStaker)
        address psm;
        address susds;
        address uniV2Router;
        address phusdSusdsPair;
        uint256 streamDuration;
        bool registerBonusStreams; // armed (Kendu promo) leg: phUSD + Kendu streams on V2 too
    }

    // ---------------------------------------------------------------- 1. streamer + minter

    function deployStreamerAndMinter(MinterInputs memory t)
        internal
        returns (NudgeStreamerV2 v2, BatchNFTMinterNudgeDiscountLockable m)
    {
        v2 = new NudgeStreamerV2(t.owner);
        v2.setMinRestart(t.usdc, USDC_MIN_RESTART);
        require(v2.minRestart(t.usdc) == USDC_MIN_RESTART, "story-141: V2 minRestart(USDC) != 1e6");
        require(v2.minRestart(t.phUSD) == 0 && v2.minRestart(t.kendu) == 0, "story-141: bonus minRestart must stay 0");

        m = new BatchNFTMinterNudgeDiscountLockable(t.owner);
        require(m.SWEEP_FLOOR_USDC() == USDC_MIN_RESTART, "story-141: minRestart(USDC) must equal SWEEP_FLOOR_USDC");

        // Pinned NFT minter + dispatcher index (UniPoolerV2, index 4, USDS prime).
        m.setTokenMinter(ITokenMinterV2(address(t.nftMinter)));
        m.setDispatcherIndex(STEP_INDEX);

        // Whitelist in the documented order; USDC is the discount token, so not a bonus token.
        m.setNudgeTokenWhitelist(t.usdc, true);
        m.setNudgeTokenWhitelist(t.phUSD, true);
        m.setNudgeTokenWhitelist(t.kendu, true);
        require(m.getNudgeTokens().length == 3, "story-141: expected 3 whitelisted nudge tokens");

        _configureBuy(m, t);

        // Free-mint authority (the owner owns NFTMinterV2).
        t.nftMinter.setAuthorizedMinter(address(m), true);
        require(t.nftMinter.authorizedMinters(address(m)), "story-141: lockable lacks mintFor authority");

        // PauserV2: setPauser THEN register.
        m.setPauser(address(t.pauser));
        t.pauser.register(address(m));
        require(m.pauser() == address(t.pauser) && t.pauser.isRegistered(address(m)), "story-141: lockable PauserV2");

        // Streams on V2 (whitelisted above), then setNudgeStreamer LAST.
        v2.registerStream(address(m), t.usdc, t.streamDuration);
        if (t.registerBonusStreams) {
            v2.registerStream(address(m), t.phUSD, t.streamDuration);
            v2.registerStream(address(m), t.kendu, t.streamDuration);
        }
        (uint256 duration,,,) = v2.streams(address(m), t.usdc);
        require(duration == t.streamDuration, "story-141: USDC stream not registered on V2");
        m.setNudgeStreamer(address(v2));
        require(m.nudgeStreamer() == address(v2), "story-141: lockable nudgeStreamer != V2");
    }

    function _configureBuy(BatchNFTMinterNudgeDiscountLockable m, MinterInputs memory t) private {
        m.setDiscountToken(t.usdc);
        m.setDiscountPercent(DISCOUNT_PERCENT);
        m.setBurnPercent(BURN_PERCENT);
        m.setNFTStaker(t.nftStaker);
        m.setMintDebtHook(IMintDebtRatio(t.mintDebtHook));
        m.setPSM(ISkyPSM(t.psm));
        m.setSUSDS(IERC4626(t.susds));
        m.setSwapRoute(t.uniV2Router, t.phusdSusdsPair, t.phUSD); // after setSUSDS
        m.setAuthorizedBuyer(t.owner, true);
        // Set explicitly (they are the constructor defaults) so an upstream default change fails loudly.
        m.setMaxFreePerBatch(MAX_FREE_PER_BATCH);
        m.setOverflowNFTsPerBoostPoint(OVERFLOW_NFTS_PER_BOOST_POINT);
        m.setMaxBoost(MAX_BOOST);

        require(address(m.discountToken()) == t.usdc, "story-141: discountToken");
        require(m.discountPercent() == DISCOUNT_PERCENT && m.burnPercent() == BURN_PERCENT, "story-141: discount/burn");
        require(m.nftStaker() == t.nftStaker, "story-141: nftStaker");
        require(address(m.mintDebtHook()) == t.mintDebtHook, "story-141: mintDebtHook");
        require(address(m.psm()) == t.psm && address(m.sUSDS()) == t.susds, "story-141: psm/sUSDS");
        require(
            m.router() == t.uniV2Router && m.pair() == t.phusdSusdsPair && m.phUSD() == t.phUSD, "story-141: swap route"
        );
        require(m.buyerAuthVersion(t.owner) == m.authVersion(), "story-141: owner is not an authorised buyer");
        require(m.maxFreePerBatch() == MAX_FREE_PER_BATCH, "story-141: maxFreePerBatch must be 50");
        require(
            m.overflowNFTsPerBoostPoint() == OVERFLOW_NFTS_PER_BOOST_POINT, "story-141: overflowNFTsPerBoostPoint != 3"
        );
        require(m.maxBoost() == MAX_BOOST, "story-141: maxBoost must be 0");
        address[] memory bonus = m.getBonusTokens();
        require(bonus.length == 2 && bonus[0] == t.phUSD && bonus[1] == t.kendu, "story-141: bonus tokens");
    }

    // ---------------------------------------------------------------- 2. freeze the old minter

    /// @dev D6 / story 119 PauserV2 order. `PauserV2.unregister` is unconditional (PauserV2.sol:191),
    ///      so it runs first; never pause before unregistering (a paused registrant bricks pause()).
    function freezeOldMinter(BatchNFTMinterNudgeDiscount old, PauserV2 pauser, address owner) internal {
        if (pauser.isRegistered(address(old))) pauser.unregister(address(old));
        if (old.pauser() != owner) old.setPauser(owner);
        if (!old.paused()) old.pause();
        require(!pauser.isRegistered(address(old)), "story-141: old minter still on PauserV2");
        require(old.pauser() == owner && old.paused(), "story-141: old minter not frozen");
    }

    // ---------------------------------------------------------------- 3. gate

    function deployGate(address owner, BatchNFTMinterNudgeDiscountLockable m, NFTMinterV2 nftMinter, PauserV2 pauser)
        internal
        returns (StepLockGate gate)
    {
        // Story 146 (nft-staking:043 escrow gate): `nftToken_` is the ERC1155 a lock is transferred on. It
        // is sourced from the SAME NFTMinterV2 the gate burns through, because NFTMinterV2 IS the protocol
        // ERC1155 (on the Anvil and Sepolia mock stacks exactly as on mainnet). A wrong token would let
        // nobody lock, and the receive hook trusts only `msg.sender == nftToken`, so it is read back below.
        gate = new StepLockGate(
            owner,
            IStepLockMinter(address(m)),
            INFTMinterV2(address(nftMinter)),
            IERC1155(address(nftMinter)),
            acceptedIndices(),
            MAX_RESERVED_STEPS,
            MAX_PRICE_SPREAD_BPS,
            RELOCK_COOLDOWN_HOURS
        );
        require(address(gate.nftToken()) == address(nftMinter), "story-146: gate nftToken != NFTMinterV2");
        require(address(gate.nftMinter()) == address(nftMinter), "story-146: gate nftMinter != NFTMinterV2");
        require(address(gate.minter()) == address(m), "story-146: gate minter != lockable");
        require(!gate.enabled(), "story-141: gate must deploy disabled");
        require(
            gate.acceptedIndex(1) && gate.acceptedIndex(2) && gate.acceptedIndex(3) && !gate.acceptedIndex(WBTC_INDEX)
                && !gate.acceptedIndex(STEP_INDEX) && gate.acceptedIndices().length == 3,
            "story-141: accepted indices must be exactly 1/2/3"
        );
        require(gate.maxReservedSteps() == MAX_RESERVED_STEPS, "story-141: maxReservedSteps != 10");
        require(gate.maxPriceSpreadBps() == MAX_PRICE_SPREAD_BPS, "story-141: maxPriceSpreadBps != 10");
        require(gate.relockCooldownHours() == RELOCK_COOLDOWN_HOURS, "story-148: relockCooldownHours != 1");
        require(gate.lockEndedAt() == 0, "story-148: gate must deploy with lockEndedAt 0 (no cooldown running)");

        gate.setPauser(address(pauser));
        pauser.register(address(gate));
        require(gate.pauser() == address(pauser) && pauser.isRegistered(address(gate)), "story-141: gate PauserV2");

        m.setLockGate(address(gate));
        require(address(m.lockGate()) == address(gate), "story-141: lockGate not set");

        nftMinter.setAuthorizedBurner(address(gate), true);
        require(nftMinter.authorizedBurners(address(gate)), "story-141: gate is not an NFTMinterV2 burner");
    }

    /// @notice Story 146 end state: the escrow gate holds nothing it has not accounted for, and (straight
    ///         after a deploy) holds nothing at all. For every accepted index and the never-accepted 4/5,
    ///         `accounting(id)` must read `(0, 0)`, no lock is recorded and nothing is pending a burn.
    ///         Story 148 (nft-staking:046): no lock has ever ended, so `lockEndedAt` is 0 and no relock
    ///         cooldown is running.
    function requireEmptyBalancedGate(StepLockGate gate) internal view {
        uint256[5] memory ids = [uint256(1), 2, 3, STEP_INDEX, WBTC_INDEX];
        for (uint256 i; i < ids.length; ++i) {
            (uint256 balance, uint256 accounted) = gate.accounting(ids[i]);
            require(balance == 0 && accounted == 0, "story-146: gate accounting not (0,0) after deploy");
        }
        (address holder, uint256 reserved,) = gate.lockInfo();
        require(holder == address(0) && reserved == 0, "story-146: gate must deploy with no lock recorded");
        require(gate.pendingBurnIndices().length == 0, "story-146: gate must deploy with nothing pending");
        (uint256[] memory escrowIds,) = gate.escrow();
        require(escrowIds.length == 0, "story-146: gate must deploy with an empty escrow");
        require(gate.lockEndedAt() == 0, "story-148: gate must deploy with lockEndedAt 0 (no cooldown running)");
    }

    // ---------------------------------------------------------------- 5. index 5 -> USDC

    /// @dev Plan §4.8 order. The price and the re-enable are `equaliseAndEnable`'s.
    function convertIndex5(
        address owner,
        NFTMinterV2 nftMinter,
        address usdc,
        address wbtc,
        address v3Router,
        ATokenDispatcherV2 oldDispatcher
    ) internal returns (UsdcToWbtcAccumulator acc) {
        (address current,,,) = nftMinter.configs(WBTC_INDEX);
        require(current == address(oldDispatcher), "story-141: index 5 is not the GatherWBTC dispatcher");

        // 1. Stop index-5 mints: its stored price is in WBTC sats and would sell for USDC dust.
        nftMinter.setDispatcherDisabled(WBTC_INDEX, true);

        // 2. Deploy.
        acc = new UsdcToWbtcAccumulator(usdc, wbtc, v3Router, WBTC_POOL_FEE, owner);
        require(acc.primeToken() == usdc && acc.targetToken() == wbtc, "story-141: accumulator tokens");

        // 3. Wire the minter: replaceDispatcher does NOT, and an unwired dispatcher bricks mint(5).
        acc.setMinter(address(nftMinter));

        // 4. Metadata, so uri(5) survives the swap.
        acc.setMetadata(oldDispatcher.name(), oldDispatcher.image(), oldDispatcher.description());

        // 5. Owner as buyer; treasuryRecipient stays address(0) (D1): rescues are impossible until set.
        acc.setAuthorizedBuyer(owner, true);
        require(acc.treasuryRecipient() == address(0), "story-141: treasuryRecipient must be unset at deploy");

        // 6. Swap the dispatcher behind index 5.
        nftMinter.replaceDispatcher(WBTC_INDEX, address(acc));
        (current,,,) = nftMinter.configs(WBTC_INDEX);
        require(
            current == address(acc) && nftMinter.dispatcherToIndex(address(acc)) == WBTC_INDEX, "story-141: index 5"
        );

        // 7. Growth 2 bp, matching the protocol NFTs.
        nftMinter.setGrowthFactor(WBTC_INDEX, PROTOCOL_GROWTH_BPS);
    }

    // ---------------------------------------------------------------- 6. prices + enable

    /// @return equalPrice The equalised USDC (6dp) price of indices 1, 2, 3 and 5.
    function equaliseAndEnable(NFTMinterV2 nftMinter, StepLockGate gate) internal returns (uint256 equalPrice) {
        for (uint256 i = 1; i <= 3; ++i) {
            (, uint256 p,,) = nftMinter.configs(i);
            if (p > equalPrice) equalPrice = p;
        }
        require(equalPrice > 0, "story-141: protocol NFT prices unset");
        for (uint256 i = 1; i <= 3; ++i) {
            nftMinter.setPrice(i, equalPrice);
            nftMinter.setGrowthFactor(i, PROTOCOL_GROWTH_BPS);
        }
        nftMinter.setPrice(WBTC_INDEX, equalPrice);

        // Re-enable index 5 only once its price equals the protocol price (the gate does not cover 5).
        (, uint256 p5, uint256 g5, bool disabled5) = nftMinter.configs(WBTC_INDEX);
        require(p5 == equalPrice && g5 == PROTOCOL_GROWTH_BPS && disabled5, "story-141: index 5 not ready");
        nftMinter.setDispatcherDisabled(WBTC_INDEX, false);

        // D8: enable() compares the 18dp USDS step price with the 6dp USDC price x 1e12. MOCKS ONLY: a stack
        // whose index 4 was never minted (DeployMocksSepolia) has the step price EQUAL to the protocol price
        // (10 USDS vs 10 USDC), which enable() rightly refuses. The story's D8 rule is to pick mock prices
        // that satisfy the guard, never to weaken it, so the step price is raised to the mainnet ratio
        // (LSP $18.60 / EYE $10.957 ~= 1.7, plan §2). Every caller of this library is a mock deploy; the
        // phStaging2:142 mainnet cutover has its own script and never bumps a live price.
        (, uint256 stepPrice,,) = nftMinter.configs(STEP_INDEX);
        uint256 maxScaled = equalPrice * gate.PRICE_SCALE();
        if (stepPrice <= maxScaled) {
            nftMinter.setPrice(STEP_INDEX, maxScaled * MOCK_STEP_PRICE_RATIO_X10 / 10);
            (, stepPrice,,) = nftMinter.configs(STEP_INDEX);
        }
        require(stepPrice > maxScaled, "story-141: step price does not exceed the protocol price");
        gate.enable();
        require(gate.enabled(), "story-141: gate not enabled");
    }
}
