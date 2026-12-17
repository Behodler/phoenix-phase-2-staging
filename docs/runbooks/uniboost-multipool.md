# Runbook: Uniboost multipool + Bitcoin Buildup buy (phStaging2:150)

The human runs the broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent broadcasts.

Script: `script/UniboostMultiPool.s.sol`. Ledger note: `scripts/uniboost-multipool-ledger-note.js`.
Contract: `MultiPoolerV2` (yield-claim-nft:057), book key `MultiPoolerV2`.

## What it does

One OWNER transaction, `MultiPoolerV2.execute(PoolCall[] pools, BuyCall[] buys)`:

1. **Pool rows** (EYE / SCX / FLX, NFTMinter indices 1/2/3). Each Uniboost zaps its retained USDC into its
   target/WETH UniV2 pair. The LP stays on the Uniboost.
2. **BTC row** (Bitcoin Buildup, NFTMinter index 5). `UsdcToWbtcAccumulator.buy` swaps the accumulator's USDC for
   WBTC on Uniswap V3 (its own `router()` / `poolFee()`). The WBTC stays on the accumulator.

Pool rows always run before the buy. The V2 pairs and the V3 USDC/WBTC pool share no pool, so neither leg's quote
depends on the other. The batch is all-or-nothing.

The script quotes everything itself on the fork, seconds before signing. Pool rows are simulated row by row. The BTC
row is quoted with Uniswap QuoterV2 (book key `UniswapV3QuoterV2`) and its buy is simulated too. Every floor is
`quote * (10000 - UNIBOOST_POOL_TOLERANCE_BPS) / 10000`.

Nothing moves through OWNER. The script asserts that OWNER's USDC and WBTC are exactly unchanged after the transaction
and that its ETH did not rise. The tax-ledger row is gas only. Its note lists the USDC pooled, the LP minted, and the
USDC sold for WBTC (decoded from the accumulator's `Bought` event).

## Inputs

| Env | Default | Meaning |
|---|---|---|
| `UNIBOOST_POOL_TOLERANCE_BPS` | 50 | 1..100, applies to every row |
| `UNIBOOST_POOL_EYE_USDC` / `_SCX_USDC` / `_FLX_USDC` | whole balance | 0 skips the row; above the balance is refused |
| `UNIBOOST_POOL_BTC_USDC` | accumulator's whole USDC balance | 0 skips the BTC row; above the balance is refused |
| `UNIBOOST_POOL_BTC_MIN_USDC` | 10000000 (10 USDC, about 1 mint) | below it the BTC row is skipped and the script logs how much is waiting; must be at least 1 USDC, 0 is refused |
| `UNIBOOST_POOL_GAS_PRICE_WEI` | 0.3 gwei | broadcast only |

The script reverts only when every pool row and the BTC row are skipped.

## Steps

1. Preview: `npm run uniboost:multipool:preview`. Check each row's amounts, quotes and floors, and whether the BTC
   row was included or skipped.
2. Broadcast: `npm run uniboost:multipool:broadcast` (Ledger). Or run the whole chain with
   `npm run pool-and-buyback:broadcast`.

## The window between story 150 merging and the 151 broadcast

Story 150 repoints the script at `MultiPoolerV2`, but the mainnet book's `MultiPoolerV2` (and `WbtcBatchNFTMinter`)
stay **zero placeholders** until the human broadcasts phStaging2:151 (`btc-batch-multipool:broadcast`) and its
patcher fills them. In that window:

- `uniboost:multipool:*` **refuses to run** ("address book MultiPoolerV2 is the zero placeholder"), so
  `pool-and-buyback:*` stops after the buyback step.
- The old `MultiPooler` (`0xd1E5...7b51`) is still live and still authorised on the Uniboosts, but no npm key
  targets it any more.
- Use `wbtc-accumulator:buy:*` for the BTC buy (see `docs/runbooks/wbtc-accumulator-buy.md`). Leave the Uniboost USDC
  waiting until 151 is broadcast, or broadcast 151 first.

## Retiring the old MultiPooler (done by 151)

151 sets `setAuthorizedPooler(MultiPooler, false)` on each Uniboost and `MultiPooler.setPooler(address(0))`. The old
MultiPooler was **never registered on any Pauser** (PauserV2 or V1), so there is nothing to deregister (CLAUDE.md
"Cutovers: Deregister Retired Contracts"). It stays deployed and keeps its book key.

## Anvil

After `npm run dev`, DeployMocks Phase 11.22 deploys and wires `MultiPoolerV2`, retires the old MultiPooler, deploys
the index-5 `WbtcBatchNFTMinter` and gives the mock V3 router a USDC -> WBTC rate.
`npm run uniboost:multipool:preview:local` previews the batch against the anvil with no signing. On anvil the
router/QuoterV2 factory check is skipped (the mocks have no factory), and OWNER is the DeployMocks deployer. The BTC
row needs at least `UNIBOOST_POOL_BTC_MIN_USDC` on the accumulator: mint a few Bitcoin Buildup NFTs first, or lower
the threshold.

## Kill switches

`MultiPoolerV2.setPooler(address(0))`; each Uniboost's `incrementAuthVersion()`; the accumulator's
`incrementAuthVersion()` (this also de-authorises OWNER's standalone buys) or `setAuthorizedBuyer(MultiPoolerV2, false)`.
