// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {SwapRatchetV2TreasurySplitMainnet} from "../script/SwapRatchetV2TreasurySplitMainnet.s.sol";
import {VerifyRatchetV2TreasurySplitMainnet} from "../script/VerifyRatchetV2TreasurySplitMainnet.s.sol";
import {ProtocolNftV2Harness} from "./ProtocolNftV2.fork.t.sol";
import {ForkBook} from "./helpers/ForkBook.sol";
import {MockTreasurySafe} from "../src/mocks/MockTreasurySafe.sol";

/// @dev The swap with its I/O seams pinned: config, book, preview/broadcast, adoption, OWNER's ETH read from the fork,
///      and the protocol-nft-v2 cutover preview run through story 156's own harness (scratch progress, no file I/O).
///      Story 158: the default book is the real one with 156's and 157's keys forced back to zero.
contract RatchetSplitSwapHarness is SwapRatchetV2TreasurySplitMainnet {
    address internal cfgTreasury;
    uint256 internal cfgSplit = 100;
    string internal bookOverride;
    bool internal preview = true;
    bool internal withCutover;
    address internal adopt;
    address internal sender;
    bool internal creditOwnerAfterTx;

    function setConfig(address t, uint256 split) external {
        (cfgTreasury, cfgSplit) = (t, split);
    }

    function setBook(string memory b) external {
        bookOverride = b;
    }

    function setWithCutover(bool w) external {
        withCutover = w;
    }

    function setAdopt(address a) external {
        adopt = a;
    }

    function setBroadcastAs(address s) external {
        preview = false;
        sender = s;
    }

    function setCreditOwnerAfterTx(bool c) external {
        creditOwnerAfterTx = c;
    }

    function _splitConfig() internal view override returns (SplitConfig memory c) {
        c = SplitConfig({treasury: cfgTreasury, nudgeSplit: cfgSplit});
    }

    function _book() internal view override returns (string memory) {
        if (bytes(bookOverride).length > 0) return bookOverride;
        return ForkBook.beforeProtocolNftV2(super._book());
    }

    function _previewModeFromEnv() internal view override returns (bool) {
        return preview;
    }

    function _previewWithCutoverFromEnv() internal view override returns (bool) {
        return withCutover;
    }

    function _adoptFromEnv() internal view override returns (address) {
        return adopt;
    }

    function _sender() internal view override returns (address) {
        return sender;
    }

    function _ownerEthOnChain() internal view override returns (uint256) {
        return OWNER.balance;
    }

    function _runCutoverPreview() internal override {
        ProtocolNftV2Harness h = new ProtocolNftV2Harness();
        h.setProgressPath("server/deployments/progress.ratchet-treasury-split.forktest-absent.json");
        h.run();
    }

    /// @dev Fault injection: credit 1 wei to OWNER after a tx, to prove the per-tx invariant fires.
    function _stopTx() internal override {
        super._stopTx();
        if (creditOwnerAfterTx) vm.deal(OWNER, OWNER.balance + 1);
    }
}

contract VerifyRatchetSplitHarness is VerifyRatchetV2TreasurySplitMainnet {
    address internal cfgTreasury;
    uint256 internal cfgSplit = 100;
    string internal bookOverride;

    function setConfig(address t, uint256 split) external {
        (cfgTreasury, cfgSplit) = (t, split);
    }

    function setBook(string memory b) external {
        bookOverride = b;
    }

    function _splitConfig() internal view override returns (SplitConfig memory c) {
        c = SplitConfig({treasury: cfgTreasury, nudgeSplit: cfgSplit});
    }

    function _book() internal view override returns (string memory) {
        if (bytes(bookOverride).length > 0) return bookOverride;
        return ForkBook.beforeProtocolNftV2(super._book());
    }
}

interface IRFNFTMinter {
    function configs(uint256)
        external
        view
        returns (address dispatcher, uint256 price, uint256 growthBasisPoints, bool disabled);
    function nextIndex() external view returns (uint256);
    function dispatcherToIndex(address) external view returns (uint256);
    function balanceOf(address, uint256) external view returns (uint256);
    function mint(uint256 index, address recipient) external returns (bool);
    function replaceDispatcher(uint256 index, address newDispatcher) external;
}

interface IRFStreamer {
    function streams(address batchMinter, address token)
        external
        view
        returns (uint256 duration, uint256 buffer, uint256 rewardPerSecond, uint256 lastUpdate);
}

interface IRFGate {
    function acceptedIndex(uint256) external view returns (bool);
}

/**
 * @title RatchetV2TreasurySplitForkTest  (phStaging2:157)
 * @notice Mainnet fork (skipped without RPC_MAINNET) at block 26,663,926, the state story 156 read: index 11 does not
 *         exist yet, so every swap scenario first needs the protocol-nft-v2 cutover. Both orders are covered:
 *           (a) index 11 already live: story 156's cutover preview runs first as its own step (book patched with the
 *               fork-local addresses, as its patcher would), then the swap runs standalone;
 *           (b) not yet live: the swap itself runs the cutover preview first (RATCHET_SPLIT_PREVIEW_WITH_CUTOVER).
 *         Then mints as a throwaway buyer (never OWNER) and checks the split, and OWNER's balances throughout.
 */
contract RatchetV2TreasurySplitForkTest is Test {
    uint256 constant FORK_BLOCK = 26_663_926;

    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605;
    address constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F;
    address constant GATE = 0x469D20a316bE3Ff01EE01b590211392B07fd98fB;
    address constant LOCKABLE = 0x67Ea62610B035EdfA767a7d55a99432A48D6E50f;
    address constant STREAMER = 0xF54fD70F4767d675FB7dBb932132465db23213bc;
    string constant MISSING_PROGRESS = "server/deployments/progress.ratchet-treasury-split.forktest-absent.json";

    ProtocolNftV2Harness cutover;
    RatchetSplitSwapHarness s;
    address treasury;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        treasury = address(new MockTreasurySafe(makeAddr("treasurySigner")));
        cutover = new ProtocolNftV2Harness();
        cutover.setProgressPath(MISSING_PROGRESS);
        s = new RatchetSplitSwapHarness();
    }

    // ------------------------------------------------------------------ helpers

    /// @dev The book after story 156's patcher ran (and, optionally, after this story's patcher).
    function _bookAfterCutover(address splitter) internal view returns (string memory book) {
        book = ForkBook.beforeProtocolNftV2(ForkBook.real());
        book = ForkBook.force(book, "UniboostEYEV2", cutover.v2At(0));
        book = ForkBook.force(book, "UniboostSCXV2", cutover.v2At(1));
        book = ForkBook.force(book, "UniboostFLXV2", cutover.v2At(2));
        book = ForkBook.force(book, "UniboostRatchetV2", address(cutover.ratchetV2()));
        book = ForkBook.force(book, "RatchetV2BatchNFTMinter", address(cutover.ratchetV2BatchMinter()));
        if (splitter != address(0)) book = ForkBook.force(book, "RatchetTreasurySplit", splitter);
    }

    /// @dev Case (a): the protocol-nft-v2 cutover is live and patched before the swap runs.
    function _cutoverLive() internal {
        cutover.run();
        s.setBook(_bookAfterCutover(address(0)));
    }

    function _ownerState() internal view returns (uint256[16] memory b) {
        b[0] = IERC20(USDC).balanceOf(OWNER);
        b[1] = IERC20(WBTC).balanceOf(OWNER);
        b[2] = OWNER.balance;
        b[3] = IERC20(PHUSD).balanceOf(OWNER);
        for (uint256 id; id <= 11; id++) {
            b[4 + id] = IRFNFTMinter(NFT_MINTER).balanceOf(OWNER, id);
        }
    }

    function _assertOwnerUnchanged(uint256[16] memory before) internal view {
        uint256[16] memory a = _ownerState();
        assertEq(a[0], before[0], "OWNER USDC unchanged");
        assertEq(a[1], before[1], "OWNER WBTC unchanged");
        assertLe(a[2], before[2], "OWNER ETH not increased");
        assertEq(a[3], before[3], "OWNER phUSD unchanged");
        for (uint256 i = 4; i < 16; i++) {
            assertEq(a[i], before[i], "OWNER NFT balance unchanged");
        }
    }

    function _streamSide() internal view returns (uint256) {
        return IERC20(USDC).balanceOf(STREAMER) + IERC20(USDC).balanceOf(LOCKABLE);
    }

    function _mintAs(address buyer, uint256 index) internal returns (uint256 price) {
        (, price,,) = IRFNFTMinter(NFT_MINTER).configs(index);
        deal(USDC, buyer, IERC20(USDC).balanceOf(buyer) + price);
        vm.startPrank(buyer);
        IERC20(USDC).approve(NFT_MINTER, price);
        IRFNFTMinter(NFT_MINTER).mint(index, buyer);
        vm.stopPrank();
    }

    function _verifier(address splitter, address t, uint256 split) internal returns (VerifyRatchetSplitHarness v) {
        v = new VerifyRatchetSplitHarness();
        v.setConfig(t, split);
        v.setBook(_bookAfterCutover(splitter));
    }

    // ------------------------------------------------------------------ source guard

    /// @notice The swap never re-registers a stream, swaps a hook, rescues or transfers funds, touches PauserV2,
    ///         toggles the gate or registers / disables an index; replaceDispatcher is the last step.
    function test_source_noForbiddenCalls() public view {
        string memory src = vm.readFile("script/SwapRatchetV2TreasurySplitMainnet.s.sol");
        string[13] memory banned = [
            "registerStream(",
            "setHook(",
            "rescueERC20(",
            "safeTransfer(",
            ".transfer(",
            "transferFrom(",
            "registerDispatcher(",
            "setDispatcherDisabled(",
            "setAcceptedIndex(",
            "setPauser(",
            ".unregister(",
            ".enable()",
            ".disable()"
        ];
        for (uint256 i; i < banned.length; i++) {
            assertEq(vm.indexOf(src, banned[i]), type(uint256).max, banned[i]);
        }
        uint256 s1 = vm.indexOf(src, "_step1_deploy();");
        uint256 s2 = vm.indexOf(src, "_step2_wire();");
        uint256 s3 = vm.indexOf(src, "_step3_treasury(c);");
        uint256 s4 = vm.indexOf(src, "_step4_metadata();");
        uint256 s5 = vm.indexOf(src, "_step5_replace();");
        assertTrue(s1 < s2 && s2 < s3 && s3 < s4 && s4 < s5, "step order 1 < 2 < 3 < 4 < 5 (replace last)");
        // Exactly one replaceDispatcher call site, and it targets index 11 with the splitter.
        string memory call = "IRTSNFTMinter(NFT_MINTER).replaceDispatcher(";
        uint256 at = vm.indexOf(src, call);
        assertTrue(at != type(uint256).max, "replaceDispatcher call present");
        assertEq(vm.indexOf(_after(src, at + 1), call), type(uint256).max, "a single replaceDispatcher call site");
        assertEq(
            vm.indexOf(src, string.concat(call, "RATCHET_V2_INDEX, address(splitter))")), at, "it targets index 11"
        );
    }

    function _after(string memory src, uint256 from) internal pure returns (string memory) {
        bytes memory b = bytes(src);
        bytes memory out = new bytes(b.length - from);
        for (uint256 i; i < out.length; i++) {
            out[i] = b[from + i];
        }
        return string(out);
    }

    // ------------------------------------------------------------------ index 11 not live

    function test_fork_notLive_previewSkipsCleanly() public {
        assertEq(IRFNFTMinter(NFT_MINTER).nextIndex(), 8, "fork block predates protocol-nft-v2");
        s.setConfig(treasury, 25);
        s.run();
        assertTrue(s.skippedNotLive());
        assertEq(s.txCount(), 0);
        assertEq(address(s.splitter()), address(0));
    }

    function test_fork_notLive_broadcastRefuses() public {
        s.setConfig(treasury, 25);
        s.setBroadcastAs(OWNER);
        vm.expectRevert(bytes("index 11 (Ratchet V2) is not registered: broadcast the protocol-nft-v2 cutover first"));
        s.run();
    }

    // ------------------------------------------------------------------ (b) cutover preview first, then the swap

    function test_fork_b_previewWithCutover_swapsAndHoldsEndState() public {
        uint256[16] memory before = _ownerState();
        s.setConfig(treasury, 25);
        s.setWithCutover(true);
        s.run();
        assertTrue(s.ranCutoverPreview());
        assertFalse(s.skippedNotLive());
        (address d,,,) = IRFNFTMinter(NFT_MINTER).configs(11);
        assertEq(d, address(s.splitter()), "index 11 is the splitter");
        // deploy + setMinter + setRecipient + setNudgeStreamer + setTreasury + setNudgeSplit + replaceDispatcher.
        // Mainnet Ratchet V2 metadata is empty, so no setMetadata tx.
        assertEq(s.txCount(), 7, "tx count");
        assertEq(s.ownerInvariantChecks(), 7, "OWNER invariant after every tx");
        _assertOwnerUnchanged(before);
    }

    // ------------------------------------------------------------------ (a) cutover live, then the swap

    function test_fork_a_indexLive_swapEndState() public {
        _cutoverLive();
        address old = address(cutover.ratchetV2());
        (, uint256 p, uint256 g, bool dis) = IRFNFTMinter(NFT_MINTER).configs(11);
        uint256[16] memory before = _ownerState();
        s.setConfig(treasury, 25);
        s.run();
        RatchetTreasurySplit r = s.splitter();
        assertFalse(s.ranCutoverPreview());
        assertEq(s.oldRatchetV2(), old);
        (address d, uint256 p2, uint256 g2, bool dis2) = IRFNFTMinter(NFT_MINTER).configs(11);
        assertEq(d, address(r));
        assertEq(p2, p, "price unchanged");
        assertEq(g2, g, "growth unchanged");
        assertEq(dis2, dis, "disabled unchanged");
        assertEq(IRFNFTMinter(NFT_MINTER).dispatcherToIndex(old), 0, "old de-indexed");
        assertEq(IRFNFTMinter(NFT_MINTER).nextIndex(), 12);
        assertEq(r.treasury(), treasury);
        assertEq(r.nudgeSplit(), 25);
        assertEq(r.owner(), OWNER);
        assertEq(address(uint160(uint256(vm.load(address(r), bytes32(uint256(1)))))), NFT_MINTER, "minter slot");
        assertTrue(IRFGate(GATE).acceptedIndex(11), "gate still accepts 11");
        assertEq(s.txCount(), 7);
        _assertOwnerUnchanged(before);
    }

    function test_fork_a_mintSplits25PotAnd75Treasury() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.run();
        address r = address(s.splitter());
        uint256[16] memory before = _ownerState();
        address buyer = makeAddr("ratchetBuyer");
        uint256 supply = IERC20(PHUSD).totalSupply();
        uint256 side = _streamSide();
        uint256 price = _mintAs(buyer, 11);
        uint256 toTreasury = (price * 75) / 100;
        assertEq(IERC20(USDC).balanceOf(treasury), toTreasury, "75% to the treasury");
        assertEq(_streamSide() - side, price - toTreasury, "25% (+dust) to the stream buffer");
        assertEq(IERC20(USDC).balanceOf(r), 0, "splitter retains nothing");
        assertEq(IRFNFTMinter(NFT_MINTER).balanceOf(buyer, 11), 1);

        // Through RatchetV2BatchNFTMinter (index-based, carried over).
        BatchNFTMinter rbm = cutover.ratchetV2BatchMinter();
        deal(USDC, buyer, 100e6);
        side = _streamSide();
        uint256 t0 = IERC20(USDC).balanceOf(treasury);
        vm.startPrank(buyer);
        IERC20(USDC).approve(address(rbm), 100e6);
        uint256 paid = rbm.batchMint(2, buyer, 100e6, 0);
        vm.stopPrank();
        uint256 tGot = IERC20(USDC).balanceOf(treasury) - t0;
        assertEq(IRFNFTMinter(NFT_MINTER).balanceOf(buyer, 11), 3);
        assertEq(tGot + (_streamSide() - side), paid, "batch: everything to pot + treasury");
        assertApproxEqAbs(tGot, (paid * 75) / 100, 2, "batch: ~75% to the treasury");
        assertEq(IERC20(USDC).balanceOf(r), 0, "still nothing retained");
        assertEq(IERC20(PHUSD).totalSupply(), supply, "phUSD supply unchanged (no mint debt)");
        _assertOwnerUnchanged(before);
    }

    function test_fork_a_treasuryUnsetMode_thenTurnOn() public {
        _cutoverLive();
        s.setConfig(address(0), 100);
        s.run();
        RatchetTreasurySplit r = s.splitter();
        assertEq(s.txCount(), 5, "deploy + 3 wiring + replace; no treasury call");
        assertEq(r.treasury(), address(0));
        assertEq(r.nudgeSplit(), 100);
        address buyer = makeAddr("buyer");
        uint256 side = _streamSide();
        uint256 price = _mintAs(buyer, 11);
        assertEq(_streamSide() - side, price, "unset mode: 100% to the pot, as the stock Ratchet V2");

        // Later, the Safe exists: re-run in treasury mode adopting the booked splitter -> only the two treasury calls.
        RatchetSplitSwapHarness s2 = new RatchetSplitSwapHarness();
        s2.setBook(_bookAfterCutover(address(r)));
        s2.setConfig(treasury, 25);
        s2.run();
        assertEq(address(s2.splitter()), address(r), "adopted");
        assertEq(s2.txCount(), 2, "setTreasury + setNudgeSplit only");
        assertEq(r.treasury(), treasury);
        assertEq(r.nudgeSplit(), 25);
    }

    function test_fork_a_rerunIsIdempotent() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.run();
        RatchetSplitSwapHarness s2 = new RatchetSplitSwapHarness();
        s2.setBook(_bookAfterCutover(address(s.splitter())));
        s2.setConfig(treasury, 25);
        s2.run();
        assertEq(s2.txCount(), 0, "nothing to do");
    }

    function test_fork_a_resumeAfterDeployOnly_viaAdopt() public {
        _cutoverLive();
        // A partial broadcast: only the CREATE landed.
        vm.prank(OWNER);
        RatchetTreasurySplit partialSplit = new RatchetTreasurySplit(USDC, OWNER);
        s.setConfig(treasury, 25);
        s.setAdopt(address(partialSplit));
        s.run();
        assertEq(address(s.splitter()), address(partialSplit));
        assertEq(s.txCount(), 6, "everything but the CREATE");
        (address d,,,) = IRFNFTMinter(NFT_MINTER).configs(11);
        assertEq(d, address(partialSplit));
    }

    function test_fork_a_rollbackRestoresStockRatchet() public {
        _cutoverLive();
        address old = address(cutover.ratchetV2());
        s.setConfig(treasury, 25);
        s.run();
        vm.prank(OWNER);
        IRFNFTMinter(NFT_MINTER).replaceDispatcher(11, old);
        (address d,,,) = IRFNFTMinter(NFT_MINTER).configs(11);
        assertEq(d, old, "rolled back");
        uint256 side = _streamSide();
        uint256 price = _mintAs(makeAddr("buyer"), 11);
        assertEq(_streamSide() - side, price, "stock Ratchet V2 again: 100% to the pot");
        assertEq(IERC20(USDC).balanceOf(treasury), 0);
    }

    // ------------------------------------------------------------------ verifier

    function test_fork_verifier_passesAfterSwap() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.run();
        VerifyRatchetSplitHarness v = _verifier(address(s.splitter()), treasury, 25);
        v.run();
        assertEq(v.verifiedSplitter(), address(s.splitter()));
        // Before the patcher: the book key is zero and the verifier falls back to configs(11).
        VerifyRatchetSplitHarness v2 = _verifier(address(0), treasury, 25);
        v2.run();
    }

    function test_fork_verifier_failsBeforeSwap() public {
        _cutoverLive();
        VerifyRatchetSplitHarness v = _verifier(address(0), treasury, 25);
        vm.expectRevert(bytes("verify: index 11 is still the stock Ratchet V2 - the swap has not run"));
        v.run();
    }

    function test_fork_verifier_failsOnWrongSplit() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.run();
        VerifyRatchetSplitHarness v = _verifier(address(s.splitter()), treasury, 30);
        vm.expectRevert(bytes("end state: splitter nudgeSplit != configured"));
        v.run();
    }

    /// @notice Story 160: an unregistered (lockable, USDC) stream makes every mint at index 11 revert, so the verifier
    ///         must fail on it even when the splitter itself is wired as configured.
    function test_fork_verifier_failsOnUnregisteredStream() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.run();
        VerifyRatchetSplitHarness v = _verifier(address(s.splitter()), treasury, 25);
        v.run();
        vm.mockCall(STREAMER, abi.encodeCall(IRFStreamer.streams, (LOCKABLE, USDC)), abi.encode(uint256(0), 0, 0, 0));
        vm.expectRevert(bytes("preflight: (lockable, USDC) stream not registered on NudgeStreamerV2"));
        v.run();
    }

    // ------------------------------------------------------------------ config gate and safety rails

    function test_fork_config_refusesOwnerTreasury() public {
        _cutoverLive();
        s.setConfig(OWNER, 25);
        vm.expectRevert(bytes("config: RATCHET_SPLIT_TREASURY is the OWNER Ledger - never"));
        s.run();
    }

    function test_fork_config_refusesEoaTreasury() public {
        _cutoverLive();
        s.setConfig(makeAddr("someEOA"), 25);
        vm.expectRevert(
            bytes("config: RATCHET_SPLIT_TREASURY has no code - it must be the treasury Safe, never an EOA or exchange")
        );
        s.run();
    }

    function test_fork_config_refusesProtocolContractTreasury() public {
        _cutoverLive();
        s.setConfig(LOCKABLE, 25);
        vm.expectRevert(bytes("config: RATCHET_SPLIT_TREASURY is a protocol contract"));
        s.run();
    }

    function test_fork_config_refusesSplitAbove100() public {
        s.setConfig(treasury, 101);
        vm.expectRevert(bytes("config: RATCHET_SPLIT_NUDGE_SPLIT > 100"));
        s.run();
    }

    function test_fork_config_refusesUnsetTreasuryWithASplit() public {
        s.setConfig(address(0), 25);
        vm.expectRevert(bytes("config: treasury-unset mode requires RATCHET_SPLIT_NUDGE_SPLIT unset or 100"));
        s.run();
    }

    function test_fork_ownerInvariant_firesOnCredit() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.setCreditOwnerAfterTx(true);
        vm.expectPartialRevert(SwapRatchetV2TreasurySplitMainnet.OwnerBalanceChanged.selector);
        s.run();
    }

    function test_fork_broadcast_requiresOwnerSender() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        s.setBroadcastAs(makeAddr("notOwner"));
        vm.expectRevert(bytes("broadcast sender must be OWNER (--sender + Ledger)"));
        s.run();
    }

    function test_fork_adopt_refusesForeignOwner() public {
        _cutoverLive();
        RatchetTreasurySplit foreign = new RatchetTreasurySplit(USDC, makeAddr("attacker"));
        s.setConfig(treasury, 25);
        s.setAdopt(address(foreign));
        vm.expectRevert(bytes("adopt: RatchetTreasurySplit owner != OWNER"));
        s.run();
    }

    /// @dev Records the swap's gas; the script's SWAP_GAS_BUDGET must cover it with headroom.
    function test_fork_gasBudget() public {
        _cutoverLive();
        s.setConfig(treasury, 25);
        uint256 g0 = gasleft();
        s.run();
        uint256 used = g0 - gasleft();
        emit log_named_uint("swap gas incl. harness overhead", used);
        assertLt(used, 6_000_000, "SWAP_GAS_BUDGET (6M) covers the swap");
    }
}
