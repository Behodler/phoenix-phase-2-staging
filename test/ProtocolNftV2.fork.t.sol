// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {Vm} from "@forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {DeployMainnetProtocolNftV2} from "../script/DeployMainnetProtocolNftV2.s.sol";
import {VerifyProtocolNftV2Mainnet} from "../script/VerifyProtocolNftV2Mainnet.s.sol";

/// @dev The cutover with its I/O seams pinned: preview (OWNER prank), a scratch progress file, OWNER's ETH read from
///      the fork (vm.rpc would read the live chain, not the fork block), and an optional book override.
contract ProtocolNftV2Harness is DeployMainnetProtocolNftV2 {
    string internal progressPath;
    string internal bookOverride;
    bool internal preview = true;
    address internal sender;
    bool internal creditOwnerAfterTx;

    function setProgressPath(string memory p) external {
        progressPath = p;
    }

    function setBook(string memory b) external {
        bookOverride = b;
    }

    function setBroadcastAs(address s) external {
        preview = false;
        sender = s;
    }

    function setCreditOwnerAfterTx(bool c) external {
        creditOwnerAfterTx = c;
    }

    function _progressFile() internal view override returns (string memory) {
        return progressPath;
    }

    function _book() internal view override returns (string memory) {
        if (bytes(bookOverride).length > 0) return bookOverride;
        return super._book();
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

    function _progressWriteEnabledFromEnv() internal pure override returns (bool) {
        return false;
    }

    /// @dev Fault injection: credit 1 wei to OWNER after a tx, to prove the per-tx invariant fires.
    function _stopTx() internal override {
        super._stopTx();
        if (creditOwnerAfterTx) vm.deal(OWNER, OWNER.balance + 1);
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
        return super._book();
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
}

interface IFHook {
    function mintDebt() external view returns (uint256);
}

/**
 * @title ProtocolNftV2ForkTest  (phStaging2:156)
 * @notice Mainnet fork (skipped without RPC_MAINNET) at block 26,663,926, the state story 156 read. Runs the cutover in
 *         preview (OWNER prank), then the verifier against a book patched with the fork-local addresses, then mints as
 *         a throwaway buyer (never OWNER): V2 mints accrue no phUSD mint debt, V1 mints revert, Ratchet V2 retains
 *         nothing and sends its whole price to the nudge stream. OWNER's balances are asserted unchanged throughout.
 */
contract ProtocolNftV2ForkTest is Test {
    uint256 constant FORK_BLOCK = 26_663_926;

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
    address constant MPV2 = 0x6a9E95F8ceA268584a3571BAA98241323DE38fbE;
    address constant EYE_BM = 0xbbE6c8D4b31E1507376B7c34b4a82C48158F2811;
    address constant VIEW_ROUTER = 0xC17Ce1cE5ebB43fc0cfda9Fe8BbC849c0894631a;
    address constant OLD_VIEW = 0x9b3ec09C14ec49FE2AC0981cDf43f3a2f69f8FB7;
    string constant ZERO = "0x0000000000000000000000000000000000000000";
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
        v1 = [EYE, SCX, FLX];
        s = new ProtocolNftV2Harness();
        s.setProgressPath(MISSING_PROGRESS);
    }

    // ------------------------------------------------------------------ helpers

    function _fill(string memory book, string memory key, address a) internal pure returns (string memory) {
        return vm.replace(
            book,
            string.concat("\n  ", key, ": \"", ZERO, "\""),
            string.concat("\n  ", key, ": \"", vm.toString(a), "\"")
        );
    }

    function _patchedBook() internal view returns (string memory book) {
        book = vm.readFile("server/deployments/mainnet-addresses.ts");
        book = _fill(book, "UniboostEYEV2", s.v2At(0));
        book = _fill(book, "UniboostSCXV2", s.v2At(1));
        book = _fill(book, "UniboostFLXV2", s.v2At(2));
        book = _fill(book, "UniboostRatchetV2", address(s.ratchetV2()));
        book = _fill(book, "RatchetV2BatchNFTMinter", address(s.ratchetV2BatchMinter()));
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
        s.run();
        // 4 Uniboost CREATEs + 4 x (setMinter, setRecipient, setNudgeStreamer, setDonationSplit) = 20; 3 pooler auths;
        // 4 registrations; 4 gate acceptances; 3 batch-minter repoints + CREATE + setTokenMinter + setDispatcherIndex;
        // view CREATE + setPage; 3 disables = 42. No setMetadata (V1 metadata is empty on mainnet).
        assertEq(s.txCount(), 42, "42 transactions");
        assertEq(s.ownerInvariantChecks(), 42, "OWNER invariant after every tx");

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
        assertEq(r, address(s.ratchetV2()));
        (, uint256 p1_,,) = nft.configs(1);
        assertEq(rp, p1_, "Ratchet V2 at the lowest V1 price (EYE at this block)");
        assertEq(rg, 1);
        assertEq(s.ratchetV2().donationSplit(), 100);
        assertEq(s.ratchetV2().poolerAuthVersion(MPV2), 0, "no pooler on Ratchet V2");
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
        assertEq(v.verifiedRatchetV2(), address(s.ratchetV2()));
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

    /// @dev Ratchet V2 retains nothing: the whole price goes to the stream (direct mint and its new batch minter).
    function test_fork_ratchetV2Mint_retainsNothing_wholePriceToStream() public {
        s.run();
        address buyer = makeAddr("ratchetBuyer");
        address r = address(s.ratchetV2());
        uint256 supply = IERC20(PHUSD).totalSupply();
        uint256 side = _streamSide();
        uint256 price = _mintAs(buyer, 11);
        assertEq(IERC20(USDC).balanceOf(r), 0, "Ratchet V2 retains nothing");
        assertEq(_streamSide() - side, price, "100% to the stream");

        BatchNFTMinter rbm = s.ratchetV2BatchMinter();
        deal(USDC, buyer, 100e6);
        side = _streamSide();
        vm.startPrank(buyer);
        IERC20(USDC).approve(address(rbm), 100e6);
        uint256 paid = rbm.batchMint(2, buyer, 100e6, 0);
        vm.stopPrank();
        assertEq(IFNFTMinter(NFT_MINTER).balanceOf(buyer, 11), 3);
        assertEq(IERC20(USDC).balanceOf(r), 0, "still nothing retained");
        assertEq(_streamSide() - side, paid, "batch: 100% to the stream");
        assertEq(IERC20(PHUSD).totalSupply(), supply, "phUSD supply unchanged");
    }

    // ------------------------------------------------------------------ safety rails

    function test_fork_ownerInvariant_firesOnCredit() public {
        s.setCreditOwnerAfterTx(true);
        vm.expectPartialRevert(DeployMainnetProtocolNftV2.OwnerBalanceChanged.selector);
        s.run();
    }

    function test_fork_broadcast_requiresOwnerSender() public {
        s.setBroadcastAs(makeAddr("notOwner"));
        vm.expectRevert(bytes("broadcast sender must be OWNER (--sender + Ledger)"));
        s.run();
    }

    function test_fork_bookWithoutProgress_refusesDoubleDeploy() public {
        string memory book = vm.readFile("server/deployments/mainnet-addresses.ts");
        s.setBook(_fill(book, "UniboostEYEV2", makeAddr("someV2")));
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
            _entry("UniboostRatchetV2", address(s.ratchetV2()), 4),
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
        assertEq(address(again.ratchetV2()), address(s.ratchetV2()));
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
            _entry("UniboostRatchetV2", address(s.ratchetV2()), 4),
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

    /// @dev Measured gas of a fresh run stays under the script's CUTOVER_GAS_BUDGET (25,000,000).
    function test_fork_gasBudget() public {
        uint256 g = gasleft();
        s.run();
        uint256 used = g - gasleft();
        emit log_named_uint("cutover run gas (prank mode, incl. script overhead)", used);
        assertLt(used, 25_000_000, "under the cutover gas budget");
    }
}
