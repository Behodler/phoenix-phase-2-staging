# Runbook: step-lock mainnet cutover (phStaging2:142)

The human runs every broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent broadcasts.

Design: `docs/NudgeLock/step-lock-plan.md` (§4 is the cutover, §6 the price-equalisation guard).
Script: `script/DeployMainnetStepLock.s.sol`. Verifier: `script/VerifyStepLockMainnet.s.sol`.

## Before you start

1. **The UI ships first.** The phlimbo-ui step-lock stories are not planned yet. They must be merged and deployed **with or
   before** this broadcast. The UI has to route index-4 batch mints to the new minter, call the minter directly (the lock
   holder is `msg.sender`), show the lock button with the early-mint and lapse warnings, and switch index-5 mints from WBTC
   to USDC approvals and display.
2. **Upstream audits.** The audits of nft-staking:036/037 (and 038-042) and yield-claim-nft:054 should be clean (plan §7).
3. **Pins.** `lib/nft-staking` must contain nft-staking:038-042 (cfafe82 or later). `lib/yield-claim-nft` must contain 054.
4. **Gas.** OWNER needs about `20M gas x STEP_LOCK_GAS_PRICE_WEI x 1.2` of ETH. The preview prints `ETH_BUDGET|`.
5. **Preview against the live chain:**

   ```bash
   npm run step-lock:preview
   npm run pauser-v2-verify          # still passes before the cutover; 0x0683 untouched
   ```

   The preview simulates the old-reserve drain at step 11 and then runs the smoke. To rehearse the real run-1 stop
   instead, run `STEP_LOCK_PREVIEW_DRAIN=false npm run step-lock:preview`.

## Run 1

```bash
STEP_LOCK_GAS_PRICE_WEI=<wei, >= 2x basefee> npm run step-lock:broadcast
```

Run 1 sends steps 0-10 and stops cleanly at step 11 while the old minter `0xD412...C42a` still holds a reserve
(`pendingBuyUSDC > 0`). The script prints `STOPPED at step 11`. The chain then continues:

- `confirm-step-lock-progress.js` marks the progress file `completed` and records the `enable()` block,
- the patcher fills the four book keys and appends the gate and the new minter to `PauserV2Registry.postMigrationAdditions()`
  and `0xD412` to `postMigrationRemovals()`,
- `pauser-v2-verify` checks the result,
- `step-lock:verify` passes, but ends with an **INCOMPLETE (awaiting_drain)** banner,
- the ledger recorder runs last.

Commit the book, the registry, `progress.step-lock.1.json` and `ledger/transactions.csv`.

After run 1 the old minter is off PauserV2, `pauser() == OWNER` and paused. It still has its reserve and its
NFTMinterV2 minter right, but it cannot batch while it is paused.

## Drain (between the runs)

```bash
BUY_AND_BURN_MINTER=old npm run nudge-discount:buy-and-burn:preview
BUY_AND_BURN_MINTER=old npm run nudge-discount:buy-and-burn:broadcast
```

`buyAndBurn` is not pause-gated, so the drain works on the frozen minter. `BUY_AND_BURN_MINTER` has **no default**:
leaving it unset makes both the quote helper and the forge script refuse. Repeat until `pendingBuyUSDC()` on `0xD412`
reads 0. `pendingStakerPhUSD` is only logged; the old minter carries it.

## Run 2

```bash
STEP_LOCK_GAS_PRICE_WEI=<wei> npm run step-lock:broadcast
```

Run 2 resumes from chain state. It sends only step 11, `NFTMinterV2.setAuthorizedMinter(old, false)` and
`old.incrementAuthVersion()`, plus a forward of any unreserved residue the drain left. The progress stage becomes
`complete`, and `step-lock:verify` now also asserts the retirement. Any later re-run sends 0 transactions.

## After the cutover

- Later buys on the new minter: `BUY_AND_BURN_MINTER=lockable npm run nudge-discount:buy-and-burn:broadcast`.
- The UI's mainnet address swap is manual (no story).
- The accumulator's `treasuryRecipient` is unset on purpose. Until the owner sets it to a contract or multisig (never
  the owner EOA), no WBTC can leave the accumulator. The weekly WBTC buy uses phStaging2:143's `wbtc-accumulator:buy` keys.

## If something stops mid-run

- **Re-run `step-lock:broadcast`.** Every step is gated on chain state.
- **`NO CODE ... create nonce`:** a CREATE is pending or was lost. Follow the message. Never delete the progress file.
- **Donor window:** a donor is repointed by two adjacent transactions, `setNudgeStreamer(V2)` and then its target.
  If the run is interrupted between them, mints through that donor revert until the re-run sends the second one.
- **Equalisation:** if a mint lands between the price read and `enable()`, the gate tolerates a 10 bp spread. A larger
  move makes `enable()` revert. Re-run: the script re-reads the max price and equalises again.
- **No funds to OWNER.** The script asserts OWNER's balances (USDC, phUSD, Kendu, USDS, sUSDS, EYE, WBTC, every NFT id)
  after every transaction and refuses any credit.
