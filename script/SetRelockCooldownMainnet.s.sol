// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "@forge-std/console.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {StepLockMainnetBase} from "./helpers/StepLockMainnetBase.sol";

/**
 * @title SetRelockCooldownMainnet  (phStaging2:149, sprint step-lock; modelled on WbtcAccumulatorBuy.s.sol)
 * @notice ONE owner transaction: `StepLockGate.setRelockCooldownHours(n)` on the live step-lock gate (book
 *         `StepLockGate`). Lets the human tune the relock cooldown during beta. Design source:
 *         docs/NudgeLock/relock-cooldown-plan.md R1/R3/R5 and §4.4 (setter keys).
 *
 *         WHAT IT DOES. After any lock ends (claim, lapse forfeit, owner `clearLock`) the gate stamps `lockEndedAt`;
 *         no NEW lock is admitted before `relockAllowedAt() = lockEndedAt + relockCooldownHours * 1 h`. A change
 *         applies AT ONCE, to a cooldown that is already running too (the gate stores `lockEndedAt`, not a deadline),
 *         so shortening it can open the gate immediately and lengthening it pushes a running cooldown out.
 *         `setRelockCooldownHours` is `onlyOwner`, not pause- or `enabled`-gated.
 *
 *         WHICH CONTRACT. Book `StepLockGate`; REFUSES the zero placeholder (i.e. before the step-lock cutover,
 *         `step-lock:broadcast`, has been broadcast and patched). Requires `gate.owner() == OWNER` and, when
 *         broadcasting, the sender to be OWNER.
 *
 *         INPUT (REQUIRED, no default; CLAUDE.md "Configuration Safety"):
 *           RELOCK_COOLDOWN_HOURS   whole hours, within
 *                                   [gate.MIN_RELOCK_COOLDOWN_HOURS(), gate.MAX_RELOCK_COOLDOWN_HOURS()]
 *                                   = [1, 168]; refused before anything is sent when unset or out of range.
 *
 *         NO FUNDS TO THE LEDGER: the call moves no token. OWNER's watched balances (every step-lock token, the claim
 *         NFTs; ETH non-increasing) are snapshotted before and asserted right after the one transaction.
 *
 * Preview:   RELOCK_COOLDOWN_HOURS=<n> npm run step-lock:set-relock-cooldown:preview    (OWNER prank on a fork)
 * Broadcast: RELOCK_COOLDOWN_HOURS=<n> npm run step-lock:set-relock-cooldown:broadcast  (Ledger m/44'/60'/46'/0/0;
 *            THE HUMAN ONLY; never run by a story)
 */
contract SetRelockCooldownMainnet is StepLockMainnetBase {
    string internal constant ENV_HOURS = "RELOCK_COOLDOWN_HOURS";

    /// @dev Results, read by the fork tests.
    uint256 public lastPreviousHours;
    uint256 public lastNewHours;
    uint256 public lastAllowedAt;

    function run() external {
        console.log("=================================================");
        console.log("  StepLockGate relock cooldown setter - MAINNET (story 149)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        bool isPreview = _previewModeFromEnv();
        console.log(isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed)" : "Mode: BROADCAST (Ledger)");

        StepLockGate gate = StepLockGate(_resolveGate());
        require(gate.owner() == OWNER, "preflight: StepLockGate owner() != OWNER (the Ledger)");
        if (!isPreview) require(_sender() == OWNER, "preflight: broadcast sender != OWNER (the Ledger)");

        (bool set, uint256 newHours) = _hoursFromEnv();
        require(set, "input: RELOCK_COOLDOWN_HOURS is required (whole hours, 1-168), e.g. RELOCK_COOLDOWN_HOURS=2");
        uint256 lo = gate.MIN_RELOCK_COOLDOWN_HOURS();
        uint256 hi = gate.MAX_RELOCK_COOLDOWN_HOURS();
        require(
            newHours >= lo && newHours <= hi,
            string.concat(
                "input: RELOCK_COOLDOWN_HOURS ",
                vm.toString(newHours),
                " outside [",
                vm.toString(lo),
                ", ",
                vm.toString(hi),
                "]"
            )
        );

        uint256 previous = gate.relockCooldownHours();
        uint256 ended = gate.lockEndedAt();
        console.log("  gate                    :", address(gate));
        console.log("  relockCooldownHours now :", previous);
        console.log("  relockCooldownHours new :", newHours);
        console.log("  lockEndedAt             :", ended);
        console.log("  relockAllowedAt now     :", gate.relockAllowedAt());
        if (previous == newHours) console.log("  NOTE: unchanged value - the tx only re-emits RelockCooldownSet");

        _snapshotOwnerBalances();
        if (isPreview) vm.startPrank(OWNER);
        else vm.startBroadcast();
        gate.setRelockCooldownHours(newHours);
        if (isPreview) vm.stopPrank();
        else vm.stopBroadcast();
        // NO FUNDS TO THE LEDGER: asserted right after the (only) transaction.
        _assertOwnerBalancesNotIncreased("after setRelockCooldownHours");

        require(gate.relockCooldownHours() == newHours, "post: relockCooldownHours read-back != RELOCK_COOLDOWN_HOURS");
        require(gate.lockEndedAt() == ended, "post: lockEndedAt moved");
        uint256 allowedAt = gate.relockAllowedAt();
        require(allowedAt == (ended == 0 ? 0 : ended + newHours * 1 hours), "post: relockAllowedAt inconsistent");
        lastPreviousHours = previous;
        lastNewHours = newHours;
        lastAllowedAt = allowedAt;
        console.log("  relockAllowedAt after   :", allowedAt);
        if (ended == 0) console.log("  (no lock has ended yet: no cooldown running)");
        else if (allowedAt <= vm.getBlockTimestamp()) console.log("  cooldown elapsed: a new lock is admitted now");
        else console.log("  cooldown running: seconds left", allowedAt - vm.getBlockTimestamp());
        if (isPreview) {
            console.log("PREVIEW: nothing broadcast. Run step-lock:set-relock-cooldown:broadcast with the Ledger.");
        }
    }

    /// @dev The ONE resolver of the gate. `virtual` so a fork harness can point it at a cutover-simulated gate.
    function _resolveGate() internal view virtual returns (address g) {
        g = _bookStepLock(KEY_GATE);
        require(
            g != address(0),
            "preflight: mainnet-addresses.ts StepLockGate is the zero placeholder - the step-lock cutover is not broadcast and patched yet"
        );
        require(g.code.length > 0, "preflight: StepLockGate has no code");
    }

    /// @dev The ONE reader of RELOCK_COOLDOWN_HOURS: required, no default. `virtual` for fork harnesses.
    function _hoursFromEnv() internal view virtual returns (bool set, uint256 hours_) {
        set = vm.envExists(ENV_HOURS);
        if (set) hours_ = vm.envUint(ENV_HOURS);
    }

    function _sender() internal view virtual returns (address) {
        return msg.sender;
    }

    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }
}
