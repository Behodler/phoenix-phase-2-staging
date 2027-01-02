// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {Vm} from "@forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {DeployMainnetProtocolNftV2} from "../script/DeployMainnetProtocolNftV2.s.sol";
import {VerifyProtocolNftV2Mainnet} from "../script/VerifyProtocolNftV2Mainnet.s.sol";
import {ForkBook} from "./helpers/ForkBook.sol";
import {MockSafe} from "./helpers/MockSafe.sol";
import {MockTreasurySafe} from "../src/mocks/MockTreasurySafe.sol";
import {InvoicePaymentHelper} from "../src/periphery/InvoicePaymentHelper.sol";

/// @dev The cutover with its I/O seams pinned: preview (OWNER prank), a scratch progress file, OWNER's ETH read from
///      the fork (vm.rpc would read the live chain, not the fork block), and an optional book override. Story 158: the
///      default book is the real one with 156's and 157's keys forced back to zero, so the rehearsal keeps testing the
///      pre-broadcast path after the human broadcasts.
///
///      Story 159 adds the rehearsal mode: broadcast mode (nonce guard, progress writes) with OWNER pranked instead of a
///      signer. A real broadcast spends one OWNER nonce per tx, a prank only per CREATE, so the rehearsal advances the
///      nonce itself: the CREATE nonces and addresses it plans are the ones a real broadcast from this block would use.
///      OWNER's pending nonce is the fork's own unless a test sets it: the live value must never reach a pinned fork.
contract ProtocolNftV2Harness is DeployMainnetProtocolNftV2 {
    string internal progressPath;
    string internal bookOverride;
    bool internal preview = true;
    address internal sender;
    bool internal creditOwnerAfterTx;
    bool internal rehearsal;
    bool internal writeProgress;
    bool internal snapshotStops;
    uint256 internal nonceAtTxStart;
    uint256[] internal stopIds;
    bool internal pendingNonceSet;
    uint256 internal pendingNonce;
    bool internal creditSafeAfterTx;
    uint256 internal resetSplitAfterTx;
    string[] internal listed;

    function setProgressPath(string memory p) external {
        progressPath = p;
    }

    function setBook(string memory b) external {
        bookOverride = b;
    }

    /// @dev Broadcast mode without a signer. `write` turns the progress-file writes on.
    function setRehearsal(bool write) external {
        preview = false;
        sender = OWNER;
        rehearsal = true;
        writeProgress = write;
    }

    /// @dev Snapshot the chain after every tx: `stops()[k]` is the state a broadcast stopped after k + 1 txs leaves.
    function setSnapshotStops() external {
        snapshotStops = true;
    }

    function stops() external view returns (uint256[] memory) {
        return stopIds;
    }

    function setPendingNonce(uint256 n) external {
        pendingNonceSet = true;
        pendingNonce = n;
    }

    function createNonce(string memory key) external view returns (uint256) {
        return createNonceOf[keccak256(bytes(key))];
    }

    function setBroadcastAs(address s) external {
        preview = false;
        sender = s;
    }

    function setCreditOwnerAfterTx(bool c) external {
        creditOwnerAfterTx = c;
    }

    function setCreditSafeAfterTx(bool c) external {
        creditSafeAfterTx = c;
    }

    /// @dev Put the splitter's split back to 100 right after the `n`th tx.
    function setResetSplitAfterTx(uint256 n) external {
        resetSplitAfterTx = n;
    }

    /// @dev The transactions a resume printed before sending them.
    function resumeList() external view returns (string[] memory) {
        return listed;
    }

    function isOurs(string memory key, address a) external view returns (bool) {
        return _isOurs(key, a);
    }

    function preflight() external {
        _preflight();
    }

    function requireTreasuryConfig(address treasury, uint256 nudgeSplit) external pure {
        _requireTreasuryConfig(treasury, nudgeSplit);
    }

    function _logResumeStep(string memory step) internal override {
        listed.push(step);
        super._logResumeStep(step);
    }

    function _progressFile() internal view override returns (string memory) {
        return progressPath;
    }

    function _book() internal view override returns (string memory) {
        if (bytes(bookOverride).length > 0) return bookOverride;
        return ForkBook.beforeProtocolNftV2(super._book());
    }

    function _previewModeFromEnv() internal view override returns (bool) {
        return preview;
    }

    function _sender() internal view override returns (address) {
        return sender;
    }

    function _ownerEthOnChain() internal view override returns (uint256) {
        return OWNER.balance;
    }

    function _progressWriteEnabledFromEnv() internal view override returns (bool) {
        return writeProgress;
    }

    function _ownerPendingNonce() internal view override returns (uint256) {
        return pendingNonceSet ? pendingNonce : vm.getNonce(OWNER);
    }

    function _gasPriceFromEnv() internal view override returns (uint256) {
        return rehearsal ? block.basefee * 2 : super._gasPriceFromEnv();
    }

    function _startTx() internal override {
        if (!rehearsal) return super._startTx();
        nonceAtTxStart = vm.getNonce(OWNER);
        vm.startPrank(OWNER);
    }

    /// @dev Fault injection: credit 1 wei to OWNER after a tx, to prove the per-tx invariant fires.
    function _stopTx() internal override {
        if (rehearsal) {
            vm.stopPrank();
            vm.setNonce(OWNER, uint64(nonceAtTxStart + 1));
        } else {
            super._stopTx();
        }
        if (snapshotStops) stopIds.push(vm.snapshotState());
        if (creditOwnerAfterTx) vm.deal(OWNER, OWNER.balance + 1);
        if (creditSafeAfterTx) {
            vm.mockCall(USDC, abi.encodeCall(IERC20.balanceOf, (TREASURY_SAFE)), abi.encode(safeUsdcBefore + 1));
        }
        if (txCount == resetSplitAfterTx) {
            vm.prank(OWNER);
            ratchetSplitter.setNudgeSplit(100);
        }
    }
}

contract VerifyProtocolNftV2Harness is VerifyProtocolNftV2Mainnet {
    string internal bookOverride;
    string internal progressPath;

    function setBook(string memory b) external {
        bookOverride = b;
    }

    function setProgressPath(string memory p) external {
        progressPath = p;
    }

    function _book() internal view override returns (string memory) {
        if (bytes(bookOverride).length > 0) return bookOverride;
        return ForkBook.beforeProtocolNftV2(super._book());
    }

    function _progressFile() internal view override returns (string memory) {
        return progressPath;
    }
}

interface IFNFTMinter {
    function configs(uint256)
        external
        view
        returns (address dispatcher, uint256 price, uint256 growthBasisPoints, bool disabled);
    function nextIndex() external view returns (uint256);
    function balanceOf(address, uint256) external view returns (uint256);
    function mint(uint256 index, address recipient) external returns (bool);
    function setDispatcherDisabled(uint256 index, bool disabled) external;
}

interface IFGate {
    function enabled() external view returns (bool);
    function acceptedIndex(uint256) external view returns (bool);
    function acceptedIndices() external view returns (uint256[] memory);
    function setAcceptedIndex(uint256 index, bool accepted) external;
}

interface IFRouter {
    function pages(bytes32 page) external view returns (address);
    function setPage(bytes32 page, address impl) external;
}

interface IFStreamer {
    function streams(address batchMinter, address token)
        external
        view
        returns (uint256 duration, uint256 buffer, uint256 rewardPerSecond, uint256 lastUpdate);
}

interface IFLockable {
    function isNudgeToken(address token) external view returns (bool);
}

interface IFBlacklist {
    function isBlacklisted(address account) external view returns (bool);
    function blacklister() external view returns (address);
    function blacklist(address account) external;
}

interface IFHook {
    function mintDebt() external view returns (uint256);
}

/**
 * @title ProtocolNftV2ForkTest  (phStaging2:156)
 * @notice Mainnet fork (skipped without RPC_MAINNET) at block 26,663,926, the state story 156 read. Runs the cutover in
 *         preview (OWNER prank), then the verifier against a book patched with the fork-local addresses, then mints as
 *         a throwaway buyer (never OWNER): V2 mints accrue no phUSD mint debt, V1 mints revert, Ratchet V2 (the
 *         RatchetTreasurySplit, story 161) retains nothing and sends 60% to the nudge stream and 40% to the treasury
 *         Safe. OWNER's balances are asserted unchanged throughout.
 *
 *         The real Safe was deployed at block 26,725,889, after the pin, so setUp etches a MockSafe at its address.
 *         `test_fork_realSafe_passesPreflight` runs the preflight at a later pin against the real one.
 */
contract ProtocolNftV2ForkTest is Test {
    uint256 constant FORK_BLOCK = 26_663_926;
    uint256 constant FORK_BLOCK_REAL_SAFE = 26_756_786;
    uint256 constant TXS = 43;

    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605;
    address constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F;
    address constant EYE = 0x9cd4E3EB3B519C925a0000239990E27F9019f3B3;
    address constant SCX = 0x665919d494b4294C643e4f3FA96EaC729b943585;
    address constant FLX = 0xBda3314052Ae46b912F22B6202F2c66641eEd183;
    address constant GATE = 0x469D20a316bE3Ff01EE01b590211392B07fd98fB;
    address constant LOCKABLE = 0x67Ea62610B035EdfA767a7d55a99432A48D6E50f;
    address constant STREAMER = 0xF54fD70F4767d675FB7dBb932132465db23213bc;
    address constant SAFE = 0xB6B021c0df82Fb07E33bc58E2f844B04D1cB478D;
    address constant MPV2 = 0x6a9E95F8ceA268584a3571BAA98241323DE38fbE;
    address constant EYE_BM = 0xbbE6c8D4b31E1507376B7c34b4a82C48158F2811;
    address constant VIEW_ROUTER = 0xC17Ce1cE5ebB43fc0cfda9Fe8BbC849c0894631a;
    address constant OLD_VIEW = 0x9b3ec09C14ec49FE2AC0981cDf43f3a2f69f8FB7;
    string constant PROGRESS_SCRATCH = "server/deployments/progress.protocol-nft-v2.forktest.json";
    string constant PROGRESS_SCRATCH_RESUME = "server/deployments/progress.protocol-nft-v2.forktest-resume.json";
    string constant MISSING_PROGRESS = "server/deployments/progress.protocol-nft-v2.forktest-absent.json";

    ProtocolNftV2Harness s;
    address[3] v1;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        vm.etch(SAFE, type(MockSafe).runtimeCode);
        MockSafe(SAFE).setThreshold(2);
        v1 = [EYE, SCX, FLX];
        s = new ProtocolNftV2Harness();
        s.setProgressPath(MISSING_PROGRESS);
    }

    // ------------------------------------------------------------------ helpers

    function _patchedBook() internal view returns (string memory book) {
        book = ForkBook.beforeProtocolNftV2(ForkBook.real());
        book = ForkBook.force(book, "UniboostEYEV2", s.v2At(0));
        book = ForkBook.force(book, "UniboostSCXV2", s.v2At(1));
        book = ForkBook.force(book, "UniboostFLXV2", s.v2At(2));
        book = ForkBook.force(book, "RatchetTreasurySplit", address(s.ratchetSplitter()));
        book = ForkBook.force(book, "RatchetV2BatchNFTMinter", address(s.ratchetV2BatchMinter()));
    }

    function _verifier() internal returns (VerifyProtocolNftV2Harness v) {
        v = new VerifyProtocolNftV2Harness();
        v.setProgressPath(MISSING_PROGRESS);
        v.setBook(_patchedBook());
    }

    function _ownerState() internal view returns (uint256[16] memory b) {
        b[0] = IERC20(USDC).balanceOf(OWNER);
        b[1] = IERC20(WBTC).balanceOf(OWNER);
        b[2] = OWNER.balance;
        b[3] = IERC20(PHUSD).balanceOf(OWNER);
        for (uint256 id; id <= 11; id++) {
            b[4 + id] = IFNFTMinter(NFT_MINTER).balanceOf(OWNER, id);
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
        (, price,,) = IFNFTMinter(NFT_MINTER).configs(index);
        deal(USDC, buyer, IERC20(USDC).balanceOf(buyer) + price);
        vm.startPrank(buyer);
        IERC20(USDC).approve(NFT_MINTER, price);
        IFNFTMinter(NFT_MINTER).mint(index, buyer);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ source guard

    /// @notice The cutover never re-registers a stream, swaps a hook, touches PauserV2, toggles the gate, or moves
    ///         funds to OWNER.
    function test_source_noForbiddenCalls() public view {
        string memory src = vm.readFile("script/DeployMainnetProtocolNftV2.s.sol");
        string[12] memory banned = [
            "registerStream(",
            "setHook(",
            ".enable()",
            ".disable()",
            "rescueERC20(",
            "rescueFromStream(",
            ".register(",
            ".unregister(",
            "setPauser(",
            ".transfer(",
            "safeTransfer(",
            "setDiscountPercent("
        ];
        for (uint256 i; i < banned.length; i++) {
            assertEq(vm.indexOf(src, banned[i]), type(uint256).max, banned[i]);
        }
        // The only PauserV2 use is the read-only isRegistered view.
        assertEq(vm.indexOf(src, "IPNV2PauserV2(PAUSER_V2).pause"), type(uint256).max, "no PauserV2.pause");
        // Step 8 (disable V1) runs last among the steps.
        uint256 s8 = vm.indexOf(src, "_step8_disableV1();");
        uint256 s7 = vm.indexOf(src, "_step7_mintPageView();");
        uint256 s6 = vm.indexOf(src, "_step6_batchMinters();");
        uint256 s5 = vm.indexOf(src, "_step5_acceptOnGate();");
        uint256 s4 = vm.indexOf(src, "_step4_register();");
        assertTrue(s4 < s5 && s5 < s6 && s6 < s7 && s7 < s8, "step order 4 < 5 < 6 < 7 < 8");
    }

    // ------------------------------------------------------------------ preconditions

    function test_fork_preconditions_matchStory() public view {
        IFNFTMinter nft = IFNFTMinter(NFT_MINTER);
        assertEq(nft.nextIndex(), 8);
        for (uint256 i; i < 3; i++) {
            (address d,, uint256 g, bool dis) = nft.configs(i + 1);
            assertEq(d, v1[i]);
            assertEq(g, 2);
            assertFalse(dis);
            // The ATokenDispatcherV2 `_minter` slot the script reads (no getter): slot 1.
            assertEq(address(uint160(uint256(vm.load(v1[i], bytes32(uint256(1)))))), NFT_MINTER, "minter slot 1");
        }
        (,,, bool d6) = nft.configs(6);
        (,,, bool d7) = nft.configs(7);
        assertTrue(d6 && d7);
        assertTrue(IFGate(GATE).enabled());
        assertEq(IFGate(GATE).acceptedIndices().length, 3);
        assertEq(BatchNFTMinter(EYE_BM).dispatcherIndex(), 1);
    }

    // ------------------------------------------------------------------ cutover

    function test_fork_cutover_fullOrder_endState_ownerUntouched() public {
        uint256[16] memory before = _ownerState();
        uint256 safeBefore = IERC20(USDC).balanceOf(SAFE);
        s.run();
        // 3 Uniboost CREATEs + 3 x (setMinter, setRecipient, setNudgeStreamer, setDonationSplit) = 15; the splitter CREATE
        // + setMinter, setRecipient, setNudgeStreamer, setTreasury, setNudgeSplit = 6; 3 pooler auths;
        // 4 registrations; 4 gate acceptances; 3 batch-minter repoints + CREATE + setTokenMinter + setDispatcherIndex;
        // view CREATE + setPage; 3 disables = 43. No setMetadata (V1 metadata is empty on mainnet).
        assertEq(s.txCount(), TXS, "43 transactions");
        assertEq(s.deployedThisRun(), 6, "6 CREATEs");
        assertEq(s.ownerInvariantChecks(), TXS, "OWNER invariant after every tx");

        IFNFTMinter nft = IFNFTMinter(NFT_MINTER);
        assertEq(nft.nextIndex(), 12);
        for (uint256 i; i < 3; i++) {
            (address d, uint256 p, uint256 g, bool dis) = nft.configs(8 + i);
            assertEq(d, s.v2At(i));
            (, uint256 p1,,) = nft.configs(1 + i);
            assertEq(p, p1, "V2 start price == V1 live price (D2)");
            assertEq(g, 2);
            assertFalse(dis);
            (,,, bool v1dis) = nft.configs(1 + i);
            assertTrue(v1dis, "V1 disabled");
            assertEq(Uniboost(s.v2At(i)).donationSplit(), 50);
            assertEq(Uniboost(s.v2At(i)).poolerAuthVersion(MPV2), 1);
            assertEq(address(uint160(uint256(vm.load(s.v2At(i), bytes32(uint256(1)))))), NFT_MINTER, "V2 minter set");
        }
        (address r, uint256 rp, uint256 rg,) = nft.configs(11);
        assertEq(r, address(s.ratchetSplitter()));
        (, uint256 p1_,,) = nft.configs(1);
        assertEq(rp, p1_, "Ratchet V2 at the lowest V1 price (EYE at this block)");
        assertEq(rg, 1);
        RatchetTreasurySplit split = s.ratchetSplitter();
        assertEq(split.owner(), OWNER);
        assertEq(split.primeToken(), USDC);
        assertEq(split.recipient(), LOCKABLE);
        assertEq(split.nudgeStreamer(), STREAMER);
        assertEq(split.treasury(), SAFE, "the pinned treasury Safe");
        assertEq(split.nudgeSplit(), 60, "60% to the pot");
        assertEq(address(uint160(uint256(vm.load(address(split), bytes32(uint256(1)))))), NFT_MINTER, "splitter minter");
        assertEq(IERC20(USDC).balanceOf(SAFE), safeBefore, "the cutover moves no USDC to the Safe");
        assertTrue(IFGate(GATE).enabled());
        assertEq(IFGate(GATE).acceptedIndices().length, 7);
        assertEq(BatchNFTMinter(EYE_BM).dispatcherIndex(), 8);
        assertEq(s.ratchetV2BatchMinter().dispatcherIndex(), 11);
        assertTrue(address(s.mintPageView()) != OLD_VIEW);
        _assertOwnerUnchanged(before);
    }

    /// @dev Ordering via logs: every V1 disable comes after every registration, gate acceptance, batch-minter repoint
    ///      and the view route (no window without a mintable protocol token).
    function test_fork_cutover_disableV1IsLast() public {
        vm.recordLogs();
        s.run();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 disabledT = keccak256("DispatcherDisabledChanged(uint256,bool)");
        bytes32 registeredT = keccak256("DispatcherRegistered(uint256,address,uint256,uint256)");
        bytes32 acceptedT = keccak256("AcceptedIndexSet(uint256,bool)");
        bytes32 bmIndexT = keccak256("DispatcherIndexSet(uint256)");
        bytes32 pageT = keccak256("PageRegistered(bytes32,address)");
        uint256 firstDisable = type(uint256).max;
        uint256 lastOther;
        uint256 disables;
        uint256 others;
        for (uint256 j; j < logs.length; j++) {
            bytes32 t = logs[j].topics[0];
            if (t == disabledT) {
                disables++;
                if (j < firstDisable) firstDisable = j;
            } else if (t == registeredT || t == acceptedT || t == bmIndexT || t == pageT) {
                others++;
                lastOther = j;
            }
        }
        assertEq(disables, 3, "three V1 disables");
        assertEq(others, 4 + 4 + 4 + 1, "registrations, acceptances, batch-minter indices, page");
        assertGt(firstDisable, lastOther, "V1 disabled only after everything else");
    }

    function test_fork_verifier_passesAfterCutover_withPatchedBook() public {
        s.run();
        VerifyProtocolNftV2Harness v = _verifier();
        v.run();
        assertEq(v.verifiedRatchetSplitter(), address(s.ratchetSplitter()));
        assertEq(v.verifiedMintPageView(), address(s.mintPageView()));
    }

    function test_fork_verifier_failsBeforeCutover() public {
        VerifyProtocolNftV2Harness v = new VerifyProtocolNftV2Harness();
        v.setProgressPath(MISSING_PROGRESS);
        vm.expectRevert(bytes("verify: UniboostEYEV2 is neither in the book nor in progress"));
        v.run();
    }

    /// @dev D11 guard 2: re-enabling a V1 index after the cutover is caught by the verifier.
    function test_fork_verifier_failsIfV1ReEnabled() public {
        s.run();
        vm.prank(OWNER);
        IFNFTMinter(NFT_MINTER).setDispatcherDisabled(2, false);
        VerifyProtocolNftV2Harness v = _verifier();
        vm.expectRevert(bytes("end state: index 2 (SCX V1) still mintable (D11 guard 2)"));
        v.run();
    }

    /// @dev D11 guard 1: a mint-debt hook swapped onto a V2 Uniboost is caught by the verifier.
    function test_fork_verifier_failsIfV2HookSwapped() public {
        s.run();
        address v1Hook = address(Uniboost(EYE).hook());
        address eyeV2 = s.v2At(0); // read BEFORE the prank (an external call would consume it)
        vm.prank(OWNER);
        (bool ok,) = eyeV2.call(abi.encodeWithSignature("setHook(address)", v1Hook));
        assertTrue(ok);
        VerifyProtocolNftV2Harness v = _verifier();
        vm.expectRevert(bytes("end state: UniboostEYEV2 hook is not DefaultDispatchHook (D11 guard 1)"));
        v.run();
    }

    // ------------------------------------------------------------------ minting after the cutover

    /// @dev V2 mints (direct + via the repointed Eye batch minter) accrue NO phUSD mint debt: phUSD supply and every
    ///      V1 hook's mintDebt are unchanged; half the price is retained for pooling, half goes to the stream.
    function test_fork_v2Mint_noMintDebt_halfToStream() public {
        s.run();
        address buyer = makeAddr("v2Buyer");
        uint256 supply = IERC20(PHUSD).totalSupply();
        uint256[3] memory debt;
        for (uint256 i; i < 3; i++) {
            debt[i] = IFHook(address(Uniboost(v1[i]).hook())).mintDebt();
        }
        for (uint256 i; i < 3; i++) {
            address u = s.v2At(i);
            uint256 held = IERC20(USDC).balanceOf(u);
            uint256 side = _streamSide();
            uint256 price = _mintAs(buyer, 8 + i);
            assertEq(IFNFTMinter(NFT_MINTER).balanceOf(buyer, 8 + i), 1);
            uint256 donated = price * 50 / 100;
            assertEq(IERC20(USDC).balanceOf(u) - held, price - donated, "V2 retains half for pooling");
            assertEq(_streamSide() - side, donated, "half to the nudge stream");
        }
        // Batch mint through the repointed Eye batch minter (index 8).
        deal(USDC, buyer, 100e6);
        vm.startPrank(buyer);
        IERC20(USDC).approve(EYE_BM, 100e6);
        BatchNFTMinter(EYE_BM).batchMint(3, buyer, 100e6, 0);
        vm.stopPrank();
        assertEq(IFNFTMinter(NFT_MINTER).balanceOf(buyer, 8), 4, "3 more EYE V2 via the batch minter");

        assertEq(IERC20(PHUSD).totalSupply(), supply, "phUSD supply unchanged");
        for (uint256 i; i < 3; i++) {
            assertEq(IFHook(address(Uniboost(v1[i]).hook())).mintDebt(), debt[i], "V1 hook debt unchanged");
        }
    }

    function test_fork_v1Mint_revertsAfterCutover() public {
        s.run();
        address buyer = makeAddr("v1Buyer");
        for (uint256 i = 1; i <= 3; i++) {
            (, uint256 price,,) = IFNFTMinter(NFT_MINTER).configs(i);
            deal(USDC, buyer, price);
            vm.startPrank(buyer);
            IERC20(USDC).approve(NFT_MINTER, price);
            vm.expectRevert(bytes("NFTMinterV2: dispatcher is disabled"));
            IFNFTMinter(NFT_MINTER).mint(i, buyer);
            vm.stopPrank();
        }
    }

    /// @dev The treasury share of one mint: 40% of the price, floored.
    function _treasuryShare(uint256 price) internal pure returns (uint256) {
        return (price * 40) / 100;
    }

    /// @dev Ratchet V2 retains nothing: 40% of each price (floored per mint) to the Safe, the rest to the stream. A batch's
    ///      treasury share is the sum of the per-mint floors, not the floor of the total.
    function test_fork_ratchetV2Mint_splits60Pot40Treasury_directAndBatch() public {
        s.run();
        uint256[16] memory before = _ownerState();
        address buyer = makeAddr("ratchetBuyer");
        address r = address(s.ratchetSplitter());
        uint256 supply = IERC20(PHUSD).totalSupply();
        uint256 side = _streamSide();
        uint256 safe = IERC20(USDC).balanceOf(SAFE);
        uint256 price = _mintAs(buyer, 11);
        assertEq(IERC20(USDC).balanceOf(SAFE) - safe, _treasuryShare(price), "40% (floored) to the Safe");
        assertEq(_streamSide() - side, price - _treasuryShare(price), "60% and the dust to the stream");
        assertEq(IERC20(USDC).balanceOf(r), 0, "the splitter retains nothing");

        // Five mints, each 1 bp dearer than the last.
        uint256 paidExpected;
        uint256 treasuryExpected;
        (, uint256 p,,) = IFNFTMinter(NFT_MINTER).configs(11);
        for (uint256 i; i < 5; i++) {
            paidExpected += p;
            treasuryExpected += _treasuryShare(p);
            p += p / 10_000;
        }
        assertLt(treasuryExpected, _treasuryShare(paidExpected), "this batch tells the two roundings apart");
        BatchNFTMinter rbm = s.ratchetV2BatchMinter();
        deal(USDC, buyer, 100e6);
        side = _streamSide();
        safe = IERC20(USDC).balanceOf(SAFE);
        vm.startPrank(buyer);
        IERC20(USDC).approve(address(rbm), 100e6);
        uint256 paid = rbm.batchMint(5, buyer, 100e6, 0);
        vm.stopPrank();
        assertEq(IFNFTMinter(NFT_MINTER).balanceOf(buyer, 11), 6);
        assertEq(paid, paidExpected, "batch price");
        assertEq(IERC20(USDC).balanceOf(SAFE) - safe, treasuryExpected, "batch: the sum of per-mint floors to the Safe");
        assertEq(_streamSide() - side, paid - treasuryExpected, "batch: everything else to the stream");
        assertEq(IERC20(USDC).balanceOf(r), 0, "still nothing retained");
        assertEq(IERC20(PHUSD).totalSupply(), supply, "phUSD supply unchanged");
        _assertOwnerUnchanged(before);
    }

    /// @dev Both kill switches send 100% of the next mint to the pot.
    function _assertKillSwitch(bytes memory call_) internal {
        s.run();
        _ownerCalls(address(s.ratchetSplitter()), call_);
        uint256 side = _streamSide();
        uint256 safe = IERC20(USDC).balanceOf(SAFE);
        uint256 price = _mintAs(makeAddr("killSwitchBuyer"), 11);
        assertEq(_streamSide() - side, price, "100% to the pot");
        assertEq(IERC20(USDC).balanceOf(SAFE), safe, "nothing to the Safe");
    }

    function test_fork_killSwitch_split100_sendsNextMintToPot() public {
        _assertKillSwitch(abi.encodeCall(RatchetTreasurySplit.setNudgeSplit, (100)));
    }

    function test_fork_killSwitch_treasuryZero_sendsNextMintToPot() public {
        _assertKillSwitch(abi.encodeCall(RatchetTreasurySplit.setTreasury, (address(0))));
    }

    function _ownerCalls(address to, bytes memory data) internal {
        vm.prank(OWNER);
        (bool ok,) = to.call(data);
        assertTrue(ok, "OWNER call");
    }

    // ------------------------------------------------------------------ the splitter: config, preflight, verifier

    function test_fork_treasuryConfig_refusals() public {
        vm.expectRevert(bytes("config: TREASURY_SAFE is unset (zero)"));
        s.requireTreasuryConfig(address(0), 60);
        vm.expectRevert(bytes("config: TREASURY_SAFE is the OWNER Ledger - never"));
        s.requireTreasuryConfig(OWNER, 60);
        vm.expectRevert(bytes("config: RATCHET_V2_NUDGE_SPLIT must be in (0,100)"));
        s.requireTreasuryConfig(SAFE, 0);
        vm.expectRevert(bytes("config: RATCHET_V2_NUDGE_SPLIT must be in (0,100)"));
        s.requireTreasuryConfig(SAFE, 100);
        s.requireTreasuryConfig(SAFE, 60);
    }

    function test_fork_preflight_refusesTreasuryWithNoCode() public {
        vm.etch(SAFE, "");
        vm.expectRevert(bytes("preflight: TREASURY_SAFE has no code (not a deployed Safe)"));
        s.run();
    }

    function test_fork_preflight_refusesTreasuryThatIsNotASafe() public {
        vm.etch(SAFE, address(new MockTreasurySafe(makeAddr("signer"))).code);
        vm.expectRevert(bytes("preflight: TREASURY_SAFE does not answer getThreshold() (not a Safe)"));
        s.run();
    }

    function test_fork_preflight_refusesThresholdOne() public {
        MockSafe(SAFE).setThreshold(1);
        vm.expectRevert(bytes("preflight: TREASURY_SAFE threshold < 2 (one signer could empty it)"));
        s.run();
    }

    function test_fork_preflight_refusesOwnerAsSafeSigner() public {
        MockSafe(SAFE).setOwner(OWNER, true);
        vm.expectRevert(bytes("preflight: OWNER is a signer of TREASURY_SAFE"));
        s.run();
    }

    function test_fork_preflight_refusesBlacklistedSafe() public {
        vm.mockCall(USDC, abi.encodeCall(IFBlacklist.isBlacklisted, (SAFE)), abi.encode(true));
        vm.expectRevert(bytes("preflight: TREASURY_SAFE is blacklisted by USDC (every index-11 mint would revert)"));
        s.run();
    }

    /// @notice The whole preflight against the REAL Safe, at a block after it was deployed. Nothing is etched.
    function test_fork_realSafe_passesPreflight() public {
        vm.createSelectFork(vm.envString("RPC_MAINNET"), FORK_BLOCK_REAL_SAFE);
        ProtocolNftV2Harness h = new ProtocolNftV2Harness();
        h.setProgressPath(MISSING_PROGRESS);
        assertGt(SAFE.code.length, 0, "the real Safe");
        assertEq(MockSafe(SAFE).getThreshold(), 2, "2-of-3");
        h.preflight();
    }

    /// @dev Adopt `a` as the recorded splitter on a fresh chain.
    function _expectAdoptedSplitterRefused(string memory name, address a, string memory reason) internal {
        string memory path = _scratch(name);
        vm.writeFile(path, _progressWith(_plannedEntry("RatchetTreasurySplit", a, 1)));
        s.setProgressPath(path);
        vm.expectRevert(bytes(reason));
        s.run();
        vm.removeFile(path);
    }

    function test_fork_preflight_refusesAdoptedSplitterOfAnotherOwner() public {
        address a = address(new RatchetTreasurySplit(USDC, makeAddr("attacker")));
        _expectAdoptedSplitterRefused("foreign", a, "preflight: adopted RatchetTreasurySplit owner != OWNER");
    }

    function test_fork_preflight_refusesAdoptedSplitterWithAnotherPrime() public {
        address a = address(new RatchetTreasurySplit(WBTC, OWNER));
        _expectAdoptedSplitterRefused("prime", a, "preflight: adopted RatchetTreasurySplit prime != USDC");
    }

    /// @dev Registration re-checks the splitter: a split moved after wiring stops the cutover before index 11 exists.
    function test_fork_register11_refusesIfSplitMovedAfterWiring() public {
        s.setResetSplitAfterTx(27); // registerDispatcher(10) is tx 27, registerDispatcher(11) is tx 28
        vm.expectRevert(bytes("splitter: nudgeSplit not set before index 11 is registered"));
        s.run();
    }

    function test_fork_verifier_failsOnUnregisteredStream() public {
        s.run();
        VerifyProtocolNftV2Harness v = _verifier();
        vm.mockCall(STREAMER, abi.encodeCall(IFStreamer.streams, (LOCKABLE, USDC)), abi.encode(uint256(0), 0, 0, 0));
        vm.expectRevert(bytes("end state: (lockable minter, USDC) stream is not registered on NudgeStreamerV2"));
        v.run();
    }

    function test_fork_verifier_failsWhenUsdcNotWhitelisted() public {
        s.run();
        VerifyProtocolNftV2Harness v = _verifier();
        vm.mockCall(LOCKABLE, abi.encodeCall(IFLockable.isNudgeToken, (USDC)), abi.encode(false));
        vm.expectRevert(bytes("end state: USDC not whitelisted on lockable minter"));
        v.run();
    }

    function test_fork_verifier_failsOnRetunedSplit() public {
        s.run();
        _ownerCalls(address(s.ratchetSplitter()), abi.encodeCall(RatchetTreasurySplit.setNudgeSplit, (75)));
        VerifyProtocolNftV2Harness v = _verifier();
        vm.expectRevert(bytes(string.concat(END_STATE, "nudgeSplit 75 != pinned 60. ", RETUNE)));
        v.run();
    }

    function test_fork_verifier_failsOnAnotherTreasury() public {
        s.run();
        address other = makeAddr("anotherTreasury");
        _ownerCalls(address(s.ratchetSplitter()), abi.encodeCall(RatchetTreasurySplit.setTreasury, (other)));
        VerifyProtocolNftV2Harness v = _verifier();
        vm.expectRevert(
            bytes(string.concat(END_STATE, "treasury ", vm.toString(other), " != pinned TREASURY_SAFE. ", RETUNE))
        );
        v.run();
    }

    /// @dev Anyone can send the splitter dust: neither the verifier nor a resumed cutover may fail on it.
    function test_fork_strayUsdcOnSplitter_onlyWarns() public {
        Plan memory p = _plan();
        _stopAfter(p, TXS);
        deal(USDC, p.at[3], 123);
        string memory path = _scratch("dust");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run(); // ends with _requireEndState
        vm.removeFile(path);
        assertEq(h.txCount(), 0);

        s = h; // the verifier reads the book patched with h's addresses
        _verifier().run();
        assertEq(IERC20(USDC).balanceOf(p.at[3]), 123, "the dust is still there");
    }

    // ------------------------------------------------------------------ safety rails

    function test_fork_ownerInvariant_firesOnCredit() public {
        s.setCreditOwnerAfterTx(true);
        vm.expectPartialRevert(DeployMainnetProtocolNftV2.OwnerBalanceChanged.selector);
        s.run();
    }

    /// @dev The treasury Safe's USDC must not move during the cutover.
    function test_fork_safeBalanceGuard_firesOnChange() public {
        uint256 b = IERC20(USDC).balanceOf(SAFE);
        s.setCreditSafeAfterTx(true);
        vm.expectRevert(abi.encodeWithSelector(DeployMainnetProtocolNftV2.TreasuryBalanceChanged.selector, b, b + 1));
        s.run();
    }

    function test_fork_broadcast_requiresOwnerSender() public {
        s.setBroadcastAs(makeAddr("notOwner"));
        vm.expectRevert(bytes("broadcast sender must be OWNER (--sender + Ledger)"));
        s.run();
    }

    function test_fork_bookWithoutProgress_refusesDoubleDeploy() public {
        string memory book = ForkBook.beforeProtocolNftV2(ForkBook.real());
        s.setBook(ForkBook.force(book, "UniboostEYEV2", makeAddr("someV2")));
        vm.expectRevert(
            bytes("address book names a UniboostEYEV2 but the progress file does not - refusing a double deployment")
        );
        s.run();
    }

    function test_fork_rerunWithoutProgress_afterCutover_refuses() public {
        s.run();
        ProtocolNftV2Harness again = new ProtocolNftV2Harness();
        again.setProgressPath(MISSING_PROGRESS);
        vm.expectRevert(bytes("preflight: index 8 is registered but is not this cutover's recorded dispatcher"));
        again.run();
    }

    function _entry(string memory key, address a, uint256 nonce) internal pure returns (string memory) {
        return string.concat(
            '"', key, '":{"address":"', vm.toString(a), '","createNonce":', vm.toString(nonce), ',"deployed":true}'
        );
    }

    /// @dev A resume run that adopts every CREATE from the progress file sends nothing.
    function test_fork_rerunWithProgress_isIdempotent() public {
        s.run();
        string memory json = string.concat(
            '{"chainId":1,"deploymentStatus":"completed","configSteps":[],"contracts":{',
            _entry("UniboostEYEV2", s.v2At(0), 1),
            ",",
            _entry("UniboostSCXV2", s.v2At(1), 2),
            ",",
            _entry("UniboostFLXV2", s.v2At(2), 3),
            ",",
            _entry("RatchetTreasurySplit", address(s.ratchetSplitter()), 4),
            ",",
            _entry("RatchetV2BatchNFTMinter", address(s.ratchetV2BatchMinter()), 5),
            ",",
            _entry("MintPageView", address(s.mintPageView()), 6),
            "}}"
        );
        vm.writeFile(PROGRESS_SCRATCH, json);
        ProtocolNftV2Harness again = new ProtocolNftV2Harness();
        again.setProgressPath(PROGRESS_SCRATCH);
        again.setBook(_patchedBook());
        again.run();
        vm.removeFile(PROGRESS_SCRATCH);
        assertEq(again.txCount(), 0, "nothing to send");
        assertEq(address(again.ratchetSplitter()), address(s.ratchetSplitter()));
        assertEq(address(again.mintPageView()), address(s.mintPageView()));
    }

    /// @dev A resume after an interrupted run (the last disable not yet landed) adopts every recorded CREATE, sends
    ///      only the missing step, and refuses nothing.
    function test_fork_resumeAfterPartialRun_finishes() public {
        s.run();
        string memory json = string.concat(
            '{"chainId":1,"deploymentStatus":"pending","configSteps":[],"contracts":{',
            _entry("UniboostEYEV2", s.v2At(0), 1),
            ",",
            _entry("UniboostSCXV2", s.v2At(1), 2),
            ",",
            _entry("UniboostFLXV2", s.v2At(2), 3),
            ",",
            _entry("RatchetTreasurySplit", address(s.ratchetSplitter()), 4),
            ",",
            _entry("RatchetV2BatchNFTMinter", address(s.ratchetV2BatchMinter()), 5),
            ",",
            _entry("MintPageView", address(s.mintPageView()), 6),
            "}}"
        );
        vm.writeFile(PROGRESS_SCRATCH_RESUME, json);
        // Undo the last step (re-enable V1 SCX) to leave work for the resume.
        vm.prank(OWNER);
        IFNFTMinter(NFT_MINTER).setDispatcherDisabled(2, false);
        ProtocolNftV2Harness again = new ProtocolNftV2Harness();
        again.setProgressPath(PROGRESS_SCRATCH_RESUME);
        again.run();
        vm.removeFile(PROGRESS_SCRATCH_RESUME);
        assertEq(again.txCount(), 1, "only the missing disable is sent");
        (,,, bool d2) = IFNFTMinter(NFT_MINTER).configs(2);
        assertTrue(d2);
    }

    // ------------------------------------------------------------------ resume after a partial broadcast (story 159)

    /// @dev What the broadcast's local pass planned from this block. Kept in memory, so it survives a state revert.
    struct Plan {
        uint256 firstNonce;
        uint256 fresh; // snapshot: nothing sent
        uint256[] stops; // stops[k]: snapshot after k + 1 txs
        address[6] at;
        uint256[6] nonces;
    }

    function _keys() internal pure returns (string[6] memory) {
        return [
            "UniboostEYEV2",
            "UniboostSCXV2",
            "UniboostFLXV2",
            "RatchetTreasurySplit",
            "RatchetV2BatchNFTMinter",
            "MintPageView"
        ];
    }

    function _created(ProtocolNftV2Harness h) internal view returns (address[6] memory) {
        return [
            h.v2At(0),
            h.v2At(1),
            h.v2At(2),
            address(h.ratchetSplitter()),
            address(h.ratchetV2BatchMinter()),
            address(h.mintPageView())
        ];
    }

    /// @dev Run the whole cutover in rehearsal mode, snapshotting after every tx. Writes no progress file, so no
    ///      `vm.serialize*` state exists when a later harness writes one.
    function _plan() internal returns (Plan memory p) {
        p.firstNonce = vm.getNonce(OWNER);
        p.fresh = vm.snapshotState();
        ProtocolNftV2Harness h = new ProtocolNftV2Harness();
        h.setProgressPath(MISSING_PROGRESS);
        h.setRehearsal(false);
        h.setSnapshotStops();
        h.run();
        p.stops = h.stops();
        p.at = _created(h);
        string[6] memory keys = _keys();
        for (uint256 i; i < 6; i++) {
            p.nonces[i] = h.createNonce(keys[i]);
            assertEq(p.at[i], vm.computeCreateAddress(OWNER, p.nonces[i]), "planned address is OWNER's CREATE");
        }
        assertEq(p.stops.length, TXS, "43 planned txs");
    }

    /// @dev Put the chain where a broadcast that stopped after `sent` txs leaves it.
    function _stopAfter(Plan memory p, uint256 sent) internal {
        assertTrue(vm.revertToState(sent == 0 ? p.fresh : p.stops[sent - 1]), "snapshot restored");
        assertEq(vm.getNonce(OWNER), p.firstNonce + sent, "one OWNER nonce per tx sent");
    }

    /// @dev An entry as the script's local pass writes it: `deployed` false until the confirmer sees live code.
    function _plannedEntry(string memory key, address a, uint256 nonce) internal pure returns (string memory) {
        return string.concat(
            '"', key, '":{"address":"', vm.toString(a), '","createNonce":', vm.toString(nonce), ',"deployed":false}'
        );
    }

    function _progressWith(string memory entries) internal pure returns (string memory) {
        return string.concat('{"chainId":1,"deploymentStatus":"pending","configSteps":[],"contracts":{', entries, "}}");
    }

    /// @dev The file the local pass leaves behind: all six CREATEs, whether or not they were ever sent.
    function _plannedProgress(Plan memory p) internal pure returns (string memory) {
        string memory entries;
        string[6] memory keys = _keys();
        for (uint256 i; i < 6; i++) {
            entries = string.concat(entries, i == 0 ? "" : ",", _plannedEntry(keys[i], p.at[i], p.nonces[i]));
        }
        return _progressWith(entries);
    }

    function _scratch(string memory name) internal pure returns (string memory) {
        return string.concat("server/deployments/progress.protocol-nft-v2.forktest-159-", name, ".json");
    }

    function _resume(string memory path) internal returns (ProtocolNftV2Harness h) {
        h = new ProtocolNftV2Harness();
        h.setProgressPath(path);
        h.setRehearsal(false);
    }

    function _expectInFlight(uint256 nonce, uint256 pending) internal {
        vm.expectRevert(
            bytes(
                string.concat(
                    "OWNER has a transaction in flight at nonce ",
                    vm.toString(nonce),
                    " (pending nonce ",
                    vm.toString(pending),
                    "). Wait for it to be mined, or replace it, then re-run. Do NOT delete the progress file."
                )
            )
        );
    }

    /// @notice The audit's case (pps76l1): six CREATEs recorded, the broadcast stopped after tx 8. EYE V2 is wired, SCX
    ///         V2 is half wired, and the other four recorded addresses have no code. The resume just finishes.
    function test_fork_resume_stoppedAfterTx8_sendsRemaining35() public {
        uint256[16] memory before = _ownerState();
        Plan memory p = _plan();
        _stopAfter(p, 8);
        for (uint256 i; i < 6; i++) {
            assertEq(p.at[i].code.length > 0, i < 2, "only EYE V2 and SCX V2 landed");
        }
        string memory path = _scratch("tx8");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run(); // ends with _requireEndState
        vm.removeFile(path);
        assertEq(h.txCount(), 35, "only the unsent txs");
        assertEq(h.deployedThisRun(), 4, "the four CREATEs that never landed");
        assertEq(h.v2At(0), p.at[0], "EYE V2 adopted");
        assertEq(h.v2At(1), p.at[1], "SCX V2 adopted");
        assertEq(IFNFTMinter(NFT_MINTER).nextIndex(), 12);
        _assertOwnerUnchanged(before);
    }

    /// @notice Six CREATEs recorded and not one tx sent (e.g. the first signature was rejected on the Ledger).
    function test_fork_resume_nothingLanded_sendsAll43() public {
        Plan memory p = _plan();
        _stopAfter(p, 0);
        string memory path = _scratch("none");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), TXS);
        assertEq(h.deployedThisRun(), 6);
    }

    /// @notice Every possible stopping point resumes with exactly the unsent txs, from the file as first written.
    function test_fork_resume_everyStoppingPoint_finishes() public {
        string memory path = _scratch("every");
        // Deployed before the snapshots: each revert resets it, and 44 deployments would exceed the test gas limit.
        ProtocolNftV2Harness h = _resume(path);
        Plan memory p = _plan();
        vm.writeFile(path, _plannedProgress(p));
        for (uint256 left; left <= TXS; left++) {
            _stopAfter(p, TXS - left);
            h.run();
            assertEq(h.txCount(), left, "exactly the unsent txs");
        }
        vm.removeFile(path);
    }

    /// @notice Stopped between `setTreasury` (tx 20) and `setNudgeSplit` (tx 21): index 11 does not exist yet, and the
    ///         resume sends the missing setter before it registers anything.
    function test_fork_resume_stoppedBetweenTreasuryAndSplit_finishes() public {
        Plan memory p = _plan();
        _stopAfter(p, 20);
        RatchetTreasurySplit r = RatchetTreasurySplit(p.at[3]);
        assertEq(r.treasury(), SAFE, "setTreasury landed");
        assertEq(r.nudgeSplit(), 100, "setNudgeSplit did not");
        assertEq(IFNFTMinter(NFT_MINTER).nextIndex(), 8, "index 11 is not registered");
        string memory path = _scratch("tx20");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), TXS - 20, "only the unsent txs");
        assertEq(address(h.ratchetSplitter()), address(r), "the splitter is adopted");
        assertEq(r.nudgeSplit(), 60);
    }

    /// @notice Whatever tx a broadcast stops after, index 11 is either absent or fully wired at 60/40 to the Safe.
    function test_fork_index11_neverMintableAtAnotherSplit() public {
        Plan memory p = _plan();
        uint256 registeredAt;
        for (uint256 sent = 1; sent <= TXS; sent++) {
            _stopAfter(p, sent);
            (address d,,,) = IFNFTMinter(NFT_MINTER).configs(11);
            if (d == address(0)) continue;
            if (registeredAt == 0) registeredAt = sent;
            assertEq(d, p.at[3], "index 11 is the splitter");
            assertEq(RatchetTreasurySplit(d).treasury(), SAFE);
            assertEq(RatchetTreasurySplit(d).nudgeSplit(), 60);
        }
        assertEq(registeredAt, 28, "registerDispatcher(11) is tx 28");
    }

    // ---- a re-run after the owner changed a registered splitter: refused at the end state, splitter untouched

    string constant END_STATE = "end state: RatchetTreasurySplit ";
    string constant RETUNE =
        "RETUNE: if it was deliberate, update TREASURY_SAFE / RATCHET_V2_NUDGE_SPLIT in the CONFIG BLOCK to match.";
    string constant KILL_SWITCH =
        "KILL SWITCH (100% to the pot): red is expected, and the constants cannot be changed to match. To resume a partly broadcast cutover, restore the pinned values on chain.";

    /// @dev Stop after `sent` txs (index 11 registered at 28), let OWNER change the splitter, re-run: refused with `reason`,
    ///      and not one setter is sent to the splitter even in the local pass.
    function _expectRerunLeavesSplitterAlone(
        string memory name,
        uint256 sent,
        bytes memory change,
        string memory reason
    ) internal returns (RatchetTreasurySplit r) {
        Plan memory p = _plan();
        _stopAfter(p, sent);
        r = RatchetTreasurySplit(p.at[3]);
        _ownerCalls(address(r), change);
        string memory path = _scratch(name);
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        bytes4[6] memory setters = [
            RatchetTreasurySplit.setTreasury.selector,
            RatchetTreasurySplit.setNudgeSplit.selector,
            RatchetTreasurySplit.setRecipient.selector,
            RatchetTreasurySplit.setNudgeStreamer.selector,
            bytes4(keccak256("setMinter(address)")),
            bytes4(keccak256("setMetadata(string,string,string)"))
        ];
        for (uint256 i; i < setters.length; i++) {
            vm.expectCall(address(r), abi.encodeWithSelector(setters[i]), 0);
        }
        vm.expectRevert(bytes(string.concat(END_STATE, reason)));
        h.run();
        vm.removeFile(path);
    }

    function test_fork_rerun_afterRetune_refusesAndKeepsLiveSplit() public {
        RatchetTreasurySplit r = _expectRerunLeavesSplitterAlone(
            "retune",
            TXS,
            abi.encodeCall(RatchetTreasurySplit.setNudgeSplit, (75)),
            string.concat("nudgeSplit 75 != pinned 60. ", RETUNE)
        );
        assertEq(r.nudgeSplit(), 75, "the live value stands");
        assertEq(r.treasury(), SAFE);
    }

    function test_fork_rerun_afterSplit100_refusesAndKeepsKillSwitch() public {
        RatchetTreasurySplit r = _expectRerunLeavesSplitterAlone(
            "kill100",
            30,
            abi.encodeCall(RatchetTreasurySplit.setNudgeSplit, (100)),
            string.concat("nudgeSplit 100 != pinned 60. ", KILL_SWITCH)
        );
        assertEq(r.nudgeSplit(), 100, "the kill switch stands");
    }

    function test_fork_rerun_afterTreasuryZero_refusesAndKeepsKillSwitch() public {
        RatchetTreasurySplit r = _expectRerunLeavesSplitterAlone(
            "killzero",
            30,
            abi.encodeCall(RatchetTreasurySplit.setTreasury, (address(0))),
            string.concat("treasury ", vm.toString(address(0)), " != pinned TREASURY_SAFE. ", KILL_SWITCH)
        );
        assertEq(r.treasury(), address(0), "the kill switch stands");
        assertEq(r.nudgeSplit(), 60);
    }

    /// @notice The preview of a resume ignores the same entries, so it shows the human what the broadcast will send.
    function test_fork_resume_previewAgreesWithBroadcast() public {
        Plan memory p = _plan();
        _stopAfter(p, 8);
        string memory path = _scratch("preview");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = new ProtocolNftV2Harness();
        h.setProgressPath(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), 35);
    }

    /// @notice A tx really in flight: refused in both modes, naming the nonce to wait for.
    function test_fork_resume_pendingNonceAhead_refuses() public {
        Plan memory p = _plan();
        _stopAfter(p, 8);
        string memory path = _scratch("ahead");
        vm.writeFile(path, _plannedProgress(p));
        uint256 confirmed = p.firstNonce + 8;

        ProtocolNftV2Harness h = _resume(path);
        h.setPendingNonce(confirmed + 1);
        _expectInFlight(confirmed, confirmed + 1);
        h.run();

        h = new ProtocolNftV2Harness();
        h.setProgressPath(path);
        h.setPendingNonce(confirmed + 1);
        _expectInFlight(confirmed, confirmed + 1);
        h.run();
        vm.removeFile(path);
    }

    function test_fork_resume_pendingNonceBehind_refuses() public {
        Plan memory p = _plan();
        _stopAfter(p, 8);
        string memory path = _scratch("behind");
        vm.writeFile(path, _plannedProgress(p));
        uint256 confirmed = p.firstNonce + 8;
        ProtocolNftV2Harness h = _resume(path);
        h.setPendingNonce(confirmed - 1);
        vm.expectRevert(
            bytes(
                string.concat(
                    "The RPC is lagging: it reports OWNER's pending nonce as ",
                    vm.toString(confirmed - 1),
                    ", below the confirmed nonce ",
                    vm.toString(confirmed),
                    ". Retry, or use another RPC. Do NOT delete the progress file."
                )
            )
        );
        h.run();
        vm.removeFile(path);
    }

    /// @notice Every CREATE landed, so every entry has code, but a CALL is still in flight: broadcast mode refuses.
    ///         A preview signs nothing and has no entry in doubt, so it does not check.
    function test_fork_resume_allCreatesLanded_callPending_refusesBroadcastOnly() public {
        Plan memory p = _plan();
        _stopAfter(p, 40); // setPage sent; the three V1 disables remain
        string memory path = _scratch("call");
        vm.writeFile(path, _plannedProgress(p));
        uint256 confirmed = p.firstNonce + 40;

        ProtocolNftV2Harness h = _resume(path);
        h.setPendingNonce(confirmed + 1);
        _expectInFlight(confirmed, confirmed + 1);
        h.run();

        h = new ProtocolNftV2Harness();
        h.setProgressPath(path);
        h.setPendingNonce(confirmed + 1);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), 3);
    }

    /// @notice A first run is guarded too: no progress file, but OWNER already has a tx in flight.
    function test_fork_firstBroadcast_pendingNonceAhead_refuses() public {
        uint256 confirmed = vm.getNonce(OWNER);
        ProtocolNftV2Harness h = _resume(MISSING_PROGRESS);
        h.setPendingNonce(confirmed + 2);
        _expectInFlight(confirmed, confirmed + 2);
        h.run();
    }

    /// @notice OWNER's nonce moved past every recorded CREATE and none has code (reverted or replaced): redeploy.
    function test_fork_resume_createNonceConsumedWithoutCode_redeploysElsewhere() public {
        Plan memory p = _plan();
        _stopAfter(p, 0);
        vm.setNonce(OWNER, uint64(p.nonces[5] + 1));
        string memory path = _scratch("consumed");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), TXS);
        address[6] memory a = _created(h);
        for (uint256 i; i < 6; i++) {
            assertTrue(a[i] != p.at[i], "a new address");
            assertGt(a[i].code.length, 0);
            assertEq(p.at[i].code.length, 0, "the recorded address stays empty");
        }
    }

    // ---- a recorded entry with no code that is still refused, with nothing in flight

    /// @dev A codeless entry for SCX V2 at `a` / `nonce`: refused with `reason`.
    function _expectEntryRefused(string memory name, string memory entry, string memory book, string memory reason)
        internal
    {
        string memory path = _scratch(name);
        vm.writeFile(path, _progressWith(entry));
        ProtocolNftV2Harness h = _resume(path);
        if (bytes(book).length > 0) h.setBook(book);
        vm.expectRevert(bytes(string.concat("Progress names a UniboostSCXV2 with NO CODE, but ", reason)));
        h.run();
        vm.removeFile(path);
    }

    function test_fork_codelessEntry_withBookKey_refuses() public {
        uint256 n = vm.getNonce(OWNER);
        address a = vm.computeCreateAddress(OWNER, n);
        _expectEntryRefused(
            "booked",
            _plannedEntry("UniboostSCXV2", a, n),
            ForkBook.force(ForkBook.beforeProtocolNftV2(ForkBook.real()), "UniboostSCXV2", a),
            "the address book already holds it, so it was live. Refusing a double deployment: retry, or use another RPC. Do NOT delete the progress file."
        );
    }

    function test_fork_codelessEntry_confirmedDeployed_refuses() public {
        uint256 n = vm.getNonce(OWNER);
        _expectEntryRefused(
            "deployed",
            _entry("UniboostSCXV2", vm.computeCreateAddress(OWNER, n), n),
            "",
            "the confirmer saw it live (deployed = true). Refusing a double deployment: retry, or use another RPC. Do NOT delete the progress file."
        );
    }

    function test_fork_codelessEntry_withoutCreateNonce_refuses() public {
        address a = vm.computeCreateAddress(OWNER, vm.getNonce(OWNER));
        _expectEntryRefused(
            "nononce",
            string.concat('"UniboostSCXV2":{"address":"', vm.toString(a), '","deployed":false}'),
            "",
            "it has no createNonce, which this script always writes. Restore the file as the script wrote it. Do NOT delete the progress file."
        );
    }

    function test_fork_codelessEntry_addressNotFromItsNonce_refuses() public {
        uint256 n = vm.getNonce(OWNER);
        _expectEntryRefused(
            "mismatch",
            _plannedEntry("UniboostSCXV2", vm.computeCreateAddress(OWNER, n + 1), n),
            "",
            "its address is not the one OWNER's createNonce gives. Restore the file as the script wrote it. Do NOT delete the progress file."
        );
    }

    /// @notice The file a resume writes: ignored entries carry the new addresses and nonces, adopted ones are kept.
    function test_fork_resume_progressFile_replacesIgnored_keepsAdopted() public {
        Plan memory p = _plan();
        _stopAfter(p, 8);
        // Two unrelated OWNER txs since the stop, so the redeployed CREATEs land at other nonces than first recorded.
        vm.setNonce(OWNER, uint64(p.firstNonce + 10));
        string memory path = _scratch("progress");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.setRehearsal(true);
        h.run();
        string memory json = vm.readFile(path);
        vm.removeFile(path);

        address[6] memory a = _created(h);
        string[6] memory keys = _keys();
        for (uint256 i; i < 6; i++) {
            string memory e = string.concat(".contracts.", keys[i]);
            address at = vm.parseJsonAddress(json, string.concat(e, ".address"));
            uint256 nonce = vm.parseJsonUint(json, string.concat(e, ".createNonce"));
            assertEq(at, a[i], "the file names the contract in use");
            assertEq(at, vm.computeCreateAddress(OWNER, nonce), "address and nonce agree");
            assertFalse(vm.parseJsonBool(json, string.concat(e, ".deployed")), "only the confirmer sets deployed");
            if (i < 2) {
                assertEq(at, p.at[i], "adopted entry kept");
                assertEq(nonce, p.nonces[i], "adopted nonce kept");
            } else {
                assertTrue(at != p.at[i], "ignored entry replaced");
                assertEq(nonce, p.nonces[i] + 2, "shifted by the two unrelated txs");
            }
        }
        assertEq(vm.parseJsonString(json, ".deploymentStatus"), "pending");
        assertEq(vm.parseJsonString(json, ".stage"), "complete");
    }

    // ------------------------------------------------------------------ re-run, foreign contracts, Safe (story 162)

    string constant STANDS = "the owner's change stands";
    string constant NO_POOLER = "end state: UniboostEYEV2 does not authorise MultiPoolerV2";

    function _scratch162(string memory name) internal pure returns (string memory) {
        return string.concat("server/deployments/progress.protocol-nft-v2.forktest-162-", name, ".json");
    }

    /// @dev Everything landed but the confirmer never ran: all six entries `deployed: false`, status `pending`.
    function _finishedButPending(string memory name) internal returns (Plan memory p, string memory path) {
        p = _plan();
        _stopAfter(p, TXS);
        path = _scratch162(name);
        vm.writeFile(path, _plannedProgress(p));
    }

    /// @dev The file after the confirmer ran.
    function _completedProgress(Plan memory p) internal pure returns (string memory) {
        string memory entries;
        string[6] memory keys = _keys();
        for (uint256 i; i < 6; i++) {
            entries = string.concat(entries, i == 0 ? "" : ",", _entry(keys[i], p.at[i], p.nonces[i]));
        }
        return string.concat('{"chainId":1,"deploymentStatus":"completed","configSteps":[],"contracts":{', entries, "}}");
    }

    /// @notice Finished, `pending`, nothing changed: no transaction, and the progress file is not touched although writes
    ///         are enabled. Only the confirmer sets `completed`.
    function test_fork_rerun_finishedButPending_sendsNothing_writesNothing() public {
        (, string memory path) = _finishedButPending("noop");
        string memory before = vm.readFile(path);
        ProtocolNftV2Harness h = _resume(path);
        h.setRehearsal(true);
        h.run();
        string memory afterRun = vm.readFile(path);
        vm.removeFile(path);
        assertEq(h.txCount(), 0, "nothing to send");
        assertEq(h.deployedThisRun(), 0);
        assertEq(afterRun, before, "the progress file is byte-for-byte unchanged");
    }

    /// @notice The audit's case (pps79l1): four runbook kill switches and a retune, then one re-run. It used to send 8 txs
    ///         that undid all of them.
    function test_fork_rerun_finished_keepsKillSwitchesAndRetune() public {
        (Plan memory p, string memory path) = _finishedButPending("killswitches");
        address eyeV2 = p.at[0];
        address scxV2 = p.at[1];
        bytes32 mint = keccak256("mint");
        vm.startPrank(OWNER);
        for (uint256 i = 8; i <= 11; i++) {
            IFGate(GATE).setAcceptedIndex(i, false); // Stop V2 locking
        }
        BatchNFTMinter(EYE_BM).setDispatcherIndex(1); // Batch minters
        IFRouter(VIEW_ROUTER).setPage(mint, OLD_VIEW); // Mint page
        Uniboost(eyeV2).setAuthorizedPooler(MPV2, false); // Pooling
        Uniboost(scxV2).setDonationSplit(20); // a retune
        vm.stopPrank();

        ProtocolNftV2Harness h = _resume(path);
        vm.expectCall(GATE, abi.encodeWithSelector(IFGate.setAcceptedIndex.selector), 0);
        vm.expectCall(EYE_BM, abi.encodeWithSelector(BatchNFTMinter.setDispatcherIndex.selector), 0);
        vm.expectCall(VIEW_ROUTER, abi.encodeWithSelector(IFRouter.setPage.selector), 0);
        vm.expectCall(eyeV2, abi.encodeWithSelector(Uniboost.setAuthorizedPooler.selector), 0);
        vm.expectCall(scxV2, abi.encodeWithSelector(Uniboost.setDonationSplit.selector), 0);
        vm.expectRevert(bytes(NO_POOLER));
        h.run();
        vm.removeFile(path);

        for (uint256 i = 8; i <= 11; i++) {
            assertFalse(IFGate(GATE).acceptedIndex(i), STANDS);
        }
        assertEq(BatchNFTMinter(EYE_BM).dispatcherIndex(), 1, STANDS);
        assertEq(IFRouter(VIEW_ROUTER).pages(mint), OLD_VIEW, STANDS);
        assertTrue(Uniboost(eyeV2).poolerAuthVersion(MPV2) != Uniboost(eyeV2).authVersion(), STANDS);
        assertEq(Uniboost(scxV2).donationSplit(), 20, STANDS);
    }

    /// @notice A disabled V2 index is reported by the end state, not by step 4.
    function test_fork_rerun_finished_disabledIndex_refusedAtEndState() public {
        (, string memory path) = _finishedButPending("disabled8");
        vm.prank(OWNER);
        IFNFTMinter(NFT_MINTER).setDispatcherDisabled(8, true);
        ProtocolNftV2Harness h = _resume(path);
        vm.expectRevert(bytes("end state: UniboostEYEV2 index is disabled"));
        h.run();
        vm.removeFile(path);
    }

    /// @notice A `completed` file engages the gate by itself, here with V1 SCX re-enabled, so the chain alone says "not
    ///         finished". The pooler is off too: not one setter is sent.
    function test_fork_rerun_completedFile_refusedAtEndState_sendsNothing() public {
        Plan memory p = _plan();
        _stopAfter(p, TXS);
        string memory path = _scratch162("completed");
        vm.writeFile(path, _completedProgress(p));
        vm.startPrank(OWNER);
        Uniboost(p.at[0]).setAuthorizedPooler(MPV2, false);
        IFNFTMinter(NFT_MINTER).setDispatcherDisabled(2, false);
        vm.stopPrank();
        ProtocolNftV2Harness h = _resume(path);
        vm.expectCall(p.at[0], abi.encodeWithSelector(Uniboost.setAuthorizedPooler.selector), 0);
        vm.expectCall(NFT_MINTER, abi.encodeWithSelector(IFNFTMinter.setDispatcherDisabled.selector), 0);
        vm.expectRevert(bytes(NO_POOLER));
        h.run();
        vm.removeFile(path);
    }

    /// @notice A finished cutover is not stopped by messages about a broadcast it will not make: OWNER has no ETH for the gas
    ///         budget, and the owner has retuned a V1 Uniboost, which only the preflight looks at.
    function test_fork_rerun_finished_ignoresPreflightAndBudget() public {
        (, string memory path) = _finishedButPending("nobudget");
        vm.deal(OWNER, 0);
        vm.prank(OWNER);
        Uniboost(EYE).setDonationSplit(40);
        ProtocolNftV2Harness h = _resume(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), 0);
    }

    /// @notice The gate reads neither `stage` nor `configSteps`: the local pass writes `complete` and all 43 steps before it
    ///         signs anything. Reading them would bring back the dead end of audit pps76l1.
    function test_fork_rerun_gateIgnoresStageAndConfigSteps() public {
        Plan memory p = _plan();
        _stopAfter(p, 8);
        string memory path = _scratch162("stage");
        vm.writeFile(
            path,
            vm.replace(
                _plannedProgress(p),
                '"configSteps":[]',
                '"stage":"complete","configSteps":["8.setDispatcherDisabled(1,true)","8.setDispatcherDisabled(2,true)","8.setDispatcherDisabled(3,true)"]'
            )
        );
        ProtocolNftV2Harness h = _resume(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), TXS - 8);
    }

    /// @notice A preview of a finished cutover stops at the gate too.
    function test_fork_rerun_finished_previewSendsNothing() public {
        (, string memory path) = _finishedButPending("previewdone");
        vm.prank(OWNER);
        Uniboost(EYE).setDonationSplit(40); // the preflight would refuse
        ProtocolNftV2Harness h = new ProtocolNftV2Harness();
        h.setProgressPath(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), 0);
        assertEq(h.resumeList().length, 0, "no list: nothing is about to be sent");
    }

    /// @notice A partial resume still re-applies a setter the owner changed, so every tx it is about to send is listed.
    function test_fork_resume_afterOwnerChanges_listsEveryTx() public {
        Plan memory p = _plan();
        _stopAfter(p, 40); // the three V1 disables remain
        vm.startPrank(OWNER);
        Uniboost(p.at[0]).setAuthorizedPooler(MPV2, false);
        Uniboost(p.at[1]).setDonationSplit(20);
        vm.stopPrank();
        string memory path = _scratch162("list");
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run();
        vm.removeFile(path);
        assertEq(h.txCount(), 5);
        string[] memory list = h.resumeList();
        assertEq(list.length, 5, "every tx is listed");
        assertEq(list[0], "2.UniboostSCXV2.setDonationSplit(50)");
        assertEq(list[1], "3.UniboostEYEV2.setAuthorizedPooler(MultiPoolerV2,true)");
        assertEq(list[2], "8.setDispatcherDisabled(1,true)");
        assertEq(list[3], "8.setDispatcherDisabled(2,true)");
        assertEq(list[4], "8.setDispatcherDisabled(3,true)");
    }

    function test_fork_freshRun_printsNoResumeList() public {
        s.run();
        assertEq(s.txCount(), TXS);
        assertEq(s.resumeList().length, 0);
    }

    // ---- another contract at a recorded address (pps79l2)

    /// @dev What `pay-invoice-from-lp` deploys from the same Ledger. `owner()` is OWNER, so an owner check would adopt it.
    function _deployInvoiceHelper() internal returns (address a) {
        uint256 nonce = vm.getNonce(OWNER);
        vm.prank(OWNER);
        a = address(
            new InvoicePaymentHelper(
                OWNER,
                0x0b96b8ab66d40ba3C7501aa8C28Cdc37688F6F7f,
                0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD,
                PHUSD,
                0xA188EEC8F81263234dA3622A406892F3D630f98c,
                0x56997ea45091CBc01DB8a09E60DEDB8b3706a3D2,
                address(0xC0117AC7),
                1e18,
                1e6
            )
        );
        vm.setNonce(OWNER, uint64(nonce + 1));
        assertEq(InvoicePaymentHelper(a).owner(), OWNER, "owner() says nothing about identity");
    }

    /// @dev The broadcast stopped after `sent` txs, and the next planned tx was CREATE number `slot`. An invoice payment took
    ///      its nonce, and so its address. The resume must send everything that is left, and adopt only what is ours.
    function _expectForeignIsReplaced(uint256 slot, uint256 sent) internal {
        Plan memory p = _plan();
        _stopAfter(p, sent);
        address foreign = _deployInvoiceHelper();
        assertEq(foreign, p.at[slot], "the invoice helper sits at the recorded address");
        bytes32 code = foreign.codehash;
        string memory path = _scratch162(string.concat("foreign", vm.toString(slot)));
        vm.writeFile(path, _plannedProgress(p));
        ProtocolNftV2Harness h = _resume(path);
        h.run(); // ends with _requireEndState
        vm.removeFile(path);
        assertEq(h.txCount(), TXS - sent, "exactly the unsent txs");
        assertEq(h.deployedThisRun(), 6 - slot, "the foreign entry and every later CREATE");
        address[6] memory a = _created(h);
        for (uint256 i; i < 6; i++) {
            if (i < slot) assertEq(a[i], p.at[i], "ours is adopted");
            else assertTrue(a[i] != foreign && a[i].code.length > 0, "redeployed elsewhere");
        }
        assertEq(foreign.codehash, code);
    }

    function test_fork_foreignCreate_atUniboost_sendsAll43() public {
        _expectForeignIsReplaced(0, 0);
    }

    function test_fork_foreignCreate_atSplitter_sends28() public {
        _expectForeignIsReplaced(3, 15);
    }

    function test_fork_foreignCreate_atBatchMinter_sends8() public {
        _expectForeignIsReplaced(4, 35);
    }

    function test_fork_foreignCreate_atMintPageView_sends5() public {
        _expectForeignIsReplaced(5, 38);
    }

    /// @notice Each contract the cutover deploys is ours under its own key and under no other.
    function test_fork_identity_eachContractMatchesOnlyItsOwnKey() public {
        Plan memory p = _plan();
        _stopAfter(p, TXS);
        string[6] memory keys = _keys();
        for (uint256 i; i < 6; i++) {
            for (uint256 j; j < 6; j++) {
                assertEq(s.isOurs(keys[i], p.at[j]), i == j, string.concat(keys[i], " vs ", keys[j]));
            }
        }
    }

    /// @notice Nothing the owner can change after deployment makes one of our contracts look foreign.
    function test_fork_identity_survivesOwnerChanges() public {
        Plan memory p = _plan();
        _stopAfter(p, TXS);
        string[6] memory keys = _keys();
        address v1Hook = address(Uniboost(EYE).hook());
        for (uint256 i; i < 5; i++) {
            _ownerCalls(p.at[i], abi.encodeWithSignature("transferOwnership(address)", makeAddr("newOwner")));
        }
        vm.startPrank(makeAddr("newOwner"));
        (bool ok,) = p.at[0].call(abi.encodeWithSignature("setHook(address)", v1Hook));
        assertTrue(ok, "setHook");
        RatchetTreasurySplit(p.at[3]).setTreasury(address(0));
        BatchNFTMinter(p.at[4]).setDispatcherIndex(1);
        vm.stopPrank();
        for (uint256 i; i < 6; i++) {
            assertTrue(s.isOurs(keys[i], p.at[i]), keys[i]);
        }
    }

    /// @dev A foreign contract recorded as SCX V2: refused with `reason`.
    function _expectForeignRefused(string memory name, string memory entry, string memory book, string memory reason)
        internal
    {
        string memory path = _scratch162(name);
        vm.writeFile(path, _progressWith(entry));
        ProtocolNftV2Harness h = _resume(path);
        if (bytes(book).length > 0) h.setBook(book);
        vm.expectRevert(
            bytes(
                string.concat(
                    "Progress names a UniboostSCXV2 at an address that holds ANOTHER contract, and ",
                    reason,
                    " Do NOT delete the progress file."
                )
            )
        );
        h.run();
        vm.removeFile(path);
    }

    string constant OTHER_BUILD =
        " Refusing a double deployment: resume from the commit that deployed it, or stop and investigate.";

    function test_fork_foreignEntry_withBookKey_refuses() public {
        uint256 n = vm.getNonce(OWNER);
        address a = _deployInvoiceHelper();
        _expectForeignRefused(
            "fbooked",
            _plannedEntry("UniboostSCXV2", a, n),
            ForkBook.force(ForkBook.beforeProtocolNftV2(ForkBook.real()), "UniboostSCXV2", a),
            string.concat("the address book already holds it, so it was live.", OTHER_BUILD)
        );
    }

    function test_fork_foreignEntry_confirmedDeployed_refuses() public {
        uint256 n = vm.getNonce(OWNER);
        _expectForeignRefused(
            "fdeployed",
            _entry("UniboostSCXV2", _deployInvoiceHelper(), n),
            "",
            string.concat("the confirmer saw it live (deployed = true).", OTHER_BUILD)
        );
    }

    function test_fork_foreignEntry_withoutCreateNonce_refuses() public {
        string memory a = vm.toString(_deployInvoiceHelper());
        _expectForeignRefused(
            "fnononce",
            string.concat('"UniboostSCXV2":{"address":"', a, '","deployed":false}'),
            "",
            "it has no createNonce, which this script always writes. Restore the file as the script wrote it."
        );
    }

    function test_fork_foreignEntry_addressNotFromItsNonce_refuses() public {
        uint256 n = vm.getNonce(OWNER);
        _expectForeignRefused(
            "fmismatch",
            _plannedEntry("UniboostSCXV2", _deployInvoiceHelper(), n + 1),
            "",
            "its address is not the one OWNER's createNonce gives. Restore the file as the script wrote it."
        );
    }

    /// @dev Every entry has code, so only the identity check makes the PREVIEW look at the nonce.
    function test_fork_foreignEntry_pendingNonceAhead_refusesInBothModes() public {
        uint256 n = vm.getNonce(OWNER);
        string memory path = _scratch162("fahead");
        vm.writeFile(path, _progressWith(_plannedEntry("UniboostSCXV2", _deployInvoiceHelper(), n)));
        ProtocolNftV2Harness h = _resume(path);
        h.setPendingNonce(n + 2);
        _expectInFlight(n + 1, n + 2);
        h.run();

        h = new ProtocolNftV2Harness();
        h.setProgressPath(path);
        h.setPendingNonce(n + 2);
        _expectInFlight(n + 1, n + 2);
        h.run();
        vm.removeFile(path);
    }

    /// @dev Our own contract with a wrong owner is refused. Were the owner part of the identity, a second copy would be
    ///      deployed instead.
    function _expectOwnWithWrongOwnerRefused(string memory key, address a, uint256 nonce) internal {
        string memory path = _scratch162(string.concat("owner", key));
        vm.writeFile(path, _progressWith(_plannedEntry(key, a, nonce)));
        ProtocolNftV2Harness h = _resume(path);
        vm.expectRevert(bytes(string.concat("preflight: adopted ", key, " owner != OWNER")));
        h.run();
        vm.removeFile(path);
    }

    function test_fork_ownContract_wrongOwner_refusedNotRedeployed() public {
        address other = makeAddr("anotherOwner");
        Uniboost src = Uniboost(FLX);
        address[5] memory args = [src.primeToken(), src.router(), src.targetPool(), src.targetToken(), other];
        uint256 n = vm.getNonce(OWNER);
        vm.prank(OWNER);
        address u = address(new Uniboost(args[0], args[1], args[2], args[3], args[4]));
        _expectOwnWithWrongOwnerRefused("UniboostFLXV2", u, n);

        n = vm.getNonce(OWNER);
        vm.prank(OWNER);
        address bm = address(new BatchNFTMinter(other));
        _expectOwnWithWrongOwnerRefused("RatchetV2BatchNFTMinter", bm, n);
    }

    // ---- the verifier checks the treasury Safe (pps79q1)

    /// @notice Index 11 cannot be minted while USDC blacklists the Safe, so the verifier must not be green.
    function test_fork_verifier_failsOnBlacklistedSafe() public {
        s.run();
        vm.prank(IFBlacklist(USDC).blacklister());
        IFBlacklist(USDC).blacklist(SAFE);
        VerifyProtocolNftV2Harness v = _verifier();
        vm.expectRevert(bytes("verify: TREASURY_SAFE is blacklisted by USDC (every index-11 mint would revert)"));
        v.run();
    }

    function test_fork_verifier_failsOnSafeThresholdOne() public {
        s.run();
        MockSafe(SAFE).setThreshold(1);
        VerifyProtocolNftV2Harness v = _verifier();
        vm.expectRevert(bytes("verify: TREASURY_SAFE threshold < 2 (one signer could empty it)"));
        v.run();
    }

    // ---- the mint page view's disabled flags (pps75l12)

    function test_fork_mintPageView_disabledFlags_afterCutover() public {
        s.run();
        uint256[] memory data = s.mintPageView().getData(STREAMER);
        assertEq(data.length, 73);
        for (uint256 k; k < 3; k++) {
            assertEq(data[63 + k], 1, "V1 EYE / SCX / FLX disabled");
            assertGt(data[6 * k + 1], 0, "the disabled row keeps its price");
            assertEq(data[6 * k + 5], k + 1, "and its dispatcherIndex");
            assertEq(data[69 + k], 0, "V2 EYE / SCX / FLX enabled");
        }
        assertEq(data[68], 1, "Ratchet V1 disabled");
        assertEq(data[72], 0, "Ratchet V2 enabled");
    }

    /// @notice A flag that misreports any of the eight rows this cutover opens or closes turns the verifier red; the flags of
    ///         indices 4 and 5 are not its business.
    function test_fork_verifier_failsOnWrongDisabledFlag() public {
        s.run();
        address page = address(s.mintPageView());
        uint256[] memory data = s.mintPageView().getData(STREAMER);
        bytes memory call_ = abi.encodeWithSignature("getData(address)", STREAMER);
        for (uint256 k = 63; k < 73; k++) {
            data[k] = 1 - data[k];
            vm.mockCall(page, call_, abi.encode(data));
            VerifyProtocolNftV2Harness v = _verifier();
            if (k >= 69) {
                vm.expectRevert(bytes("end state: MintPageView shows a V2 row (8-11) as disabled"));
            } else if (k != 66 && k != 67) {
                vm.expectRevert(bytes("end state: MintPageView does not show V1 rows 1/2/3/7 as disabled"));
            }
            v.run();
            data[k] = 1 - data[k];
        }
    }

    /// @dev Measured gas of a fresh run stays under the script's CUTOVER_GAS_BUDGET (25,000,000).
    function test_fork_gasBudget() public {
        uint256 g = gasleft();
        s.run();
        uint256 used = g - gasleft();
        emit log_named_uint("cutover run gas (prank mode, incl. script overhead)", used);
        assertLt(used, 25_000_000, "under the cutover gas budget");
    }
}
