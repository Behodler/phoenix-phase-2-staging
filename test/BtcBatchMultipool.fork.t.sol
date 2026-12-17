// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {Vm} from "@forge-std/Vm.sol";
import {MultiPooler} from "@yield-claim-nft/MultiPooler.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {DeployMainnetBtcBatchMultipool} from "../script/DeployMainnetBtcBatchMultipool.s.sol";
import {VerifyBtcBatchMultipoolMainnet} from "../script/VerifyBtcBatchMultipoolMainnet.s.sol";
import {UniboostMultiPoolHarness} from "./UniboostMultiPool.fork.t.sol";

/// @dev The cutover with its I/O seams pinned: preview (OWNER prank), a scratch progress file, OWNER's ETH read from
///      the fork (vm.rpc would read the live chain, not the fork block), and an optional book override.
contract BtcBatchMultipoolHarness is DeployMainnetBtcBatchMultipool {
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

contract VerifyBtcBatchMultipoolHarness is VerifyBtcBatchMultipoolMainnet {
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

interface IFUniboost {
    function authVersion() external view returns (uint256);
    function poolerAuthVersion(address) external view returns (uint256);
    function targetPool() external view returns (address);
}

interface IFNFTMinter {
    function configs(uint256)
        external
        view
        returns (address dispatcher, uint256 price, uint256 growthBasisPoints, bool disabled);
    function balanceOf(address, uint256) external view returns (uint256);
}

interface IFOldMP {
    function pooler() external view returns (address);
}

interface IFAcc {
    function buyerAuthVersion(address) external view returns (uint256);
}

/**
 * @title BtcBatchMultipoolForkTest  (phStaging2:151)
 * @notice Mainnet fork (skipped without RPC_MAINNET) at block 26,645,635, the state the story was planned against.
 *         Runs the cutover in preview (OWNER prank), then the verifier against a book patched with the fork-local
 *         addresses, then the whole chain: an index-5 batch mint through the new WbtcBatchNFTMinter by a throwaway
 *         buyer (never OWNER) leaves USDC on the accumulator, and the story-150 `uniboost:multipool` script runs
 *         `MultiPoolerV2.execute` with the Uniboost rows and the BTC row, buying WBTC that stays on the accumulator.
 *         OWNER's balances are asserted unchanged throughout.
 */
contract BtcBatchMultipoolForkTest is Test {
    uint256 constant FORK_BLOCK = 26_645_635;

    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant EYE = 0x9cd4E3EB3B519C925a0000239990E27F9019f3B3;
    address constant SCX = 0x665919d494b4294C643e4f3FA96EaC729b943585;
    address constant FLX = 0xBda3314052Ae46b912F22B6202F2c66641eEd183;
    address constant ACC = 0xFD40Bf58C125078062d8C16dbe078cddBcDE8cf6;
    address constant OLD_MP = 0xd1E5774159381915f5579dFd68507E2614f67b51;
    address constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F;
    string constant ZERO = "0x0000000000000000000000000000000000000000";
    string constant PROGRESS_SCRATCH = "server/deployments/progress.btc-batch-multipool.forktest.json";
    string constant MISSING_PROGRESS = "server/deployments/progress.btc-batch-multipool.forktest-absent.json";

    BtcBatchMultipoolHarness s;
    address[3] ubs;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        ubs = [EYE, SCX, FLX];
        s = new BtcBatchMultipoolHarness();
        s.setProgressPath(MISSING_PROGRESS);
    }

    function _patchedBook(address v2, address bm) internal view returns (string memory book) {
        book = vm.readFile("server/deployments/mainnet-addresses.ts");
        book = vm.replace(
            book,
            string.concat("\n  MultiPoolerV2: \"", ZERO, "\""),
            string.concat("\n  MultiPoolerV2: \"", vm.toString(v2), "\"")
        );
        book = vm.replace(
            book,
            string.concat("\n  WbtcBatchNFTMinter: \"", ZERO, "\""),
            string.concat("\n  WbtcBatchNFTMinter: \"", vm.toString(bm), "\"")
        );
    }

    function _ownerState() internal view returns (uint256[4] memory b) {
        b[0] = IERC20(USDC).balanceOf(OWNER);
        b[1] = IERC20(WBTC).balanceOf(OWNER);
        b[2] = OWNER.balance;
        b[3] = IFNFTMinter(NFT_MINTER).balanceOf(OWNER, 5);
    }

    function test_fork_preconditions_matchStory() public view {
        for (uint256 i; i < 3; i++) {
            assertEq(IFUniboost(ubs[i]).authVersion(), 1);
            assertEq(IFUniboost(ubs[i]).poolerAuthVersion(OLD_MP), 1, "old MultiPooler authorised");
        }
        assertEq(IFOldMP(OLD_MP).pooler(), OWNER);
        assertEq(IFAcc(ACC).buyerAuthVersion(OWNER), 1);
    }

    function test_fork_cutover_fullOrder_endState_ownerUntouched() public {
        uint256[4] memory before = _ownerState();
        s.run();

        address v2 = address(s.v2());
        address bm = address(s.batchMinter());
        // 2 CREATEs + setPooler + 3 x (authorise V2, revoke old) + buyer + old setPooler(0) + setTokenMinter
        // + setDispatcherIndex = 13 transactions, each followed by the OWNER invariant.
        assertEq(s.txCount(), 13, "13 transactions");
        assertEq(s.ownerInvariantChecks(), 13, "OWNER invariant after every tx");

        for (uint256 i; i < 3; i++) {
            assertEq(IFUniboost(ubs[i]).poolerAuthVersion(v2), 1, "V2 authorised");
            assertEq(IFUniboost(ubs[i]).poolerAuthVersion(OLD_MP), 0, "old revoked");
            assertEq(IFUniboost(ubs[i]).authVersion(), 1, "authVersion untouched");
        }
        assertEq(IFAcc(ACC).buyerAuthVersion(v2), 1);
        assertEq(IFAcc(ACC).buyerAuthVersion(OWNER), 1, "OWNER buyer kept");
        assertEq(IFOldMP(OLD_MP).pooler(), address(0));
        BatchNFTMinter b = BatchNFTMinter(bm);
        assertEq(b.dispatcherIndex(), 5);
        assertEq(address(b.tokenMinter()), NFT_MINTER);
        assertEq(b.nudgeSize(), 0);
        assertEq(b.nudgePaymentToken(), address(0));
        assertEq(b.pauser(), address(0));

        uint256[4] memory afterS = _ownerState();
        assertEq(afterS[0], before[0], "OWNER USDC unchanged");
        assertEq(afterS[1], before[1], "OWNER WBTC unchanged");
        assertLe(afterS[2], before[2], "OWNER ETH not increased");
        assertEq(afterS[3], before[3], "OWNER index-5 NFTs unchanged");
    }

    /// @dev The step order: on every Uniboost, V2 is authorised BEFORE the old MultiPooler is revoked.
    function test_fork_cutover_authoriseBeforeRevoke() public {
        vm.recordLogs();
        s.run();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        address v2 = address(s.v2());
        bytes32 authTopic = keccak256("PoolerAuthorized(address,uint256)");
        for (uint256 i; i < 3; i++) {
            uint256 authAt = type(uint256).max;
            uint256 revokeAt = type(uint256).max;
            for (uint256 j; j < logs.length; j++) {
                if (logs[j].emitter != ubs[i]) continue;
                if (logs[j].topics[0] == authTopic && address(uint160(uint256(logs[j].topics[1]))) == v2) {
                    authAt = j;
                } else if (logs[j].topics.length > 1 && address(uint160(uint256(logs[j].topics[1]))) == OLD_MP) {
                    revokeAt = j;
                }
            }
            assertTrue(authAt != type(uint256).max, "V2 authorisation logged");
            assertTrue(revokeAt != type(uint256).max, "old revocation logged");
            assertLt(authAt, revokeAt, "authorise V2 before revoking old");
        }
    }

    function test_fork_verifier_passesAfterCutover_withPatchedBook() public {
        s.run();
        VerifyBtcBatchMultipoolHarness v = new VerifyBtcBatchMultipoolHarness();
        v.setProgressPath(MISSING_PROGRESS);
        v.setBook(_patchedBook(address(s.v2()), address(s.batchMinter())));
        v.run();
        assertEq(v.verifiedMultiPoolerV2(), address(s.v2()));
        assertEq(v.verifiedBatchMinter(), address(s.batchMinter()));
    }

    function test_fork_verifier_failsBeforeCutover() public {
        VerifyBtcBatchMultipoolHarness v = new VerifyBtcBatchMultipoolHarness();
        v.setProgressPath(MISSING_PROGRESS);
        vm.expectRevert(bytes("verify: MultiPoolerV2 is neither in the book nor in progress"));
        v.run();
    }

    function test_fork_verifier_failsIfOldStillAuthorised() public {
        s.run();
        vm.prank(OWNER);
        (bool ok,) = EYE.call(abi.encodeWithSignature("setAuthorizedPooler(address,bool)", OLD_MP, true));
        assertTrue(ok);
        VerifyBtcBatchMultipoolHarness v = new VerifyBtcBatchMultipoolHarness();
        v.setProgressPath(MISSING_PROGRESS);
        v.setBook(_patchedBook(address(s.v2()), address(s.batchMinter())));
        vm.expectRevert(bytes("end state: UniboostEYE still authorises the old MultiPooler"));
        v.run();
    }

    /// @dev The whole chain: cutover -> verifier -> index-5 batch mint (throwaway buyer) -> multipool execute with a
    ///      BTC row on the new MultiPoolerV2. WBTC stays on the accumulator; OWNER untouched.
    function test_fork_chain_batchMint_thenMultipoolBuysWbtc() public {
        uint256[4] memory ownerBefore = _ownerState();
        s.run();
        address v2 = address(s.v2());
        BatchNFTMinter bm = s.batchMinter();

        VerifyBtcBatchMultipoolHarness v = new VerifyBtcBatchMultipoolHarness();
        v.setProgressPath(MISSING_PROGRESS);
        v.setBook(_patchedBook(v2, address(bm)));
        v.run();

        // A throwaway buyer batch-mints 5 Bitcoin Buildup NFTs; the USDC lands on the accumulator.
        address buyer = makeAddr("bitcoinBuildupBuyer");
        uint256 pay = 100e6;
        deal(USDC, buyer, pay);
        uint256 accUsdcBefore = IERC20(USDC).balanceOf(ACC);
        vm.startPrank(buyer);
        IERC20(USDC).approve(address(bm), pay);
        uint256 paid = bm.batchMint(5, buyer, pay, 0);
        vm.stopPrank();
        assertEq(IFNFTMinter(NFT_MINTER).balanceOf(buyer, 5), 5, "5 Bitcoin Buildup NFTs");
        assertGt(paid, 50e6, "five mints at ~11 USDC");
        assertGe(IERC20(USDC).balanceOf(ACC) - accUsdcBefore, paid * 9 / 10, "USDC landed on the accumulator");
        assertGe(IERC20(USDC).balanceOf(ACC), 10e6, "above the 10 USDC BTC-row threshold");

        // Uniboost rows too, so the batch is a real mixed batch.
        for (uint256 i; i < 3; i++) {
            deal(USDC, ubs[i], IERC20(USDC).balanceOf(ubs[i]) + 200e6);
        }
        uint256 accWbtc = IERC20(WBTC).balanceOf(ACC);

        UniboostMultiPoolHarness mp = new UniboostMultiPoolHarness();
        mp.setMultiPoolerV2(v2);
        mp.run();

        assertTrue(mp.lastBtcIncluded(), "BTC row included");
        assertEq(mp.lastPoolCount(), 3, "three pool rows");
        assertGt(IERC20(WBTC).balanceOf(ACC), accWbtc, "WBTC bought onto the accumulator");
        assertEq(IERC20(USDC).balanceOf(ACC), 0, "accumulator USDC spent");

        uint256[4] memory ownerAfter = _ownerState();
        assertEq(ownerAfter[0], ownerBefore[0], "OWNER USDC unchanged");
        assertEq(ownerAfter[1], ownerBefore[1], "OWNER WBTC unchanged");
        assertLe(ownerAfter[2], ownerBefore[2], "OWNER ETH not increased");
        assertEq(ownerAfter[3], ownerBefore[3], "OWNER index-5 NFTs unchanged");
    }

    /// @dev The old MultiPooler can no longer pool after the cutover (pooler 0 and revoked on every Uniboost).
    function test_fork_oldMultiPooler_deadAfterCutover() public {
        s.run();
        MultiPooler.PoolCall[] memory calls = new MultiPooler.PoolCall[](1);
        calls[0] = MultiPooler.PoolCall({uniboost: EYE, amountIn: 1e6, minPairOut: 1, minTargetOut: 1, minLP: 1});
        vm.prank(OWNER);
        vm.expectRevert(bytes("MultiPooler: caller not pooler"));
        MultiPooler(OLD_MP).pool(calls);
    }

    function test_fork_ownerInvariant_firesOnCredit() public {
        s.setCreditOwnerAfterTx(true);
        vm.expectPartialRevert(DeployMainnetBtcBatchMultipool.OwnerBalanceChanged.selector);
        s.run();
    }

    function test_fork_broadcast_requiresOwnerSender() public {
        s.setBroadcastAs(makeAddr("notOwner"));
        vm.expectRevert(bytes("broadcast sender must be OWNER (--sender + Ledger)"));
        s.run();
    }

    function test_fork_bookWithoutProgress_refusesDoubleDeploy() public {
        string memory book = _patchedBook(makeAddr("someV2"), makeAddr("someBm"));
        s.setBook(book);
        vm.expectRevert(
            bytes("address book names a MultiPoolerV2 but the progress file does not - refusing a double deployment")
        );
        s.run();
    }

    function test_fork_rerunWithoutProgress_afterCutover_refuses() public {
        s.run();
        BtcBatchMultipoolHarness again = new BtcBatchMultipoolHarness();
        again.setProgressPath(MISSING_PROGRESS);
        vm.expectRevert(
            bytes("preflight: UniboostEYE neither authorises the old MultiPooler nor (resume) MultiPoolerV2")
        );
        again.run();
    }

    /// @dev A resume run that adopts both CREATEs from the progress file sends nothing.
    function test_fork_rerunWithProgress_isIdempotent() public {
        s.run();
        string memory json = string.concat(
            '{"chainId":1,"deploymentStatus":"completed","configSteps":[],"contracts":{"MultiPoolerV2":{"address":"',
            vm.toString(address(s.v2())),
            '","createNonce":1,"deployed":true},"WbtcBatchNFTMinter":{"address":"',
            vm.toString(address(s.batchMinter())),
            '","createNonce":2,"deployed":true}}}'
        );
        vm.writeFile(PROGRESS_SCRATCH, json);
        BtcBatchMultipoolHarness again = new BtcBatchMultipoolHarness();
        again.setProgressPath(PROGRESS_SCRATCH);
        again.setBook(_patchedBook(address(s.v2()), address(s.batchMinter())));
        again.run();
        vm.removeFile(PROGRESS_SCRATCH);
        assertEq(again.txCount(), 0, "nothing to send");
        assertEq(address(again.v2()), address(s.v2()));
        assertEq(address(again.batchMinter()), address(s.batchMinter()));
    }

    /// @dev Measured gas of a fresh run stays under the script's CUTOVER_GAS_BUDGET (5,000,000).
    function test_fork_gasBudget() public {
        uint256 g = gasleft();
        s.run();
        uint256 used = g - gasleft();
        emit log_named_uint("cutover run gas (prank mode, incl. script overhead)", used);
        assertLt(used, 5_000_000, "under the cutover gas budget");
    }
}

