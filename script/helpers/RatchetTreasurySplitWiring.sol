// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {DefaultDispatchHook} from "@yield-claim-nft/hooks/DefaultDispatchHook.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";

/// @dev The one lockable-minter read this phase needs: is the prime token on its nudge whitelist.
interface IRatchetSplitNudgeWhitelist {
    function isNudgeToken(address token) external view returns (bool);
}

/// @title  RatchetTreasurySplitWiring  (story 157, epic ratchet-treasury-split)
/// @notice The ONE implementation of the Ratchet V2 treasury-split swap on the mock chains, shared by DeployMocks
///         (anvil, Phase 11.24) and DeployMocksSepolia (Phase 11.24) and pinned by
///         test/DeployMocksSepoliaProtocolNftV2Params.t.sol. It ends in the mainnet layout, but
///         takes another route: on mainnet `script/DeployMainnetProtocolNftV2.s.sol` registers the splitter at index 11
///         directly (phStaging2:161) and no stock Ratchet V2 ever exists. Here the phase runs AFTER Phase 11.23
///         (protocol-nft-v2) left the stock Ratchet V2 Uniboost (`donationSplit = 100`) at NFTMinterV2 index 11, and
///         replaces it in place:
///           1. `snapshot`: index 11 is the stock Ratchet V2 (split 100, no pooler state needed), price / growth /
///              disabled recorded for the end-state comparison.
///           2. `requireStreamReady`: the (lockable, USDC) stream exists and USDC is whitelisted. `registerStream`
///              is NEVER called (it would reset the live stream window).
///           3. `deployAndWire`: `new RatchetTreasurySplit(USDC, owner)`, `setMinter(NFTMinterV2)`,
///              `setRecipient(lockable minter)`, `setNudgeStreamer(NudgeStreamerV2)`, then `setTreasury` and
///              `setNudgeSplit` when a treasury is configured (treasury-unset mode keeps the contract defaults: split
///              100, treasury 0, i.e. 100% to the pot), and `setMetadata` copied from the old Ratchet V2. NO `setHook`.
///           4. `swap`: `NFTMinterV2.replaceDispatcher(11, splitter)`. Index 11 keeps its price, growth and disabled
///              flag; StepLockGate acceptance is per index, so it carries over, as do the Ratchet V2 batch minter and
///              the MintPageView row (both index-based).
///           5. `requireEndState`: the splitter checks the mainnet cutover and its verifier also make (see there).
/// @dev    Internal functions, inlined into the caller: every `new` and every call is made by the calling contract
///         (the broadcasting deployer in a script), which must own NFTMinterV2 and becomes the splitter's owner. The
///         treasury must be a CONTRACT and never the owner. Nothing here sends a token to any owner EOA.
library RatchetTreasurySplitWiring {
    uint256 internal constant RATCHET_V2_INDEX = 11;
    /// @dev The stock Ratchet V2's split (protocol-nft-v2 D1): the whole mint to the nudge pot.
    uint256 internal constant STOCK_RATCHET_V2_SPLIT = 100;
    /// @dev The mock chains' treasury split, as on mainnet: 60% of each Ratchet V2 mint to the nudge pot, 40% to the
    ///      treasury.
    uint256 internal constant LOCAL_NUDGE_SPLIT = 60;

    struct Inputs {
        address owner; // the broadcasting deployer
        NFTMinterV2 nftMinter;
        StepLockGate gate;
        address lockableMinter; // NudgeDiscountLockableBatchMinter: the splitter's recipient
        NudgeStreamerV2 streamer;
        address usdc;
        /// @dev address(0) selects treasury-unset mode (split stays 100, everything to the pot).
        address treasury;
        uint256 nudgeSplit;
    }

    /// @dev Index 11 before the swap.
    struct Snapshot {
        Uniboost oldRatchetV2;
        uint256 price;
        uint256 growth;
        bool disabled;
    }

    // ---------------------------------------------------------------- 1. snapshot

    function snapshot(Inputs memory t) internal view returns (Snapshot memory s) {
        require(t.nftMinter.nextIndex() > RATCHET_V2_INDEX, "story-157: index 11 (Ratchet V2) is not registered");
        address d;
        (d, s.price, s.growth, s.disabled) = t.nftMinter.configs(RATCHET_V2_INDEX);
        s.oldRatchetV2 = Uniboost(d);
        require(
            s.oldRatchetV2.donationSplit() == STOCK_RATCHET_V2_SPLIT, "story-157: index 11 is not the stock Ratchet V2"
        );
        require(s.oldRatchetV2.primeToken() == t.usdc, "story-157: Ratchet V2 prime is not USDC");
    }

    // ---------------------------------------------------------------- 2. stream

    function requireStreamReady(Inputs memory t) internal view {
        (uint256 duration,,,) = t.streamer.streams(t.lockableMinter, t.usdc);
        require(duration > 0, "story-157: (lockable, USDC) stream is not registered on NudgeStreamerV2");
        require(
            IRatchetSplitNudgeWhitelist(t.lockableMinter).isNudgeToken(t.usdc),
            "story-157: USDC is not whitelisted on the lockable minter"
        );
    }

    // ---------------------------------------------------------------- config guard

    /// @notice The treasury is a contract and never the owner; the split is a percent. Treasury-unset mode
    ///         (treasury 0) requires split 100, so a configured split can never silently mean "all to the pot".
    function requireConfig(Inputs memory t) internal view {
        require(t.nudgeSplit <= 100, "story-157: nudgeSplit > 100");
        if (t.treasury == address(0)) {
            require(t.nudgeSplit == STOCK_RATCHET_V2_SPLIT, "story-157: treasury unset requires nudgeSplit 100");
            return;
        }
        require(t.treasury != t.owner, "story-157: treasury is the owner");
        require(t.treasury.code.length > 0, "story-157: treasury has no code (must be a Safe / contract)");
    }

    // ---------------------------------------------------------------- 3. deploy and wire

    function deployAndWire(Inputs memory t, Snapshot memory s) internal returns (RatchetTreasurySplit r) {
        requireConfig(t);
        r = new RatchetTreasurySplit(t.usdc, t.owner);
        r.setMinter(address(t.nftMinter));
        r.setRecipient(t.lockableMinter);
        r.setNudgeStreamer(address(t.streamer));
        if (t.treasury != address(0)) {
            r.setTreasury(t.treasury);
            r.setNudgeSplit(t.nudgeSplit);
        }
        r.setMetadata(s.oldRatchetV2.name(), s.oldRatchetV2.image(), s.oldRatchetV2.description());
    }

    // ---------------------------------------------------------------- 4. swap

    function swap(Inputs memory t, RatchetTreasurySplit r) internal {
        t.nftMinter.replaceDispatcher(RATCHET_V2_INDEX, address(r));
    }

    // ---------------------------------------------------------------- 5. end state

    function requireEndState(Inputs memory t, Snapshot memory s, RatchetTreasurySplit r) internal view {
        (address d, uint256 p, uint256 g, bool dis) = t.nftMinter.configs(RATCHET_V2_INDEX);
        require(d == address(r), "story-157: configs(11).dispatcher is not the splitter");
        require(p == s.price && g == s.growth && dis == s.disabled, "story-157: index 11 price/growth/disabled moved");
        require(t.nftMinter.dispatcherToIndex(address(r)) == RATCHET_V2_INDEX, "story-157: splitter dispatcherToIndex");
        require(t.nftMinter.dispatcherToIndex(address(s.oldRatchetV2)) == 0, "story-157: old Ratchet V2 still indexed");
        require(
            address(r.hook()).codehash == keccak256(type(DefaultDispatchHook).runtimeCode),
            "story-157: splitter hook is not DefaultDispatchHook"
        );
        require(r.owner() == t.owner, "story-157: splitter owner");
        require(r.primeToken() == t.usdc, "story-157: splitter prime is not USDC");
        require(r.recipient() == t.lockableMinter, "story-157: splitter recipient is not the lockable minter");
        require(r.nudgeStreamer() == address(t.streamer), "story-157: splitter streamer is not NudgeStreamerV2");
        require(r.treasury() == t.treasury, "story-157: splitter treasury");
        require(r.nudgeSplit() == t.nudgeSplit, "story-157: splitter nudgeSplit");
        require(r.treasury() != r.owner(), "story-157: treasury is the owner");
        require(!r.paused(), "story-157: splitter is paused");
        require(t.gate.acceptedIndex(RATCHET_V2_INDEX), "story-157: StepLockGate no longer accepts index 11");
        require(_usdcBalance(t.usdc, address(s.oldRatchetV2)) == 0, "story-157: old Ratchet V2 holds USDC");
        uint256[4] memory v1 = [uint256(1), 2, 3, 7];
        for (uint256 i; i < 4; ++i) {
            (,,, bool off) = t.nftMinter.configs(v1[i]);
            require(off, "story-157: a V1 index (1/2/3/7) is mintable");
        }
    }

    function _usdcBalance(address token, address who) private view returns (uint256 b) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSignature("balanceOf(address)", who));
        require(ok && ret.length >= 32, "story-157: balanceOf failed");
        b = abi.decode(ret, (uint256));
    }
}
