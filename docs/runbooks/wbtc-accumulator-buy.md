# Runbook: WBTC accumulator buy (phStaging2:143)

The human runs the broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent broadcasts.

Design: `docs/NudgeLock/step-lock-plan.md` §3.4 "Operating the buy" (route and tolerance in §5).
Script: `script/WbtcAccumulatorBuy.s.sol`. Quote helper: `scripts/quote-wbtc-accumulator-buy.js`.

## What it does

After the step-lock cutover, index-5 ("Bitcoin Buildup") mints leave USDC on `UsdcToWbtcAccumulator`. One
transaction, `accumulator.buy(usdcIn, minWbtcOut, deadline)`, swaps that USDC for WBTC on Uniswap V3, using the
accumulator's own `router()` and `poolFee()` (SwapRouter v1 and the 0.3% USDC/WBTC pool at cutover). The WBTC stays
on the accumulator. Nothing is sent to OWNER: the script asserts OWNER's USDC and WBTC are exactly unchanged after
the transaction. `treasuryRecipient` is unset, so the WBTC cannot leave until the owner deliberately picks a
destination.

## Normally covered by the multipool batch (story 150)

Since phStaging2:150, `uniboost:multipool:*` (and therefore `pool-and-buyback:*`) runs this same buy as its
**BTC row**, inside the one `MultiPoolerV2.execute` transaction that pools the Uniboosts. Once the human has broadcast
phStaging2:151 (MultiPoolerV2 deployed, authorised as a buyer here, book key patched), prefer that: one Ledger
signature covers both. See `docs/runbooks/uniboost-multipool.md`.

This standalone key stays as the **fallback**: OWNER keeps its buyer authorisation on the accumulator. Use it

- in the window between story 150 merging and the 151 broadcast, when `uniboost:multipool:*` refuses to run because
  the mainnet `MultiPoolerV2` key is still the zero placeholder;
- when you want to buy without pooling, or with a different amount or tolerance from the multipool run.

## Before the first buy

- The step-lock cutover (`npm run step-lock:broadcast`, phStaging2:142) must be broadcast and patched. Until then
  the book key `UsdcToWbtcAccumulator` is the zero placeholder and both the quote helper and the script refuse.
- OWNER must be an authorised buyer at the accumulator's current `authVersion`. The cutover authorises it.

## Cadence

**Batch weekly.** Each NFT adds only about $11 of USDC, so a buy per mint would waste gas. Once a week, or when the
balance is worth the gas, is enough.

## Steps

1. **Preview first, every time:**

   ```bash
   npm run wbtc-accumulator:buy:preview
   ```

   The key runs the quote helper (Uniswap QuoterV2, `eth_call` only), then a forge dry run with an OWNER prank on a
   fork. Nothing is signed. Check the logged quote, the floor, and the WBTC delta.

2. **Broadcast (the human, Ledger):**

   ```bash
   npm run wbtc-accumulator:buy:broadcast
   ```

   The key quotes again, seconds before forge, broadcasts at `WBTC_BUY_GAS_PRICE_WEI` (default 0.3 gwei, legacy),
   then runs the tax-ledger recorder. The ledger row is gas only, because the USDC and WBTC move between the
   accumulator and the pool. You can add `LEDGER_NOTE='USDC -> WBTC inside the protocol accumulator, gas only'`.

## Inputs

| Variable | Default | Meaning |
|---|---|---|
| `WBTC_BUY_USDC` | `all` | USDC (6 dp) to sell, or the accumulator's whole balance |
| `WBTC_BUY_TOLERANCE_BPS` | `50` | Floor below the live quote, integer 1..100. Never above 100 (1%) |
| `WBTC_BUY_GAS_PRICE_WEI` | `300000000` | Broadcast only |

E.g. `WBTC_BUY_USDC=2000000000 WBTC_BUY_TOLERANCE_BPS=30 npm run wbtc-accumulator:buy:preview`.

## When it refuses

- **Floor above the quote, or more than 1% below it.** The pool moved between the quote and the run. Run the key
  again: it re-quotes.
- **Zero placeholder.** The cutover has not been patched yet.
- **Sender is not an authorised buyer.** The `authVersion` was bumped, or the buyer was revoked. Re-authorise it
  with `setAuthorizedBuyer` if that was not deliberate.
- **Swap reverts with too little output.** A trade landed between the quote and the broadcast. Run it again.

## Kill switch

`accumulator.incrementAuthVersion()` de-authorises every buyer at once. `buy` is deliberately not pause-gated.
