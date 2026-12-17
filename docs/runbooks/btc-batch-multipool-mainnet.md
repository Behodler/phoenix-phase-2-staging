# Runbook: btc-batch-multipool mainnet cutover (phStaging2:151)

The human runs every broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent
broadcasts.

Epic: btc-batch-multipool (yield-claim-nft:057 → phStaging2:150 → **phStaging2:151** → phlimbo-ui:115).
Script: `script/DeployMainnetBtcBatchMultipool.s.sol`. Verifier: `script/VerifyBtcBatchMultipoolMainnet.s.sol`.
Confirmer: `scripts/confirm-btc-batch-multipool-progress.js`. Patcher: `scripts/patch-mainnet-addresses-btc-batch-multipool.js`.
Fork test: `test/BtcBatchMultipool.fork.t.sol`. Off-chain tests: `npm run test:btc-batch-multipool-offchain`.

## What it does

Every transaction is sent by OWNER `0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6`. There are 13 on a fresh run:

| # | Transaction | Why |
|---|---|---|
| 1 | `new MultiPoolerV2(OWNER)` | pools the 3 Uniboosts **and** runs the Bitcoin Buildup BTC buy in one keeper tx |
| 2 | `MultiPoolerV2.setPooler(OWNER)` | OWNER is the single batch caller |
| 3-8 | per UniboostEYE / SCX / FLX: `setAuthorizedPooler(V2, true)`, **then** `setAuthorizedPooler(oldMultiPooler, false)` | targeted revocation (not `incrementAuthVersion`, which would revoke every other pooler too). V2 is authorised before the old one is revoked on each Uniboost, so pooling never has a gap |
| 9 | `UsdcToWbtcAccumulator.setAuthorizedBuyer(V2, true)` | V2 runs the BTC buy row. OWNER's own buyer authorisation is **kept** (the standalone `wbtc-accumulator:buy:*` fallback) |
| 10 | `oldMultiPooler.setPooler(address(0))` | retires the old MultiPooler `0xd1E5...7b51`. It stays deployed and booked under `MultiPooler` |
| 11 | `new BatchNFTMinter(OWNER)` (WbtcBatchNFTMinter) | Bitcoin Buildup batch mints in one tx |
| 12 | `setTokenMinter(NFTMinterV2)` | NFTMinterV2 `0x39Af...E10F` |
| 13 | `setDispatcherIndex(5)` | index 5 = the accumulator |

The batch minter's nudge is **left OFF** (the setters are never called, and `nudgeSize == 0` is asserted). The nudge token may
never equal the USDC payment token. The minter is **not registered with PauserV2** (the human's decision: it is a stateless
helper, and since PauserV2.pause() is permissionless for 1000 EYE, registering it would only add griefing surface). This
matches the Eye/Scx/Flx batch minters (`pauser() == 0`).

**No funds move.** OWNER's USDC, WBTC and every NFTMinterV2 id balance are asserted unchanged, and its ETH non-increasing, after
**every** transaction. The tax-ledger row is gas only.

**PauserV2.** The old MultiPooler was never registered with PauserV2 (it is not Pausable), so it has nothing to deregister
(repo CLAUDE.md, "Cutovers: Deregister Retired Contracts"). The preflight asserts `!PauserV2.isRegistered(oldMultiPooler)`.
MultiPoolerV2 is not Pausable either. The verifier asserts that neither new contract is registered.

## Before you start

1. **Merged and pushed.** `sprint/btc-batch-multipool` (150 + 151) is merged to phStaging2 master and pushed. `lib/yield-claim-nft`
   pins a yield-claim-nft master head that contains 057 (`MultiPoolerV2`).
2. **State check.** The preflight refuses anything unexpected: the book must match the pinned addresses, each Uniboost must be
   owned by OWNER with `authVersion == 1`, unpaused, and must authorise the old MultiPooler. The accumulator must be owned by
   OWNER with `authVersion == 1`, OWNER an authorised buyer, and `NFTMinter.configs(5).dispatcher == accumulator`. The old
   MultiPooler's `pooler()` must be OWNER (or 0 on a resume).
3. **Gas.** OWNER needs about `5M gas x BTC_BATCH_MULTIPOOL_GAS_PRICE_WEI x 1.2` of ETH. The preview prints `ETH_BUDGET|`. A
   fresh run measured about 3.5M gas on the fork (13 transactions).
4. **Preview against the live chain** (read-only, an OWNER prank on a fork; nothing is signed and no progress is written):

   ```bash
   npm run btc-batch-multipool:preview
   ```

   It must end with `Transactions sent (or simulated): 13`, `OWNER invariant checks: 13` and `final: OWNER invariant OK`.

## Broadcast (the human only)

```bash
BTC_BATCH_MULTIPOOL_GAS_PRICE_WEI=<wei, >= 2x basefee> npm run btc-batch-multipool:broadcast
```

The key chains:

1. `scripts/backup-mainnet-addresses.js` (a timestamped copy of the book);
2. the forge broadcast (`BTC_BATCH_MULTIPOOL_BROADCAST=true`). It writes `server/deployments/progress.btc-batch-multipool.1.json`
   in forge's local pass, recording each CREATE's address and nonce as `pending`;
3. `confirm-btc-batch-multipool-progress.js`: success receipts for every CREATE and CALL, plus live code, then `completed`;
4. `patch-mainnet-addresses-btc-batch-multipool.js`: behind an on-chain gate (the full end state), it fills **only** the
   `MultiPoolerV2` and `WbtcBatchNFTMinter` zero placeholders in `mainnet-addresses.ts`. It is idempotent, and a COLLIDE with any
   other non-zero value writes nothing. `MultiPooler` (old) keeps its key and value. The key set is re-checked against
   `ContractAddresses`;
5. `npm run btc-batch-multipool:verify`;
6. **always** `scripts/ledger-record.js DeployMainnetBtcBatchMultipool.s.sol 1`, with
   `LEDGER_NOTE='btc-batch-multipool cutover: deploy MultiPoolerV2 + WbtcBatchNFTMinter, pooler auth swap, no token flow, gas only'`
   (override with `LEDGER_NOTE=...`).

**Resume.** If the broadcast stops partway, run the same key again. Recorded CREATEs are adopted from the progress file, and
completed steps are skipped (each is checked on-chain). If a recorded CREATE has no code, the script refuses: while OWNER's
nonce has not passed it, the deploy may be pending (wait); once it has passed, the deploy never landed (remove that entry and
re-preview). Never delete the progress file to "start again": a book or progress entry is the double-deploy guard.

## Verify

```bash
npm run btc-batch-multipool:verify
```

Read-only. It asserts that MultiPoolerV2 has `owner() == pooler() == OWNER`. Per Uniboost, `poolerAuthVersion(V2) == authVersion`,
`poolerAuthVersion(old) == 0` and `authVersion == 1`. On the accumulator, `buyerAuthVersion(V2)` and `buyerAuthVersion(OWNER)`
equal `authVersion`, and `authVersion == 1`. The old MultiPooler has `pooler() == 0`. WbtcBatchNFTMinter has owner OWNER,
`tokenMinter() == NFTMinterV2`, `dispatcherIndex() == 5`, nudge 0 and `pauser() == 0`, is unpaused, and is not registered
with PauserV2.

## After the broadcast

1. **Commit** `server/deployments/mainnet-addresses.ts`, `progress.btc-batch-multipool.1.json`, `ledger/transactions.csv` and
   the broadcast artifacts.
2. **UI book (manual).** Copy the two filled addresses into phlimbo-ui's mainnet address book by hand. The mainnet UI address
   swap is never a story. phlimbo-ui:115 reads `MultiPoolerV2` and `WbtcBatchNFTMinter`, and the zero keys fall back safely
   until the copy is made. No hooks publish is needed: story 150 published the MultiPoolerV2 ABI in hooks 0.29.1.
3. **Keeper.** `npm run uniboost:multipool:preview`, then `uniboost:multipool:broadcast`. These now resolve MultiPoolerV2 from the
   book. Before the patch they refuse the zero placeholder.

## Rollback and kill switches (all OWNER txs, each independent)

- Stop V2 batching: `MultiPoolerV2.setPooler(address(0))`.
- Remove V2 from a Uniboost: `Uniboost.setAuthorizedPooler(V2, false)` (on each of EYE/SCX/FLX).
- Remove V2 as a BTC buyer: `UsdcToWbtcAccumulator.setAuthorizedBuyer(V2, false)`. OWNER can still buy through
  `wbtc-accumulator:buy:*`.
- Re-enable the old MultiPooler: `oldMultiPooler.setPooler(OWNER)`, then `Uniboost.setAuthorizedPooler(old, true)` on each Uniboost.
  Point the `MultiPooler` usage back by hand; no npm key targets the old pooler any more.
- Batch minter: it holds no funds and is permissionless. To stop it, call `setDispatcherIndex(0)` or
  `setTokenMinter(address(0))`, either of which disables `batchMint`. It has no pauser by design.
- Emergency, every pooler at once: `Uniboost.incrementAuthVersion()` (also revokes OWNER), or
  `UsdcToWbtcAccumulator.incrementAuthVersion()` (also revokes OWNER's buyer).
