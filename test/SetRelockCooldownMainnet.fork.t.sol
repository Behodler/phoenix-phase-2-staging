// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {DeployStepLockHarness, SetRelockCooldownHarness} from "./helpers/StepLockHarnesses.sol";

interface INFTMinterSRC {
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

/**
 * @title SetRelockCooldownMainnetForkTest  (phStaging2:149, sprint step-lock)
 * @notice `SetRelockCooldownMainnet` against a CUTOVER-SIMULATED mainnet fork (the step-lock cutover's run 1 in the
 *         OWNER-prank harness): the live book still holds the zero `StepLockGate` placeholder, so the script refuses
 *         it, and the success paths point the harness at the fork-deployed gate. Needs RPC_MAINNET (skips without).
 */
contract SetRelockCooldownMainnetForkTest is Test {
    uint256 constant FORK_BLOCK = 26_514_000;
    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605;
    address constant KENDU = 0xaa95f26e30001251fb905d264Aa7b00eE9dF6C18;
    address constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;
    address constant SUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD;
    address constant EYE = 0x155ff1A85F440EE0A382eA949f24CE4E0b751c65;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    string constant TMP_PREFIX = "server/deployments/progress.step-lock.1.forktest-setter-";

    DeployStepLockHarness internal cut;
    StepLockGate internal gate;
    string internal path;

    function _fork() internal returns (bool) {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return false;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        return true;
    }

    /// @dev Run 1 of the cutover (gate deployed and enabled, 1 h cooldown, no lock ended).
    function _cutover(string memory name) internal {
        path = string.concat(TMP_PREFIX, name, ".json");
        if (vm.exists(path)) vm.removeFile(path);
        cut = new DeployStepLockHarness(false, path);
        cut.run();
        gate = cut.gate();
        assertTrue(gate.enabled() && gate.owner() == OWNER, "cutover gate enabled and owned by OWNER");
        assertEq(gate.relockCooldownHours(), 1, "cutover gate at 1 h");
    }

    function _cleanup() internal {
        if (vm.exists(path)) vm.removeFile(path);
    }

    function _setter(uint256 h) internal returns (SetRelockCooldownHarness s) {
        s = new SetRelockCooldownHarness(true);
        s.setGate(address(gate));
        s.setHours(h);
    }

    struct OwnerBal {
        uint256 eth;
        uint256[7] erc20;
        uint256[6] nft;
    }

    function _ownerBal() internal view returns (OwnerBal memory b) {
        address[7] memory t = [USDC, PHUSD, KENDU, USDS, SUSDS, EYE, WBTC];
        b.eth = OWNER.balance;
        for (uint256 i = 0; i < 7; i++) {
            b.erc20[i] = IERC20(t[i]).balanceOf(OWNER);
        }
        for (uint256 id = 0; id < 6; id++) {
            b.nft[id] = INFTMinterSRC(NFT_MINTER).balanceOf(OWNER, id);
        }
    }

    function _assertOwnerUnchanged(OwnerBal memory b) internal view {
        OwnerBal memory a = _ownerBal();
        assertLe(a.eth, b.eth, "OWNER ETH non-increasing");
        for (uint256 i = 0; i < 7; i++) {
            assertEq(a.erc20[i], b.erc20[i], "OWNER ERC20 balance changed");
        }
        for (uint256 id = 0; id < 6; id++) {
            assertEq(a.nft[id], b.nft[id], "OWNER NFT balance changed");
        }
    }

    // ---------------- success ----------------

    function test_fork_setter_preview_setsValue_ownerUnchanged() public {
        if (!_fork()) return;
        _cutover("ok");
        OwnerBal memory b = _ownerBal();
        SetRelockCooldownHarness s = _setter(2);
        vm.expectEmit(address(gate));
        emit StepLockGate.RelockCooldownSet(1, 2);
        s.run();
        assertEq(gate.relockCooldownHours(), 2, "relockCooldownHours set to 2");
        assertEq(s.lastPreviousHours(), 1, "previous logged");
        assertEq(s.lastNewHours(), 2, "new logged");
        assertEq(gate.lockEndedAt(), 0, "no lock ended: lockEndedAt untouched");
        assertEq(s.lastAllowedAt(), 0, "no cooldown running");
        _assertOwnerUnchanged(b);

        // Bounds are inclusive: 1 and 168 are accepted.
        _setter(168).run();
        assertEq(gate.relockCooldownHours(), 168, "168 accepted");
        _setter(1).run();
        assertEq(gate.relockCooldownHours(), 1, "1 accepted");
        _assertOwnerUnchanged(b);
        _cleanup();
    }

    /// @dev A running cooldown moves at once: lengthening pushes relockAllowedAt out, shortening pulls it in.
    function test_fork_setter_runningCooldown_extendsAndShortens() public {
        if (!_fork()) return;
        _cutover("running");
        uint256 endedAt = cut.claimForTest(
            makeAddr("story149-s-holder"), makeAddr("story149-s-stranger"), makeAddr("story149-s-donor")
        );
        assertEq(gate.relockAllowedAt(), endedAt + 1 hours, "cooldown running: claim + 1 h");
        OwnerBal memory b = _ownerBal();

        SetRelockCooldownHarness s = _setter(5);
        s.run();
        assertEq(gate.relockAllowedAt(), endedAt + 5 hours, "5 h extends the running cooldown");
        assertEq(s.lastAllowedAt(), endedAt + 5 hours, "script read-back of relockAllowedAt");
        assertEq(gate.lockEndedAt(), endedAt, "lockEndedAt untouched");

        vm.warp(endedAt + 2 hours);
        s = _setter(1);
        s.run();
        assertEq(gate.relockAllowedAt(), endedAt + 1 hours, "1 h shortens it: already elapsed");
        assertLe(gate.relockAllowedAt(), vm.getBlockTimestamp(), "a new lock is admitted now");
        _assertOwnerUnchanged(b);
        _cleanup();
    }

    // ---------------- refusals ----------------

    function test_fork_setter_refusesZero_169_unset() public {
        if (!_fork()) return;
        _cutover("bounds");
        SetRelockCooldownHarness s = _setter(0);
        vm.expectRevert(bytes("input: RELOCK_COOLDOWN_HOURS 0 outside [1, 168]"));
        s.run();
        s = _setter(169);
        vm.expectRevert(bytes("input: RELOCK_COOLDOWN_HOURS 169 outside [1, 168]"));
        s.run();
        s = _setter(2);
        s.unsetHours();
        vm.expectRevert(
            bytes("input: RELOCK_COOLDOWN_HOURS is required (whole hours, 1-168), e.g. RELOCK_COOLDOWN_HOURS=2")
        );
        s.run();
        assertEq(gate.relockCooldownHours(), 1, "nothing sent: still 1 h");
        _cleanup();
    }

    /// @dev The production resolver reads the real book's StepLockGate, which was deployed after FORK_BLOCK, so at
    ///      this block it has no code and the script refuses before any transaction.
    function test_fork_setter_productionResolver_refusesWithoutCode() public {
        if (!_fork()) return;
        SetRelockCooldownHarness s = new SetRelockCooldownHarness(true);
        s.setUseRealBook(true);
        s.setHours(2);
        vm.expectRevert(bytes("preflight: StepLockGate has no code"));
        s.run();
    }

    /// @dev The production resolver on a book whose StepLockGate is a zero placeholder (injected: the real key is
    ///      filled since the step-lock broadcast).
    function test_fork_setter_productionResolver_refusesZeroPlaceholder() public {
        if (!_fork()) return;
        SetRelockCooldownHarness s = new SetRelockCooldownHarness(true);
        s.setZeroBook(true);
        s.setHours(2);
        vm.expectRevert(
            bytes(
                "preflight: mainnet-addresses.ts StepLockGate is the zero placeholder - the step-lock cutover is not broadcast and patched yet"
            )
        );
        s.run();
    }

    function test_fork_setter_refusesWrongOwner_andWrongSender() public {
        if (!_fork()) return;
        _cutover("owner");
        // Broadcast mode from a sender other than the Ledger: refused before anything is sent.
        SetRelockCooldownHarness b = new SetRelockCooldownHarness(false);
        b.setGate(address(gate));
        b.setHours(2);
        b.setSender(makeAddr("story149-not-owner"));
        vm.expectRevert(bytes("preflight: broadcast sender != OWNER (the Ledger)"));
        b.run();

        // A gate that is not OWNER-owned.
        vm.prank(OWNER);
        gate.transferOwnership(makeAddr("story149-other-owner"));
        SetRelockCooldownHarness s = _setter(2);
        vm.expectRevert(bytes("preflight: StepLockGate owner() != OWNER (the Ledger)"));
        s.run();
        assertEq(gate.relockCooldownHours(), 1, "nothing sent");
        _cleanup();
    }
}
