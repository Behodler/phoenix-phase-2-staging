# Runbook: protocol-nft-v2 mainnet cutover (phStaging2:156, Ratchet V2 treasury split by phStaging2:161)

Epic protocol-nft-v2 (phStaging2:152 to 156). Design: `docs/2026-12-19-protocol-nft-v2-and-ratchet-v2-plan.md`.
Pricing and inflation guards: `docs/protocol-nft-v2-lock-pricing-model.md` (phStaging2:152).
Script: `script/DeployMainnetProtocolNftV2.s.sol`. Verifier: `script/VerifyProtocolNftV2Mainnet.s.sol`.
Fork test: `test/ProtocolNftV2.fork.t.sol`. Off-chain test: `npm run test:protocol-nft-v2-offchain`.

**Only the human broadcasts.** No story or agent ever runs `protocol-nft-v2:broadcast`.

## What it does

Every transaction is sent by OWNER `0xCad1…D0B6` (the Ledger). In order:

1. **Preflight** (no tx). The book matches the pinned addresses. `NFTMinterV2.nextIndex() == 8`. Indices 1/2/3 (V1 EYE /
   SCX / FLX Uniboosts) are enabled at 2 bp, wired to the lockable minter through NudgeStreamerV2 at split 50, and
   authorise MultiPoolerV2. Indices 6 and 7 are disabled. The (lockable minter, USDC) stream exists and USDC is
   whitelisted. StepLockGate is enabled with `maxPriceSpreadBps 10`, `maxReservedSteps 10`, `relockCooldownHours 1`, and
   accepts exactly 1/2/3 among 1..11. The Eye/Scx/Flx batch minters are OWNER's, nudgeless, at 1/2/3. The live
   MintPageView's constructor arguments match the pins. The index-4 hook ratio is `<= discountPercent`. Live V1 prices
   are logged (`LIVE_PRICE|`). The treasury `0xB6B021c0df82Fb07E33bc58E2f844B04D1cB478D` is a Safe: it has code,
   `getThreshold() >= 2`, OWNER is not a signer, and USDC has not blacklisted it. The config block refuses unset values.
   ETH budget check.
2. **Deploy + wire** EYE V2, SCX V2, FLX V2 (stock `Uniboost` built from the V1 counterpart's prime, router, target pool
   and target token). Each gets `setMinter(NFTMinterV2)`, `setRecipient(lockable minter)`,
   `setNudgeStreamer(NudgeStreamerV2)` and `setDonationSplit(50)`. Then **Ratchet V2**, a
   `RatchetTreasurySplit(USDC, OWNER)`: the same minter, recipient and streamer, then `setTreasury(<the Safe>)` and
   `setNudgeSplit(60)`. Every Ratchet V2 mint sends **60% to the nudge pot and 40% to the treasury Safe**, from the
   first one. Metadata is copied from V1 only when it differs. V1 metadata is empty on mainnet, so no `setMetadata` tx is
   sent. **No `setHook`**: each keeps the `DefaultDispatchHook` its constructor created.
3. `setAuthorizedPooler(MultiPoolerV2, true)` on the three V2 Uniboosts. Ratchet V2 has no pooler: it retains nothing.
4. `registerDispatcher`: 8 EYE V2, 9 SCX V2, 10 FLX V2, at each V1 counterpart's live price and 2 bp; 11 Ratchet V2 at
   the lowest of the three live V1 prices and 1 bp (`START_PRICE|`). The splitter's treasury, split, minter, recipient and
   streamer are asserted again just before 11 is registered, so 11 is never mintable at another split.
5. `StepLockGate.setAcceptedIndex(8..11, true)`. The gate is **never** disabled or re-enabled. With the live spread
   near 120 bp against `maxPriceSpreadBps 10`, `enable()` would revert.
6. Batch minters: Eye/Scx/Flx batch minters `setDispatcherIndex(8/9/10)`. Their addresses, and so the UI keys, stay the
   same. A new nudgeless `RatchetV2BatchNFTMinter` (index 11, not on PauserV2). The old `RatchetBatchNFTMinter` (index 7,
   nudge 40) is left untouched.
7. A new `MintPageView` (story 153, rows 8-11 at offsets 39/45/51/57) with the live view's constructor arguments, then
   `ViewRouter.setPage(keccak256("mint"), view)`.
8. **Last:** `setDispatcherDisabled(1/2/3, true)`. By then 8-11 are mintable, accepted on the gate, batch-mintable and
   routed on the mint page, so a protocol token is always mintable.

Fresh run: **43 transactions** (6 CREATEs, 37 calls), about 21.1M gas measured on the fork.

**No funds move.** OWNER's ETH (must not rise), USDC, WBTC, phUSD and every NFTMinterV2 id 0..11 are asserted unchanged
after **every** transaction. The treasury Safe's USDC is asserted unchanged over the whole run.

**V1 stays live for holders.** The V1 stakers (UniboostStakerEYE/SCX/FLX) and the V1 mint-debt hooks are untouched and
stay registered on PauserV2, so V1 holders still claim and exit. `burn` ignores `disabled`, so V1 NFTs keep Bonfire and
the lock (indices 1/2/3 stay accepted on StepLockGate).

**PauserV2: nothing to do.** Uniboosts have no `pauser()` / `setPauser` (`pause()` is onlyMinter, reached through
NFTMinterV2's own pause). None of the V1 Uniboosts, V1 hooks or the ratchet dispatcher are in
`PauserV2.getPausableContracts()`, so nothing is retired from PauserV2 and the new dispatchers cannot join it. The
new batch minter stays off PauserV2, as the Eye/Scx/Flx/Wbtc batch minters do. Design §5.2 therefore does not apply.
The repo's "deregister retired contracts" rule is satisfied vacuously: the V1 Uniboosts were never registered, and the
V1 stakers that are registered stay live.

**No streams are registered.** `registerStream` would reset the live (lockable, USDC) stream window. The preflight
asserts the stream exists instead.

## Treasury prerequisites (all UNRESOLVED as of 2027-01-01)

The split is part of the cutover, so these now gate the **whole** broadcast, not just a later swap. They are the human's.
No story or agent may mark them as met.

1. **UNRESOLVED: board resolution and adviser's answer.** A board resolution recording the treasury Safe, and the
   adviser's answer on fee versus distribution.
2. **UNRESOLVED: mint-page disclosure.** The mint page must say that a share of the Ratchet V2 price funds development.
3. **UNRESOLVED: fresh script audit of `protocol-nft-v2:broadcast`.** It was last audited at `86702b3` (run 76), before
   phStaging2:159 and 161. yield-claim-nft:059 is also unaudited (last yield-claim-nft audit `bcdff4c`).
4. **UNRESOLVED (suggested): one test transaction out of the Safe.** It had never executed one at planning (nonce 0). The
   destination must never be OWNER.

## Before you start

1. **Merged and pushed.** `sprint/protocol-nft-v2` (152-156), `sprint/broadcast-resume-guard` (159, 160) and
   `sprint/cutover-treasury-split` (161) are merged to phStaging2 master and pushed. No submodule bump is needed:
   `lib/yield-claim-nft` `65bdec5` has `RatchetTreasurySplit` with the yield-claim-nft:059 sink guard, and
   `lib/nft-staking` has `StepLockGate.setAcceptedIndex`.
2. **Script audit (design §5.8).** Run the cutover through the script-audit pipeline before broadcasting (story-batch
   audit link `as [phStaging2:protocol-nft-v2:broadcast]`, or `/audit-script` in `~/code/audits`). Resolve or accept
   every finding first. An audit older than phStaging2:161 does not count (see *Treasury prerequisites*).
3. **Price sign-off.** Read the CONFIG BLOCK at the top of `ProtocolNftV2MainnetBase`. The default
   (`PRICES_FROM_LIVE_V1 = true`) is D2, which phStaging2:152 confirmed, so no extra sign-off is needed. To use any other
   price, set `PRICES_FROM_LIVE_V1 = false` and every `PRICE_OVERRIDE_*`. Zero overrides are refused. Record the sign-off.
4. **Gas.** OWNER needs about `25M gas x PROTOCOL_NFT_V2_GAS_PRICE_WEI x 1.2` of ETH (0.009 ETH at 0.3 gwei). The preview
   prints `ETH_BUDGET|`.
5. **Preview against the live chain** (read-only: an OWNER prank on a fork; nothing is signed, no progress is written):

   ```bash
   npm run protocol-nft-v2:preview
   ```

   It must end with `Transactions sent (or simulated): 43`, `OWNER invariant checks: 43` and `final: OWNER invariant OK`.
   Check the `TREASURY|`, `LIVE_PRICE|` and `START_PRICE|` lines.
6. **Announce (design §5.9), before or on the disable date.** Existing V1 holders learn about the change through social
   media, not the product. The post should cover:
   - the date V1 EYE / SCX / FLX minting is disabled (the broadcast date);
   - that every accrued V1 staking reward is honoured: V1 stakers keep claiming and can exit as before;
   - the new uses for V1 **and** V2 NFTs: burning on the Bonfire, and locking on StepLockGate;
   - that the new V2 EYE / SCX / FLX and Ratchet V2 NFTs are not stakeable (they accrue no phUSD mint debt).

## Broadcast (the human only)

```bash
PROTOCOL_NFT_V2_GAS_PRICE_WEI=<wei, >= 2x basefee> npm run protocol-nft-v2:broadcast
```

The key chains:

1. `scripts/backup-mainnet-addresses.js` (a timestamped copy of the book);
2. the forge broadcast (`PROTOCOL_NFT_V2_BROADCAST=true`). It writes `server/deployments/progress.protocol-nft-v2.1.json`
   in forge's local pass, before anything is signed: each **planned** CREATE's address and nonce (`pending`), the start
   prices used, and the **planned** steps. `configSteps` and `stage` are that plan, not proof that a transaction was sent
   or landed. The script refuses to start while OWNER has any transaction in flight;
3. `confirm-protocol-nft-v2-progress.js`: every CREATE in `run-latest.json` must be a recorded contract with a success
   receipt (the three `Uniboost` CREATEs are matched by address), every CALL must succeed, and every recorded address
   must have live code. Then `completed`;
4. `patch-mainnet-addresses-protocol-nft-v2.js`: behind an on-chain gate (V2 Uniboosts and the splitter wired,
   registered at 8-11 and accepted; the splitter's treasury the Safe and its `nudgeSplit` 60; RatchetV2BatchNFTMinter at
   11, nudgeless, off PauserV2; V1 1/2/3 disabled), it fills **only** the `UniboostEYEV2`, `UniboostSCXV2`,
   `UniboostFLXV2`, `RatchetTreasurySplit` and `RatchetV2BatchNFTMinter` zero placeholders. `UniboostRatchetV2` stays
   zero: that contract is never deployed on mainnet. It is idempotent, and a COLLIDE with any other non-zero value
   writes nothing. The V1 keys and the Eye/Scx/Flx batch-minter keys must keep their values. The key set is re-checked
   against `ContractAddresses`. The new MintPageView has no book key: ViewRouter resolves it;
5. `npm run protocol-nft-v2:verify`;
6. `scripts/ledger-record.js DeployMainnetProtocolNftV2.s.sol 1`, even when step 3, 4 or 5 fails, but **not when forge
   itself exits non-zero**: it is chained after forge with `&&`, so a partial broadcast skips it (record it by hand, see
   Resume). It runs with
   `LEDGER_NOTE='protocol-nft-v2 cutover: deploy V2 Uniboosts + RatchetTreasurySplit (Ratchet V2, 60% nudge pot / 40% treasury Safe), register idx 8-11, accept on StepLockGate, repoint batch minters, MintPageView, disable V1 1/2/3, no token flow, gas only'`
   (override with `LEDGER_NOTE=...`).

## Resume after a partial broadcast

If the broadcast stops partway (a rejected signature, a dropped RPC, a closed terminal), do this in order.

**1. Record the transactions that did land, BEFORE resuming.** The ledger recorder did not run, and it reads only
`broadcast/DeployMainnetProtocolNftV2.s.sol/1/run-latest.json`, which the resume overwrites. `RPC_MAINNET` must be set.

- If `run-latest.json` already holds the receipts (its `receipts` array lists the mined transactions), this also fills in
  the function and contract names:

  ```bash
  LEDGER_NOTE="protocol-nft-v2 cutover, partial run" node scripts/ledger-record.js DeployMainnetProtocolNftV2.s.sol 1
  ```

- Otherwise pass the mined hashes, taken from the `transactions[].hash` fields of the same file:

  ```bash
  npm run ledger:record -- --tx <hash> --tx <hash> --note "protocol-nft-v2 cutover, partial run"
  ```

  List only mined transactions: if one hash has no receipt, nothing from that call is recorded.

The recorder exits 0 even when it fails, so read its output: it must print `ledger: N new row(s)`, not
`FAILED TO RECORD`. Rows are de-duplicated by transaction hash, so repeating it is safe.

**2. Run the same key again** (`protocol-nft-v2:preview` first, if you like). Nothing needs editing. Each step is checked
on-chain and skipped when done. A recorded CREATE that has code is adopted (`ADOPTED|`). One with no code was planned but
never landed, so it is ignored (`IGNORED|`) and redeployed, and the progress file is rewritten with its new address and
nonce.

**3. If it refuses**, the message says which case it is:

| Message | Meaning | What to do |
|---|---|---|
| `OWNER has a transaction in flight at nonce N` | OWNER's pending nonce is above the fork's confirmed nonce: a transaction is in the mempool, or was mined seconds ago | Wait for nonce N to be mined, or replace it from the Ledger, then re-run |
| `The RPC is lagging` | The RPC's pending nonce is below the confirmed one | Retry, or use another RPC |
| `NO CODE, but the address book already holds it` or `NO CODE, but the confirmer saw it live` | The contract was live before, so the RPC is probably stale or wrong | Retry, or use another RPC. If it persists, stop and investigate |
| `end state: RatchetTreasurySplit ... RETUNE` or `... KILL SWITCH` | The live splitter no longer has the pinned treasury or split. Nothing was sent | See *Changing the Ratchet V2 split* |
| `NO CODE, but it has no createNonce` or `NO CODE, but its address is not the one OWNER's createNonce gives` | The script did not write that entry: the progress file was changed | Restore the file as the script wrote it |

A broadcast checks the nonce on every run, first run included. A preview checks it only when a recorded CREATE has no
code.

**The splitter is never rewired after registration.** Once index 11 holds the splitter, a re-run sends nothing to it, so
it cannot undo a retune or a kill switch. Before registration, a resume sends whichever setters are missing.

**Never delete the progress file** to "start again", and never edit it by hand. A book or progress entry is the
double-deploy guard, and an index in 8..11 registered to an unrecorded dispatcher is refused.

## Verify

```bash
npm run protocol-nft-v2:verify
```

Read-only. It asserts the full end state, including the four inflation guards of `docs/protocol-nft-v2-lock-pricing-model.md`
§5:

- V2 Uniboosts: owner OWNER, minter NFTMinterV2 (read from storage slot 1, since there is no getter), recipient lockable
  minter, streamer NudgeStreamerV2, `donationSplit` 50, hook codehash == `DefaultDispatchHook`, MultiPoolerV2 authorised.
- Ratchet V2 (`RatchetTreasurySplit`): the same owner, minter, recipient, streamer and hook; prime USDC; treasury the
  pinned Safe and not OWNER; `nudgeSplit` 60; not paused.
- The (lockable minter, USDC) stream is registered on NudgeStreamerV2 and USDC is whitelisted on the lockable minter.
- NFTMinterV2: configs 8-11 are those dispatchers, growth 2/2/2/1 bp, enabled, price in the sane band; `nextIndex == 12`;
  `configs(1/2/3/7).disabled`.
- StepLockGate: accepts exactly 1, 2, 3, 8, 9, 10, 11; 7 not accepted; still enabled; parameters unchanged.
- Batch minters at 8/9/10/11, nudgeless; ViewRouter `mint` page is the new view and rows 8-11 read non-zero prices.
- Index-4 hook ratio `<=` lockable minter `discountPercent`.
- OWNER holds no id 8-11.

It also logs each V1 Uniboost's unpooled USDC (`V1_RESIDUAL|`).

`WARN|stray USDC on RatchetTreasurySplit` is harmless: someone sent the splitter USDC directly. It never fails the
verifier. OWNER can clear it with `rescueERC20(USDC, amount)`, which pays the **Safe** (there is no `to` argument). That
call reverts while the treasury is 0.

## After the broadcast

1. **Commit** `server/deployments/mainnet-addresses.ts`, `progress.protocol-nft-v2.1.json`, `ledger/transactions.csv` and
   the broadcast artifacts.
2. **Final V1 FLX pool (D3).** V1 FLX holds about 11.157 USDC unpooled (EYE and SCX V1 hold 0). After the cutover no new USDC
   reaches the V1 Uniboosts, so pool it once with the story-155 keeper. The V2 rows join automatically once the patcher
   has filled their keys:

   ```bash
   npm run uniboost:multipool:preview
   npm run uniboost:multipool:broadcast   # the human only
   ```

   Then `npm run protocol-nft-v2:verify` should log `V1_RESIDUAL|` 0 (or dust skipped as below the floor) for all three.
   The LP pooled by V1 stays on the V1 dispatchers. It is never rescued here, and never to OWNER. If it is ever
   recovered, that must be contract-to-contract.
3. **UI book (manual).** Copy the five filled addresses (`UniboostEYEV2`, `UniboostSCXV2`, `UniboostFLXV2`,
   `RatchetTreasurySplit`, `RatchetV2BatchNFTMinter`) into phlimbo-ui's mainnet address book by hand.
   `UniboostRatchetV2` stays zero there too. The mainnet UI address swap is never a story. The phlimbo-ui stories for
   the V2 rows (stake visibility, mint-time warning, new rows) are planned later. The UI's Eye/Scx/Flx batch minters
   already mint V2 (same addresses, repointed). No hooks publish is needed: the Uniboost and BatchNFTMinter ABIs are
   already published, and Ratchet V2 is minted through NFTMinterV2 or its batch minter, never by calling the splitter.

## Changing the Ratchet V2 split (OWNER txs on `RatchetTreasurySplit`)

| Call | Effect | `protocol-nft-v2:verify` afterwards |
|---|---|---|
| `setNudgeSplit(n)`, 1-99 | **Retune**: n% to the pot, the rest to the Safe | Red until `RATCHET_V2_NUDGE_SPLIT` in the script's CONFIG BLOCK, and `NUDGE_SPLIT` in the patcher, are updated to n |
| `setTreasury(<new Safe>)` | **Retune**: the treasury share goes to another Safe | Red until `TREASURY_SAFE` (script and patcher) is updated |
| `setNudgeSplit(100)` | **Kill switch**: 100% to the pot | Expected red. Leave the constants alone: the config gate refuses 100 |
| `setTreasury(0x0)` | **Kill switch**: 100% to the pot. Works in every state | Expected red. Leave the constants alone: the config gate refuses a zero treasury |

- There is **no stock Uniboost to swap back to**. The two kill switches replace that rollback.
- **If the cutover is only partly broadcast** when the split is changed, a re-run refuses at the end-state check and sends
  nothing. After a kill switch, resume only once the pinned values are restored on chain. After a retune, either restore
  them or update the constants.
- **Never transfer the splitter's ownership to the Safe.** While `treasury == owner()` the splitter silently sends 100%
  to the pot, so the treasury income drops to zero (ycn L-41).
- **Blacklist risk.** The treasury share is pushed inside the mint. If USDC ever blacklists the Safe, every index-11 mint
  reverts until OWNER calls `setTreasury(0x0)` (ycn L-37).
- **Before rotating the streamer or the recipient**, register the stream for the new pair: see
  `docs/runbooks/ratchet-v2-treasury-split.md`.

## Rollback and kill switches (all OWNER txs, each independent)

- **Stop the treasury share only:** `setNudgeSplit(100)` or `setTreasury(0x0)` on the splitter (previous section).

- **Stop V2 minting:** `NFTMinterV2.setDispatcherDisabled(8..11, true)` (any subset).
- **Stop V2 locking:** `StepLockGate.setAcceptedIndex(8..11, false)`. Never `disable()` the gate (see step 5). If an
  emergency needs a disable/enable cycle, raise `maxPriceSpreadBps` past the live spread first. That is a human decision
  at the time.
- **Batch minters:** `setDispatcherIndex(1/2/3)` on the Eye/Scx/Flx batch minters. `RatchetV2BatchNFTMinter.pause()` is
  not available (no pauser); disabling index 11 stops it.
- **Mint page:** `ViewRouter.setPage(keccak256("mint"), 0x9b3e…8FB7)` restores the previous view.
- **Re-enabling V1 (1/2/3) needs explicit justification.** It reopens the protocol-token phUSD leak (inflation guard 2,
  design §2.1). Do it only with a written reason.
- **Pooling:** `UniboostXV2.setAuthorizedPooler(MultiPoolerV2, false)`, or `MultiPoolerV2.setPooler(address(0))`.
