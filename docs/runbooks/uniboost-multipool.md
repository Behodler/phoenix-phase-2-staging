# Runbook: Uniboost multipool + Bitcoin Buildup buy (phStaging2:150, V2 rows phStaging2:155)

The human runs the broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent broadcasts.

Script: `script/UniboostMultiPool.s.sol`. Ledger note: `scripts/uniboost-multipool-ledger-note.js`.
Contract: `MultiPoolerV2` (yield-claim-nft:057), book key `MultiPoolerV2`.

## What it does

One OWNER transaction, `MultiPoolerV2.execute(PoolCall[] pools, BuyCall[] buys)`:

1. **Pool rows**: V1 EYE / SCX / FLX (NFTMinter indices 1/2/3, book keys `UniboostEYE` / `UniboostSCX` /
   `UniboostFLX`) and, since story 155, V2 EYE / SCX / FLX (indices 8/9/10, book keys `UniboostEYEV2` /
   `UniboostSCXV2` / `UniboostFLXV2`). Each Uniboost zaps its retained USDC into its target/WETH UniV2 pair. The LP
   stays on the Uniboost. See "V2 rows and the final V1 pool" below.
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
| `UNIBOOST_POOL_EYE_USDC` / `_SCX_USDC` / `_FLX_USDC` | whole balance | V1 rows (1/2/3). 0 skips the row; above the balance is refused |
| `UNIBOOST_POOL_EYE_V2_USDC` / `_SCX_V2_USDC` / `_FLX_V2_USDC` | whole balance | V2 rows (8/9/10, story 155). 0 skips the row; above the balance is refused |
| `UNIBOOST_POOL_BTC_USDC` | accumulator's whole USDC balance | 0 skips the BTC row; above the balance is refused |
| `UNIBOOST_POOL_BTC_MIN_USDC` | 10000000 (10 USDC, about 1 mint) | below it the BTC row is skipped and the script logs how much is waiting; must be at least 1 USDC, 0 is refused |
| `UNIBOOST_POOL_GAS_PRICE_WEI` | 0.3 gwei | broadcast only |

The script reverts only when every pool row and the BTC row are skipped.

## Steps

1. Preview: `npm run uniboost:multipool:preview`. Check each row's amounts, quotes and floors, and whether the BTC
   row was included or skipped.
2. Broadcast: `npm run uniboost:multipool:broadcast` (Ledger). Or run the whole chain with
   `npm run pool-and-buyback:broadcast`.

## V2 rows and the final V1 pool (phStaging2:155, epic protocol-nft-v2)

The protocol-nft-v2 cutover (phStaging2:156, broadcast by the human) registers three V2 Uniboosts at indices 8/9/10
and Ratchet V2 at index 11, and disables V1 minting on 1/2/3. After it, new USDC lands on the V2 Uniboosts. The
script handles every stage of that without a code change:

| State | V1 rows (1/2/3) | V2 rows (8/9/10) |
|---|---|---|
| Before the cutover (V2 book keys are zero placeholders) | pooled while they hold USDC | **skipped**: "not deployed yet" |
| Cutover broadcast, patcher not yet run (keys still zero) | pooled while they hold USDC | **skipped**: "not deployed yet" |
| Keys filled but the index not registered (`nextIndex() <= index`) | as above | **skipped**: "index not registered" |
| After the cutover | pooled while they hold USDC (a disabled index does not block `pool()`) | pooled when they hold USDC |

- **The final V1 pool.** At planning, V1 EYE and SCX held 0 USDC and V1 FLX held 11.157 USDC (fork block 26,663,800:
  11,156,795 USDC units). Run the script (preview, then broadcast) before **or** after the cutover: FLX's row pools
  that USDC and the V1 rows then stay empty for good. An empty row (balance 0) is skipped **before** its pooling
  preflight (owner, paused, MultiPoolerV2 authorisation), so a retired, emptied V1 Uniboost can never block the run,
  even if its MultiPoolerV2 authorisation is later revoked. 156's runbook places this step in the cutover sequence.
- **Residuals.** A row whose simulated `pool()` reverts (for example dust the pair cannot take) is skipped and logged
  as `SKIPPED (simulated pool() reverted - residual USDC stays on the dispatcher)` with the amount left. The other rows
  still run. The residual stays on the dispatcher; it is never rescued, and never sent to OWNER.
- **V1 LP stays put (D3).** The protocol-owned LP on the V1 Uniboosts (about EYE 143.1, SCX 3.78, FLX 206.5) stays on
  the dispatchers. This epic does not rescue it.
- **Ratchet V2 is never a pool row (D1).** On mainnet it is a `RatchetTreasurySplit`, not a Uniboost: 60% of each mint
  goes to the nudge pot, 40% to the treasury Safe, and nothing is retained. It has no row, no pooler and nothing to
  pool. (Local and Sepolia first deploy a stock Uniboost with `donationSplit = 100` there, then swap the splitter in.)
  The script refuses, by address, any pool-row dispatcher equal to the book's `RatchetTreasurySplit` or to the live
  index-11 dispatcher. It also **refuses** (reverts, not skips) any pool-row dispatcher with `donationSplit() == 100`,
  or equal to the book's `UniboostRatchetV2`. If you see that revert, the book or the cutover wiring is wrong: stop and
  investigate.
- **Mismatched keys are refused.** Once an index 8/9/10 is registered, its book key must equal
  `NFTMinter.configs(index).dispatcher`. A non-zero key that does not match reverts.
- **Ledger note.** `scripts/uniboost-multipool-ledger-note.js` names V2 rows "EYE V2" / "SCX V2" / "FLX V2" from the
  exact book keys (never confusing them with V1), skips zero placeholders, and never names Ratchet V2 as a pool row.

## The MultiPoolerV2 book key (151 is broadcast)

The human broadcast phStaging2:151 and its patcher filled the book's `MultiPoolerV2` (`0x6a9E...8fbE`). The script
still refuses a zero placeholder or a key with no code, and never falls back to the old `MultiPooler`
(`0xd1E5...7b51`). If it ever refuses, use `wbtc-accumulator:buy:*` for the BTC buy (see
`docs/runbooks/wbtc-accumulator-buy.md`) and leave the Uniboost USDC waiting.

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
the threshold. Since story 154, DeployMocks Phase 11.23 also wires the V2 Uniboosts (8/9/10) and Ratchet V2 (11) and
writes their keys to `local-addresses.ts`, so the local preview covers the V2 rows: mint a few index-8/9/10 NFTs to
give them USDC to pool.

## Kill switches

`MultiPoolerV2.setPooler(address(0))`; each Uniboost's (V1 or V2) `incrementAuthVersion()`; the accumulator's
`incrementAuthVersion()` (this also de-authorises OWNER's standalone buys) or `setAuthorizedBuyer(MultiPoolerV2, false)`.
