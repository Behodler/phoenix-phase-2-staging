// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {RatchetTreasurySplitMainnetBase} from "./SwapRatchetV2TreasurySplitMainnet.s.sol";

/**
 * @title VerifyRatchetV2TreasurySplitMainnet  (phStaging2:157, epic ratchet-treasury-split)
 * @notice READ-ONLY end-state check of the Ratchet V2 treasury-split swap. Sends nothing, writes nothing. Chained in
 *         `ratchet-treasury-split:broadcast` after the patcher; runnable alone as `npm run ratchet-treasury-split:verify`.
 *
 *         Takes the same RATCHET_SPLIT_TREASURY / RATCHET_SPLIT_NUDGE_SPLIT config as the swap (so it checks what was
 *         intended, not merely what is there) and the same config gate. Resolves the splitter from the book key
 *         `RatchetTreasurySplit`; while that key is still the zero placeholder it falls back to `configs(11)` and says
 *         so. The old Ratchet V2 is the book's `UniboostRatchetV2`. Then runs the swap's own `_requireSplitEndState`
 *         with the live index-11 price, the Ratchet V2 growth (1 bp) and `disabled = false` as the expectation:
 *         configs(11) == splitter, DefaultDispatchHook codehash, owner OWNER, minter NFTMinterV2, recipient lockable
 *         minter, streamer NudgeStreamerV2, treasury / split as configured, treasury != OWNER, StepLockGate accepts
 *         11, MintPageView row 11 resolves the splitter's primeToken() (USDC), old Ratchet V2 holds no USDC, V1
 *         1/2/3/7 disabled.
 *
 *         Also runs the swap's `_requireStreamReady` (story 160): the (lockable minter, USDC) stream is registered on
 *         NudgeStreamerV2 and USDC is whitelisted on the lockable minter. The splitter's setters do not check the
 *         registration, and without it every mint at index 11 with a nudge share reverts. The check is shared with
 *         the swap, so its messages start with "preflight:" here too.
 */
contract VerifyRatchetV2TreasurySplitMainnet is RatchetTreasurySplitMainnetBase {
    address public verifiedSplitter;

    function run() external {
        console.log("=================================================");
        console.log("  VERIFY Ratchet V2 treasury split (phStaging2:157) - READ ONLY");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        SplitConfig memory c = _splitConfig();
        _requireSplitConfig(c);
        _requireBookMatchesConstants();
        _requireBookKeyPresent(_book(), KEY_SPLIT);

        address booked = _bookAddress(_book(), KEY_SPLIT);
        address at11 = _dispatcherAt(RATCHET_V2_INDEX);
        address s = booked;
        if (s == address(0)) {
            console.log("NOTE|book RatchetTreasurySplit is still the zero placeholder: verifying configs(11)");
            s = at11;
        }
        require(s == at11, "verify: book RatchetTreasurySplit != configs(11).dispatcher");

        address old = _bookAddress(_book(), KEY_RATCHET_V2);
        require(old != address(0), "verify: book UniboostRatchetV2 is zero - run the protocol-nft-v2 patcher first");
        require(old != s, "verify: index 11 is still the stock Ratchet V2 - the swap has not run");

        (, uint256 p,,) = _configs11();
        _requireSanePrice(p, "Ratchet V2");
        Snapshot memory expected =
            Snapshot({oldRatchetV2: old, price: p, growth: RATCHET_V2_GROWTH_BPS, disabled: false});
        _requireSplitEndState(s, expected, c);
        _requireStreamReady();
        verifiedSplitter = s;

        RatchetTreasurySplit r = RatchetTreasurySplit(s);
        console.log("RatchetTreasurySplit :", s);
        console.log("treasury             :", r.treasury());
        console.log("nudgeSplit (% to pot):", r.nudgeSplit());
        console.log("retired UniboostRatchetV2:", old);
        console.log(
            "OWNER USDC / phUSD (no change expected):", IERC20(USDC).balanceOf(OWNER), IERC20(PHUSD).balanceOf(OWNER)
        );
        console.log("VERIFIED: Ratchet V2 treasury-split end state holds.");
    }

    function _configs11() internal view returns (address d, uint256 p, uint256 g, bool dis) {
        (bool ok, bytes memory ret) =
            NFT_MINTER.staticcall(abi.encodeWithSignature("configs(uint256)", RATCHET_V2_INDEX));
        require(ok, "verify: configs(11) failed");
        (d, p, g, dis) = abi.decode(ret, (address, uint256, uint256, bool));
    }
}
