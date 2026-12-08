// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "@forge-std/console.sol";
import {StepLockMainnetBase} from "./helpers/StepLockMainnetBase.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";

/**
 * @title VerifyStepLockMainnet  (phStaging2:142, sprint step-lock)
 * @notice READ-ONLY post-broadcast verifier for `DeployMainnetStepLock` (`npm run step-lock:verify`), chained at the
 *         end of `step-lock:broadcast` after the patcher and `pauser-v2-verify`; re-run any time. No --broadcast, no
 *         --sender, no state-changing cheats. Plan §6 layer 2 + §4.12:
 *           - addresses from the COMPLETED progress file (scripts/confirm-step-lock-progress.js), each == the book
 *             (scripts/patch-mainnet-addresses-step-lock.js fills the zero placeholders);
 *           - ESCROW gate (story 147, nft-staking:043): `gate.nftToken() == NFTMinterV2`; `accounting(id)` balanced
 *             for ids 1-5; no pending burn; at stage `awaiting_drain` a FRESH gate (no recorded lock, empty escrow,
 *             nothing owed or held); at stage `complete` a user lock is logged, not refused;
 *           - RELOCK COOLDOWN (nft-staking:046, story 149): always `relockCooldownHours()` within [1, 168] (the
 *             owner may tune it during beta; logged with `lockEndedAt()` / `relockAllowedAt()`); at stage
 *             `awaiting_drain` the fresh-gate check also demands `lockEndedAt() == 0` and exactly 1 h. CAVEAT:
 *             `lockEndedAt` never resets, so a manual awaiting-drain verify fails for good once a lock ends (or the
 *             setter runs) in the drain window; run 2 moves the stage to `complete` (runbook "Drain window");
 *           - `gate.enabled()`; accepted exactly 1/2/3; maxReservedSteps 10; maxPriceSpreadBps 10;
 *             `newMinter.lockGate() == gate`; gate + lockable on PauserV2 with `pauser() == PauserV2`; the gate an
 *             authorised burner, the lockable an authorised minter; V2 `minRestart(USDC) == SWEEP_FLOOR_USDC == 1e6`;
 *           - protocol prices 1/2/3 within maxPriceSpreadBps, index 5 equal to them and the normalised step price above
 *             their max, AT THE CUTOVER BLOCK (`cutover.enableBlock`, recorded by the confirm step from the
 *             `enable()` receipt; read with historical `eth_call`s);
 *           - index 5: dispatcher == accumulator, `primeToken() == USDC`, growth 2, enabled; accumulator minter ==
 *             NFTMinterV2 (storage slot 1), `treasuryRecipient == 0`, not on PauserV2;
 *           - the old minter 0xD412: `pauser() != PauserV2 && !isRegistered` (D6), paused, V1 buffers released;
 *             stage `complete`: not an authorised minter, `pendingBuyUSDC == 0`, authVersion bumped;
 *           - every donor of the lockable minter (derived on chain) on NudgeStreamerV2, none on the old streamer
 *             `0xF7e2...BEAA`, none still targeting the old minter;
 *           - 0x0683 still live and registered (never touched); PauserV2 health clean.
 *
 *         STAGE `awaiting_drain` (run 1 stopped at step 11): everything above except the retirement is asserted, and
 *         the verifier ends with an unmissable `INCOMPLETE` banner naming the next command instead of reverting, so
 *         the broadcast key still reaches the ledger recorder. Stage `complete` asserts the retirement too.
 */
contract VerifyStepLockMainnet is StepLockMainnetBase {
    function run() external {
        console.log("=================================================");
        console.log("  STEP-LOCK VERIFY - MAINNET (phStaging2:142, read-only)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "verify: wrong chain ID - expected Mainnet (1)");
        require(
            _stepLockProgressCompleted(), "verify: progress.step-lock.1.json is not completed - run the confirm step"
        );
        string memory stage = _progressStage();
        bool complete = _eq(stage, STAGE_COMPLETE);
        bool awaiting = _eq(stage, STAGE_AWAITING_DRAIN);
        require(complete || awaiting, string.concat("verify: unexpected progress stage '", stage, "'"));

        StepLockAddrs memory a = StepLockAddrs(
            _verifiedAddr(KEY_V2), _verifiedAddr(KEY_LOCKABLE), _verifiedAddr(KEY_GATE), _verifiedAddr(KEY_ACC)
        );
        _requireBookMatchesConstants();
        _requireStepLockBookConstants();
        _requireStepLockState(a, complete, false);
        _verifyEscrowGate(a, awaiting);

        (uint256[4] memory p, uint256 stepPrice, uint256 blockNo) = _pricesAtCutover(a);
        console.log("CUTOVER_BLOCK|", blockNo);
        _requirePricesGuarded(p, stepPrice, "cutover-block");
        uint256 recorded = _progressUint(".cutover.equalPrice");
        if (recorded != 0) {
            require(p[3] == recorded, "verify: index 5 price at the cutover block != the recorded equalised price");
        }
        _logLivePrices();

        if (awaiting) {
            console.log("");
            console.log("*****************************************************************");
            console.log("* INCOMPLETE: stage awaiting_drain - the old minter is frozen     *");
            console.log("* but NOT retired. Drain it, then re-run step-lock:broadcast:     *");
            console.log("*   (buy-and-burn on the old minter; that key is lockable-only since 2026-12-05)");
            console.log("*   npm run step-lock:broadcast                                   *");
            console.log("*****************************************************************");
            return;
        }
        console.log("STEP-LOCK VERIFY: OK (cutover complete)");
    }

    /// @notice Escrow gate (nft-staking:043, story 147). Always: `nftToken == NFT_MINTER` and balanced accounting
    ///         for ids 1-5 (inside `_requireGateEnabled`), and no pending burn (burns from the gate's own balance by
    ///         an authorised burner cannot fail, so a pending burn is an anomaly). Stage `awaiting_drain` (run 1's
    ///         chain, minutes after `enable()`): the gate must be FRESH - no recorded lock, empty escrow, nothing
    ///         owed or held, no lock ever ended (`lockEndedAt` 0) and the deploy-time 1 h relock cooldown
    ///         (story 149). Stage `complete`: run 2 can land after users have locked during the drain window, so a
    ///         recorded lock is legitimate there; it is logged, not refused.
    function _verifyEscrowGate(StepLockAddrs memory a, bool awaiting) internal view {
        StepLockGate g = StepLockGate(a.gate);
        require(address(g.nftToken()) == NFT_MINTER, "verify: gate nftToken != NFTMinterV2");
        require(g.pendingBurnIndices().length == 0, "verify: gate has pending burns (settle() failing?)");
        (address holder, uint256 reserved, bool live) = g.lockInfo();
        if (awaiting) {
            _requireGateFresh(a);
            console.log(
                "ESCROW_GATE|fresh: no lock, empty escrow, no pending burn, lockEndedAt 0, cooldown 1 h, balanced 1-5"
            );
            return;
        }
        if (holder == address(0)) {
            console.log("ESCROW_GATE|no lock recorded; no pending burn; balanced accounting ids 1-5");
        } else {
            console.log("ESCROW_GATE|user lock recorded (legitimate after run 1) holder / reserved:", holder, reserved);
            console.log(live ? "ESCROW_GATE|lock is LIVE" : "ESCROW_GATE|lock is LAPSED (next public batch forfeits)");
        }
    }

    /// @dev A progress-file address that has code and equals the book.
    function _verifiedAddr(string memory key) internal view returns (address x) {
        x = _progressAddr(key);
        require(x != address(0), string.concat("verify: no ", key, " in progress.step-lock.1.json"));
        require(x.code.length > 0, string.concat("verify: ", key, " has no code"));
        require(
            _bookStepLock(key) == x,
            string.concat(
                "verify: address book ", key, " != progress - run node scripts/patch-mainnet-addresses-step-lock.js"
            )
        );
    }

    /// @notice configs(1|2|3|5).price and configs(4).price at the block the gate's `enable()` landed in.
    /// @dev `virtual` so fork tests (which cannot hold a historical block of their own fork) can read live values.
    function _pricesAtCutover(StepLockAddrs memory)
        internal
        virtual
        returns (uint256[4] memory p, uint256 stepPrice, uint256 blockNo)
    {
        blockNo = _progressUint(".cutover.enableBlock");
        require(blockNo != 0, "verify: no cutover.enableBlock in the progress file - run the confirm step");
        p[0] = _priceAt(1, blockNo);
        p[1] = _priceAt(2, blockNo);
        p[2] = _priceAt(3, blockNo);
        p[3] = _priceAt(WBTC_INDEX, blockNo);
        stepPrice = _priceAt(STEP_INDEX, blockNo);
    }

    function _priceAt(uint256 index, uint256 blockNo) internal returns (uint256 price) {
        bytes memory data = abi.encodeWithSignature("configs(uint256)", index);
        string memory params = string.concat(
            '[{"to":"', vm.toString(NFT_MINTER), '","data":"', vm.toString(data), '"},"', _hexQuantity(blockNo), '"]'
        );
        bytes memory ret = vm.rpc("eth_call", params);
        require(ret.length >= 128, "verify: historical eth_call configs() returned too little");
        (, price,,) = abi.decode(ret, (address, uint256, uint256, bool));
    }

    /// @dev JSON-RPC QUANTITY: `0x` + hex with no leading zeros.
    function _hexQuantity(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0x0";
        bytes16 digits = "0123456789abcdef";
        uint256 len;
        for (uint256 t = v; t != 0; t >>= 4) {
            len++;
        }
        bytes memory out = new bytes(len + 2);
        out[0] = "0";
        out[1] = "x";
        for (uint256 i = 0; i < len; i++) {
            out[len + 1 - i] = digits[(v >> (4 * i)) & 0xf];
        }
        return string(out);
    }

    function _logLivePrices() internal view {
        for (uint256 i = 1; i <= 5; i++) {
            console.log(string.concat("LIVE_PRICE|", vm.toString(i), "|price / growth"), _price(i), _growth(i));
        }
    }
}
