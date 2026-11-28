// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {StepLockMainnetBase, IUniV3RouterSL} from "./helpers/StepLockMainnetBase.sol";

/// @dev Uniswap V3 QuoterV2. NOT view: it simulates the swap and reverts internally, so it must be a plain call
///      (a staticcall would fail inside the pool). Outside vm.startBroadcast it is never sent as a transaction.
interface IQuoterV2WB {
    struct QuoteExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    function factory() external view returns (address);

    function quoteExactInputSingle(QuoteExactInputSingleParams memory params)
        external
        returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate);
}

interface IUniV3FactoryWB {
    function getPool(address a, address b, uint24 fee) external view returns (address);
}

/**
 * @title WbtcAccumulatorBuy  (story 143, sprint step-lock; modelled on NudgeDiscountBuyAndBurn.s.sol)
 * @notice ONE buyer transaction: `UsdcToWbtcAccumulator.buy(usdcIn, minWbtcOut, deadline)` on the index-5
 *         accumulator (book `UsdcToWbtcAccumulator`). It swaps USDC the accumulator holds for WBTC on Uniswap V3
 *         (the accumulator's own `router()` / `poolFee()`, read live), and the WBTC stays ON THE ACCUMULATOR.
 *         Design source: docs/NudgeLock/step-lock-plan.md §3.4 "Operating the buy", route and tolerance §5.
 *
 *         WHY DEFERRED. Swapping inside `mint` would be sandwichable, so the buy is a separate authorised step with
 *         an off-chain quoted floor (docs/NFT/UniV2PriceTilting.md MEV rule, as `buyAndBurn` and `UniPoolerV2.pool`).
 *         Each NFT adds only ~$11 of USDC, so batch the buys (weekly), never per mint.
 *
 *         WHICH CONTRACT. Book `UsdcToWbtcAccumulator`; refuses the ZERO placeholder (i.e. before the step-lock
 *         cutover, phStaging2:142, is broadcast and patched). Requires the accumulator's owner to be OWNER, its
 *         primeToken / targetToken to be the book USDC / WBTC, the V3 pool for its fee tier to exist, its router to
 *         belong to the same Uniswap V3 factory as QuoterV2, and the sender to be an authorised buyer under the live
 *         `authVersion`.
 *
 *         INPUTS (all REQUIRED; CLAUDE.md "Configuration Safety"):
 *           USDC_IN_WEI        USDC (6dp) to sell; non-zero and <= the accumulator's USDC balance
 *           MIN_WBTC_OUT_WEI   floor on the WBTC bought (8dp); non-zero
 *           DEADLINE_SECS      optional, default 1800; added to the block timestamp
 *         The npm keys :preview and :broadcast quote them themselves (scripts/quote-wbtc-accumulator-buy.js, inputs
 *         WBTC_BUY_USDC default `all` and WBTC_BUY_TOLERANCE_BPS default 50) immediately before forge. This script
 *         re-quotes through the same QuoterV2 and requires the floor in [quote * (1 - 1%), quote]: above the quote
 *         the swap would revert anyway, and further below it no longer protects against a sandwich.
 *
 *         KILL SWITCH (independent of this script): `accumulator.incrementAuthVersion()` de-authorises every buyer.
 *         `buy` is deliberately not pause-gated (plan §3.4, D4).
 *
 *         NO FUNDS TO THE LEDGER: the swap's recipient is the accumulator. OWNER's USDC and WBTC must be EXACTLY
 *         unchanged and no other watched OWNER balance may rise (ETH non-increasing), asserted right after the buy
 *         transaction. No addresses change: no backup or patcher step.
 *
 * Preview:   npm run wbtc-accumulator:buy:preview     (PREVIEW_MODE=true, OWNER prank on a fork, nothing signed)
 * Broadcast: npm run wbtc-accumulator:buy:broadcast   (Ledger m/44'/60'/46'/0/0; THE HUMAN ONLY)
 */
contract WbtcAccumulatorBuy is StepLockMainnetBase {
    /// @dev Loosest floor accepted: 1% below the live quote. The quote helper caps its tolerance here.
    uint256 public constant MAX_TOLERANCE_BPS = 100;
    uint256 public constant DEFAULT_DEADLINE_SECS = 1800;
    /// @dev Uniswap V3 QuoterV2 on mainnet (== scripts/quote-wbtc-accumulator-buy.js QUOTER_V2).
    address public constant QUOTER_V2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;

    /// @dev Results, read by the fork tests.
    uint256 public lastWbtcOut;
    uint256 public lastQuote;

    struct Before {
        uint256 accUsdc;
        uint256 accWbtc;
        uint256 ownerUsdc;
        uint256 ownerWbtc;
    }

    function run() external {
        console.log("=================================================");
        console.log("  UsdcToWbtcAccumulator buy - MAINNET (story 143)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        bool isPreview = _previewModeFromEnv();
        console.log(isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed)" : "Mode: BROADCAST (Ledger)");
        address buyer = isPreview ? OWNER : _sender();

        (uint256 usdcIn, uint256 minOut, uint256 deadlineSecs) = _inputsFromEnv();
        require(usdcIn > 0, "input: USDC_IN_WEI unset or zero (quote with scripts/quote-wbtc-accumulator-buy.js)");
        require(minOut > 0, "input: MIN_WBTC_OUT_WEI unset or zero - refusing an unprotected swap");
        require(deadlineSecs > 0 && deadlineSecs <= 1 days, "input: DEADLINE_SECS must be in (0, 86400]");

        UsdcToWbtcAccumulator acc = UsdcToWbtcAccumulator(_resolveAccumulator());
        _preflight(acc, buyer);

        uint256 balance = IERC20(USDC).balanceOf(address(acc));
        require(balance > 0, "preflight: the accumulator holds 0 USDC - nothing to buy with");
        require(usdcIn <= balance, "preflight: USDC_IN_WEI exceeds the accumulator's USDC balance");

        uint256 quote = _quote(acc, usdcIn);
        require(quote > 0, "quote: live QuoterV2 quote is zero");
        require(minOut <= quote, "quote: MIN_WBTC_OUT_WEI above the live quote - pool moved, re-quote");
        require(
            minOut >= (quote * (10000 - MAX_TOLERANCE_BPS)) / 10000,
            "quote: MIN_WBTC_OUT_WEI more than MAX_TOLERANCE_BPS (1%) below the live quote - re-quote"
        );
        lastQuote = quote;

        _logPre(acc, buyer, usdcIn, minOut, quote, balance);
        _snapshotOwnerBalances();
        _buy(acc, usdcIn, minOut, deadlineSecs, isPreview);
        if (isPreview) {
            console.log(
                "PREVIEW: nothing broadcast. Run wbtc-accumulator:buy:broadcast with the Ledger, same shell/env."
            );
        }
    }

    function _logPre(
        UsdcToWbtcAccumulator acc,
        address buyer,
        uint256 usdcIn,
        uint256 minOut,
        uint256 quote,
        uint256 balance
    ) internal view {
        console.log("  accumulator         :", address(acc));
        console.log("  buyer               :", buyer);
        console.log("  router              :", acc.router());
        console.log("  poolFee             :", uint256(acc.poolFee()));
        console.log("  USDC balance        :", balance);
        console.log("  WBTC balance        :", IERC20(WBTC).balanceOf(address(acc)));
        console.log("  USDC_IN_WEI         :", usdcIn);
        console.log("  MIN_WBTC_OUT_WEI    :", minOut);
        console.log("  live QuoterV2 quote :", quote);
    }

    function _buy(UsdcToWbtcAccumulator acc, uint256 usdcIn, uint256 minOut, uint256 deadlineSecs, bool isPreview)
        internal
    {
        Before memory b = Before(
            IERC20(USDC).balanceOf(address(acc)),
            IERC20(WBTC).balanceOf(address(acc)),
            IERC20(USDC).balanceOf(OWNER),
            IERC20(WBTC).balanceOf(OWNER)
        );
        uint256 deadline = vm.getBlockTimestamp() + deadlineSecs;
        if (isPreview) vm.startPrank(OWNER);
        else vm.startBroadcast();
        uint256 out = acc.buy(usdcIn, minOut, deadline);
        if (isPreview) vm.stopPrank();
        else vm.stopBroadcast();
        // NO FUNDS TO THE LEDGER: asserted right after the (only) fund-moving transaction, before anything else.
        _ownerInvariant(b, "after the buy tx");
        lastWbtcOut = out;
        _checkPost(acc, b, usdcIn, minOut);
    }

    /// @notice The per-tx OWNER invariant: OWNER's USDC and WBTC EXACTLY unchanged, and nothing in the watched set
    ///         (every step-lock token, the claim NFTs, ETH) credited to OWNER.
    function _ownerInvariant(Before memory b, string memory stage) internal view {
        _assertOwnerBalancesNotIncreased(stage);
        require(IERC20(USDC).balanceOf(OWNER) == b.ownerUsdc, "owner invariant: OWNER USDC balance changed");
        require(IERC20(WBTC).balanceOf(OWNER) == b.ownerWbtc, "owner invariant: OWNER WBTC balance changed");
    }

    function _checkPost(UsdcToWbtcAccumulator acc, Before memory b, uint256 usdcIn, uint256 minOut) internal view {
        uint256 wbtcNow = IERC20(WBTC).balanceOf(address(acc));
        uint256 usdcNow = IERC20(USDC).balanceOf(address(acc));
        require(wbtcNow >= b.accWbtc + minOut, "post: accumulator WBTC delta below the floor");
        require(wbtcNow - b.accWbtc == lastWbtcOut, "post: accumulator WBTC delta != buy() return");
        require(usdcNow == b.accUsdc - usdcIn, "post: accumulator USDC did not fall by exactly usdcIn");
        require(
            IERC20(USDC).allowance(address(acc), acc.router()) == 0, "post: accumulator left a router USDC allowance"
        );
        console.log("  WBTC out (delta)    :", lastWbtcOut);
        console.log("  USDC balance after  :", usdcNow);
        console.log("  WBTC balance after  :", wbtcNow);
    }

    function _preflight(UsdcToWbtcAccumulator acc, address buyer) internal view {
        string memory book = _book();
        require(acc.owner() == OWNER, "preflight: accumulator owner() != OWNER");
        require(acc.primeToken() == _requireBook(book, "USDC"), "preflight: accumulator primeToken != book USDC");
        require(acc.targetToken() == _requireBook(book, "WBTC"), "preflight: accumulator targetToken != book WBTC");
        address router = acc.router();
        require(router.code.length > 0, "preflight: accumulator router has no code");
        address factory = IQuoterV2WB(QUOTER_V2).factory();
        require(
            IUniV3RouterSL(router).factory() == factory,
            "preflight: accumulator router is not on QuoterV2's Uniswap V3 factory - cannot quote its route"
        );
        require(
            IUniV3FactoryWB(factory).getPool(USDC, WBTC, acc.poolFee()) != address(0),
            "preflight: no Uniswap V3 USDC/WBTC pool for the accumulator's poolFee"
        );
        if (router != UNI_V3_ROUTER || acc.poolFee() != WBTC_POOL_FEE) {
            console.log("  NOTE: route differs from the cutover default (SwapRouter v1, 0.3%) - owner changed it");
        }
        require(
            acc.buyerAuthVersion(buyer) == acc.authVersion(),
            "preflight: sender is not an authorised buyer (authVersion)"
        );
    }

    /// @notice The live QuoterV2 quote on the accumulator's own route (same call as the quote helper).
    function _quote(UsdcToWbtcAccumulator acc, uint256 usdcIn) internal returns (uint256 out) {
        (out,,,) = IQuoterV2WB(QUOTER_V2)
            .quoteExactInputSingle(
                IQuoterV2WB.QuoteExactInputSingleParams({
                    tokenIn: USDC, tokenOut: WBTC, amountIn: usdcIn, fee: acc.poolFee(), sqrtPriceLimitX96: 0
                })
            );
    }

    /// @dev The ONE resolver of the accumulator. `virtual` so a fork harness can point it at a fork-deployed one.
    function _resolveAccumulator() internal view virtual returns (address a) {
        a = _bookStepLock(KEY_ACC);
        require(
            a != address(0),
            "preflight: mainnet-addresses.ts UsdcToWbtcAccumulator is the zero placeholder - the step-lock cutover is not patched yet"
        );
        require(a.code.length > 0, "preflight: UsdcToWbtcAccumulator has no code");
    }

    /// @dev The ONE reader of USDC_IN_WEI / MIN_WBTC_OUT_WEI / DEADLINE_SECS. `virtual` for fork harnesses.
    function _inputsFromEnv() internal view virtual returns (uint256 usdcIn, uint256 minOut, uint256 deadlineSecs) {
        usdcIn = vm.envOr("USDC_IN_WEI", uint256(0));
        minOut = vm.envOr("MIN_WBTC_OUT_WEI", uint256(0));
        deadlineSecs = vm.envOr("DEADLINE_SECS", DEFAULT_DEADLINE_SECS);
    }

    function _sender() internal view virtual returns (address) {
        return msg.sender;
    }

    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }
}
