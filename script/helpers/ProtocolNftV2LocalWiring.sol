// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {ATokenDispatcherV2} from "@yield-claim-nft/dispatchers/ATokenDispatcherV2.sol";
import {DefaultDispatchHook} from "@yield-claim-nft/hooks/DefaultDispatchHook.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";

/// @dev The one lockable-minter read this phase needs: is the prime token on its nudge whitelist.
interface IProtocolNftV2NudgeWhitelist {
    function isNudgeToken(address token) external view returns (bool);
}

/// @title  ProtocolNftV2LocalWiring  (story 154, epic protocol-nft-v2)
/// @notice The ONE implementation of the protocol-nft-v2 end state on the mock chains, shared by DeployMocks
///         (anvil, Phase 11.23) and DeployMocksSepolia (Phase 11.23) so the two stay in lockstep, and pinned by
///         test/DeployMocksSepoliaProtocolNftV2Params.t.sol. It mirrors the mainnet cutover phStaging2:156
///         prepares for the human's broadcast (design doc `docs/2026-12-19-protocol-nft-v2-and-ratchet-v2-plan.md`
///         §3, §5.5, §5.7), except that on mainnet index 11 is a `RatchetTreasurySplit` from the start
///         (phStaging2:161). Here it is a stock Uniboost until Phase 11.24 swaps the splitter in
///         (`RatchetTreasurySplitWiring`). The caller runs the steps in this FIXED order, so the new indices are 8-11 on every
///         network:
///           1+2. `deployDispatchers`: three V2 Uniboosts (EYE / SCX / FLX) built from their V1 counterparts'
///                prime / router / target pool / target token, and the Ratchet V2 Uniboost (D1: a stock
///                Uniboost, `donationSplit = 100`; its constructor pool and target are the EYE pair and EYE,
///                VESTIGIAL because a 100% split never retains anything to `pool()`). Each: `setMinter`,
///                `setRecipient(lockable minter)`, `setNudgeStreamer(NudgeStreamerV2)`, the split (50 / 100),
///                and `setMetadata` copied from its V1 counterpart (D9). NO `setHook`: every one keeps the
///                `DefaultDispatchHook` its constructor installed, which accrues no mint debt.
///           3.   `requireStreamReady`: the (lockable, USDC) stream exists and USDC is whitelisted on the lockable
///                minter. `registerStream` is NEVER called (D5): it would reset the live stream window.
///           4.   `authorisePooler`: MultiPoolerV2 authorised on the three V2 Uniboosts. NEVER on Ratchet V2.
///           5.   `register`: EYE V2 -> 8, SCX V2 -> 9, FLX V2 -> 10 at the V1 counterpart's current price, growth
///                2 bp; Ratchet V2 -> 11 at the lowest of the index 1/2/3 prices, growth 1 bp. Each index read back.
///           6.   `disableV1`: `setDispatcherDisabled(1/2/3, true)`; index 7 is already disabled (Phase 11.19).
///           7.   `acceptOnGate`: `StepLockGate.setAcceptedIndex(8..11, true)`. The gate is already enabled and is
///                never disabled / re-enabled here (D7). 1/2/3 stay accepted, 7 stays not accepted.
///           8.   (in the script) batch minters, D8: Eye/Scx/Flx batch minters repointed to 8/9/10 with
///                `repointBatchMinters`; Ratchet V2 gets a NEW nudgeless `BatchNFTMinter` (index 11), checked by
///                `checkRatchetV2BatchMinter`.
///           9.   (in the script) MintPageView: the mock chains already deploy the story-153 view (rows 8-11).
///           10.  `requireEndState`: hooks are `DefaultDispatchHook` (codehash), Ratchet V2 split 100, 1/2/3/7
///                disabled, 8-11 enabled at the expected dispatchers, gate acceptance as above.
/// @dev    Internal functions, inlined into the caller like `StepLockLocalWiring`: every `new` and every call is
///         made by the calling contract (the broadcasting deployer in a script). The caller must own NFTMinterV2,
///         StepLockGate and the batch minters, and is made owner of everything deployed here. Uniboosts have no
///         `pauser()` / `setPauser`, so there is nothing to register on PauserV2 (and nothing to unregister).
///         Nothing here sends a token to any owner EOA.
library ProtocolNftV2LocalWiring {
    // ---------------------------------------------------------------- indices (fixed on every network)
    uint256 internal constant EYE_V1_INDEX = 1;
    uint256 internal constant SCX_V1_INDEX = 2;
    uint256 internal constant FLX_V1_INDEX = 3;
    uint256 internal constant RATCHET_V1_INDEX = 7;
    uint256 internal constant EYE_V2_INDEX = 8;
    uint256 internal constant SCX_V2_INDEX = 9;
    uint256 internal constant FLX_V2_INDEX = 10;
    uint256 internal constant RATCHET_V2_INDEX = 11;
    /// @dev `NFTMinterV2.nextIndex()` before Phase 11.23 registers anything (indices 1-7 exist).
    uint256 internal constant NEXT_INDEX_BEFORE = 8;

    // ---------------------------------------------------------------- economics (design §3.2 / §3.3, D2)
    /// @dev V2 protocol tokens: half to the nudge pot, half retained for MultiPoolerV2 to pool, as V1.
    uint256 internal constant V2_DONATION_SPLIT = 50;
    /// @dev Ratchet V2: the whole mint price to the nudge pot; nothing retained, nothing pooled.
    uint256 internal constant RATCHET_V2_DONATION_SPLIT = 100;
    /// @dev Growth per mint: 2 bp for the V2 protocol tokens (as V1 today), 1 bp for Ratchet V2.
    uint256 internal constant V2_GROWTH_BPS = 2;
    uint256 internal constant RATCHET_V2_GROWTH_BPS = 1;

    /// @dev Everything the phase reads off the calling script.
    struct Inputs {
        address owner; // the broadcasting deployer
        NFTMinterV2 nftMinter;
        StepLockGate gate;
        address lockableMinter; // NudgeDiscountLockableBatchMinter: every donor's recipient
        NudgeStreamerV2 streamer; // NudgeStreamerV2: every donor's streamer
        MultiPoolerV2 multiPoolerV2;
        address usdc; // the prime token of every V1 / V2 Uniboost
        Uniboost[3] v1; // EYE, SCX, FLX at indices 1/2/3
        address ratchetV1; // the index-7 NudgeRatchet (metadata source for Ratchet V2)
    }

    /// @dev The four dispatchers Phase 11.23 deploys.
    struct Deployed {
        Uniboost[3] v2; // EYE V2, SCX V2, FLX V2 (indices 8/9/10)
        Uniboost ratchetV2; // index 11
    }

    // ---------------------------------------------------------------- 1 + 2. deploy and wire

    function deployDispatchers(Inputs memory t) internal returns (Deployed memory d) {
        _requireV1Layout(t);
        for (uint256 i; i < 3; ++i) {
            Uniboost v1 = t.v1[i];
            d.v2[i] = new Uniboost(v1.primeToken(), v1.router(), v1.targetPool(), v1.targetToken(), t.owner);
            _wire(d.v2[i], t, V2_DONATION_SPLIT);
            // A custom prime -> pair route on V1 is carried over; the default 2-hop path needs nothing.
            address[] memory path = v1.primeToPairPath();
            if (path.length > 2) d.v2[i].setPrimeToPairPath(path);
            d.v2[i].setMetadata(v1.name(), v1.image(), v1.description());
            require(
                d.v2[i].targetToken() == v1.targetToken() && d.v2[i].targetPool() == v1.targetPool()
                    && d.v2[i].router() == v1.router() && d.v2[i].primeToken() == v1.primeToken(),
                "story-154: V2 Uniboost does not mirror its V1 counterpart"
            );
        }

        // D1: Ratchet V2 is a stock Uniboost. Its pool/target are VESTIGIAL (the EYE pair and EYE): a 100% split
        // retains nothing, so `pool()` always reverts "nothing to pool", and no pooler is ever authorised on it.
        Uniboost eye = t.v1[0];
        d.ratchetV2 = new Uniboost(eye.primeToken(), eye.router(), eye.targetPool(), eye.targetToken(), t.owner);
        _wire(d.ratchetV2, t, RATCHET_V2_DONATION_SPLIT);
        ATokenDispatcherV2 r1 = ATokenDispatcherV2(t.ratchetV1);
        d.ratchetV2.setMetadata(r1.name(), r1.image(), r1.description());
    }

    function _wire(Uniboost u, Inputs memory t, uint256 split) private {
        u.setMinter(address(t.nftMinter));
        u.setRecipient(t.lockableMinter);
        u.setNudgeStreamer(address(t.streamer));
        u.setDonationSplit(split);
        require(u.primeToken() == t.usdc, "story-154: dispatcher prime is not USDC");
        require(u.recipient() == t.lockableMinter, "story-154: dispatcher recipient is not the lockable minter");
        require(u.nudgeStreamer() == address(t.streamer), "story-154: dispatcher streamer is not NudgeStreamerV2");
        require(u.donationSplit() == split, "story-154: donation split did not read back");
        require(u.owner() == t.owner, "story-154: dispatcher owner");
    }

    /// @dev The layout Phase 11.23 builds on: indices 1-7 exist, 1/2/3 are the V1 Uniboosts wired to the
    ///      lockable minter through NudgeStreamerV2 at a 50% split, 7 is the disabled NudgeRatchet.
    function _requireV1Layout(Inputs memory t) private view {
        require(t.nftMinter.nextIndex() == NEXT_INDEX_BEFORE, "story-154: NFTMinterV2.nextIndex() != 8");
        for (uint256 i; i < 3; ++i) {
            Uniboost v1 = t.v1[i];
            (address d,,,) = t.nftMinter.configs(EYE_V1_INDEX + i);
            require(d == address(v1), "story-154: indices 1/2/3 are not the V1 Uniboosts");
            require(v1.primeToken() == t.usdc, "story-154: V1 Uniboost prime is not USDC");
            require(v1.recipient() == t.lockableMinter, "story-154: V1 Uniboost recipient is not the lockable minter");
            require(v1.nudgeStreamer() == address(t.streamer), "story-154: V1 Uniboost streamer is not NudgeStreamerV2");
            require(v1.donationSplit() == V2_DONATION_SPLIT, "story-154: V1 Uniboost split is not 50");
        }
        (address d7,,, bool disabled7) = t.nftMinter.configs(RATCHET_V1_INDEX);
        require(d7 == t.ratchetV1 && disabled7, "story-154: index 7 is not the disabled NudgeRatchet");
    }

    // ---------------------------------------------------------------- 3. stream (D5)

    function requireStreamReady(Inputs memory t) internal view {
        (uint256 duration,,,) = t.streamer.streams(t.lockableMinter, t.usdc);
        require(duration > 0, "story-154: (lockable, USDC) stream is not registered on NudgeStreamerV2");
        require(
            IProtocolNftV2NudgeWhitelist(t.lockableMinter).isNudgeToken(t.usdc),
            "story-154: USDC is not whitelisted on the lockable minter"
        );
    }

    // ---------------------------------------------------------------- 4. pooler

    function authorisePooler(Inputs memory t, Deployed memory d) internal {
        for (uint256 i; i < 3; ++i) {
            d.v2[i].setAuthorizedPooler(address(t.multiPoolerV2), true);
            require(
                d.v2[i].poolerAuthVersion(address(t.multiPoolerV2)) == d.v2[i].authVersion(),
                "story-154: MultiPoolerV2 not authorised on a V2 Uniboost"
            );
        }
        require(
            d.ratchetV2.poolerAuthVersion(address(t.multiPoolerV2)) == 0,
            "story-154: MultiPoolerV2 must never be authorised on Ratchet V2"
        );
    }

    // ---------------------------------------------------------------- 5. register

    /// @return ratchetPrice The Ratchet V2 start price: the lowest of the index 1/2/3 prices.
    function register(Inputs memory t, Deployed memory d) internal returns (uint256 ratchetPrice) {
        ratchetPrice = type(uint256).max;
        for (uint256 i; i < 3; ++i) {
            (, uint256 p,,) = t.nftMinter.configs(EYE_V1_INDEX + i);
            require(p > 0, "story-154: V1 price unset");
            if (p < ratchetPrice) ratchetPrice = p;
            t.nftMinter.registerDispatcher(address(d.v2[i]), p, V2_GROWTH_BPS);
            _requireRegistered(t.nftMinter, address(d.v2[i]), EYE_V2_INDEX + i, p, V2_GROWTH_BPS);
        }
        t.nftMinter.registerDispatcher(address(d.ratchetV2), ratchetPrice, RATCHET_V2_GROWTH_BPS);
        _requireRegistered(t.nftMinter, address(d.ratchetV2), RATCHET_V2_INDEX, ratchetPrice, RATCHET_V2_GROWTH_BPS);
    }

    function _requireRegistered(NFTMinterV2 nft, address dispatcher, uint256 index, uint256 price, uint256 growth)
        private
        view
    {
        require(nft.dispatcherToIndex(dispatcher) == index, "story-154: dispatcher landed on the wrong index");
        (address d, uint256 p, uint256 g, bool disabled) = nft.configs(index);
        require(d == dispatcher && p == price && g == growth && !disabled, "story-154: index config did not read back");
    }

    // ---------------------------------------------------------------- 6. disable V1

    function disableV1(NFTMinterV2 nft) internal {
        for (uint256 i = EYE_V1_INDEX; i <= FLX_V1_INDEX; ++i) {
            nft.setDispatcherDisabled(i, true);
        }
        _requireV1Disabled(nft);
    }

    function _requireV1Disabled(NFTMinterV2 nft) private view {
        for (uint256 i = EYE_V1_INDEX; i <= FLX_V1_INDEX; ++i) {
            (,,, bool disabled) = nft.configs(i);
            require(disabled, "story-154: V1 index 1/2/3 is still mintable");
        }
        (,,, bool d7) = nft.configs(RATCHET_V1_INDEX);
        require(d7, "story-154: ratchet V1 (index 7) is mintable");
    }

    // ---------------------------------------------------------------- 7. gate (D7)

    function acceptOnGate(StepLockGate gate) internal {
        bool wasEnabled = gate.enabled();
        for (uint256 i = EYE_V2_INDEX; i <= RATCHET_V2_INDEX; ++i) {
            gate.setAcceptedIndex(i, true);
        }
        require(gate.enabled() == wasEnabled, "story-154: gate enabled flag moved");
        _requireGateAcceptance(gate);
    }

    function _requireGateAcceptance(StepLockGate gate) private view {
        for (uint256 i = EYE_V1_INDEX; i <= FLX_V1_INDEX; ++i) {
            require(gate.acceptedIndex(i), "story-154: V1 index 1/2/3 must stay accepted");
        }
        for (uint256 i = EYE_V2_INDEX; i <= RATCHET_V2_INDEX; ++i) {
            require(gate.acceptedIndex(i), "story-154: index 8-11 not accepted on StepLockGate");
        }
        require(!gate.acceptedIndex(RATCHET_V1_INDEX), "story-154: ratchet V1 (index 7) must not be accepted");
        require(gate.acceptedIndices().length == 7, "story-154: accepted set must be exactly 1/2/3/8/9/10/11");
    }

    // ---------------------------------------------------------------- 8. batch minters (D8)

    /// @dev Eye / Scx / Flx batch minters keep their address (UI keys stable) and loop the V2 index instead.
    ///      They are nudgeless (nudgeSize 0), so the repoint moves no pot.
    function repointBatchMinters(BatchNFTMinter[3] memory bms, NFTMinterV2 nft) internal {
        for (uint256 i; i < 3; ++i) {
            BatchNFTMinter bm = bms[i];
            require(bm.dispatcherIndex() == EYE_V1_INDEX + i, "story-154: batch minter is not on its V1 index");
            require(bm.nudgeSize() == 0 && bm.nudgePaymentToken() == address(0), "story-154: batch minter has a nudge");
            bm.setDispatcherIndex(EYE_V2_INDEX + i);
            require(bm.dispatcherIndex() == EYE_V2_INDEX + i, "story-154: batch minter index did not read back");
            require(address(bm.tokenMinter()) == address(nft), "story-154: batch minter tokenMinter");
        }
    }

    /// @notice The new Ratchet V2 batch minter's end state: NFTMinterV2, index 11, nudge off, no pauser.
    function checkRatchetV2BatchMinter(BatchNFTMinter bm, NFTMinterV2 nft) internal view {
        require(address(bm.tokenMinter()) == address(nft), "story-154: RatchetV2BatchNFTMinter tokenMinter");
        require(bm.dispatcherIndex() == RATCHET_V2_INDEX, "story-154: RatchetV2BatchNFTMinter index");
        require(
            bm.nudgeSize() == 0 && bm.nudgePaymentToken() == address(0), "story-154: RatchetV2BatchNFTMinter nudge on"
        );
        require(bm.pauser() == address(0), "story-154: RatchetV2BatchNFTMinter must not be on a Pauser");
    }

    // ---------------------------------------------------------------- 10. end state (inflation guards, design §5.1)

    function requireEndState(Inputs memory t, Deployed memory d) internal view {
        bytes32 noOp = keccak256(type(DefaultDispatchHook).runtimeCode);
        for (uint256 i; i < 3; ++i) {
            require(address(d.v2[i].hook()).codehash == noOp, "story-154: V2 Uniboost hook is not DefaultDispatchHook");
            require(d.v2[i].donationSplit() == V2_DONATION_SPLIT, "story-154: V2 split is not 50");
            _requireRegistered(
                t.nftMinter, address(d.v2[i]), EYE_V2_INDEX + i, _price(t.nftMinter, EYE_V2_INDEX + i), V2_GROWTH_BPS
            );
        }
        require(address(d.ratchetV2.hook()).codehash == noOp, "story-154: Ratchet V2 hook is not DefaultDispatchHook");
        require(d.ratchetV2.donationSplit() == RATCHET_V2_DONATION_SPLIT, "story-154: Ratchet V2 split is not 100");
        require(d.ratchetV2.poolerAuthVersion(address(t.multiPoolerV2)) == 0, "story-154: Ratchet V2 has a pooler");
        _requireRegistered(
            t.nftMinter,
            address(d.ratchetV2),
            RATCHET_V2_INDEX,
            _price(t.nftMinter, RATCHET_V2_INDEX),
            RATCHET_V2_GROWTH_BPS
        );
        require(t.nftMinter.nextIndex() == RATCHET_V2_INDEX + 1, "story-154: NFTMinterV2.nextIndex() != 12");
        _requireV1Disabled(t.nftMinter);
        _requireGateAcceptance(t.gate);
        require(t.gate.enabled(), "story-154: StepLockGate must stay enabled");
    }

    function _price(NFTMinterV2 nft, uint256 index) private view returns (uint256 p) {
        (, p,,) = nft.configs(index);
    }
}
