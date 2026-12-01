# Runbook: step-lock mainnet cutover (phStaging2:142, escrow gate since phStaging2:147)

The human runs every broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent broadcasts.

Design: `docs/NudgeLock/step-lock-plan.md` (§4 is the cutover, §6 the price-equalisation guard).
Script: `script/DeployMainnetStepLock.s.sol`. Verifier: `script/VerifyStepLockMainnet.s.sol`.

**Escrow gate (nft-staking:043/044, amended here by phStaging2:147).** The gate deployed in step 4 is the escrow
`StepLockGate`, built from the `lib/nft-staking` pin `54a5c41` or later. Do not broadcast the older burn-at-lock script
from 142. How it behaves:

- **Locking is an ERC1155 transfer, not `lock()`.** The holder calls `NFTMinterV2.safeTransferFrom(holder, gate, id, n, "")`
  or `safeBatchTransferFrom(...)` for accepted ids 1/2/3. The holder must send it themselves (`operator == from`). The
  steps reserved equal the number of NFTs sent. A new lock burns **one** NFT (of `ids[0]`) at once. That is the
  compulsory, anti-griefing step. The rest stays in the gate as escrow. An extension burns nothing.
- **Claim refunds the unused part.** When the holder's batch delivers `free` NFTs, exactly `free` protocol NFTs burn in
  total, the compulsory one included, taken from escrow in ascending id order. The rest is **owed** to the holder.
- **Refunds are pull-only.** The holder calls `gate.withdraw(ids)` to collect what they are owed. The gate never pushes
  NFTs to anyone. `withdraw` is never paused, so refunds cannot be frozen. A second `withdraw` with nothing owed reverts
  `StepLock__NothingOwed`.
- **Lapse forfeits.** If the metered pot reaches `reserved + 1` before the holder claims, the lock has lapsed. The next
  public batch ends it, and the **whole** escrow burns. Nothing is owed.
- **`settle()` is permissionless.** Anyone may call `gate.settle()`. It retries any burn that failed inline, and burns
  only the gate's own balance. With nothing pending it is a no-op, and it never reverts.
- **`clearLock()` (owner lever).** A live lock is refunded in full (owed, collected via `withdraw`). A lapsed lock is
  forfeited. Either way a public batch must follow before the next lock.
- **No NFT rescue exists.** Every NFT the gate holds is escrow, pending burn or owed, and
  `gate.accounting(id)` returns `(balance, escrow + pendingBurn + totalOwed)`, which are always equal.
- **Never lock from the owner Ledger.** `withdraw` pays the locker, so an owner lock would credit the Ledger account.
  The preview smoke uses throwaway actors only.

The step-4 deploy passes NFTMinterV2 as both `nftMinter_` and `nftToken_` and refuses to continue unless
`gate.nftToken() == NFTMinterV2`. Step 5 keeps the gate an authorised burner, because the gate burns its own balance.

## Before you start

1. **The UI ships first.** The phlimbo-ui step-lock stories are not planned yet. They must be merged and deployed **with or
   before** this broadcast. The UI has to route index-4 batch mints to the new minter, call the minter directly (the lock
   holder is `msg.sender`), show the lock button with the early-mint and lapse warnings, and switch index-5 mints from WBTC
   to USDC approvals and display. Under the escrow gate (147) the lock button is an ERC1155 transfer to the gate
   (`safeTransferFrom` / `safeBatchTransferFrom`, sent by the holder), not a `lock()` call. The UI must also offer
   **Withdraw** (`gate.withdraw(ids)` for the ids in `owed(holder, id)`) after an early claim or a `clearLock`, and say
   that a lapsed lock forfeits its whole escrow.
2. **Upstream audits.** The audits of nft-staking:036/037 (and 038-042) and yield-claim-nft:054 should be clean (plan §7).
3. **Pins.** `lib/nft-staking` must contain nft-staking:038-044 (`54a5c41` or later: 043's escrow gate and 044's
   lapsed-`clearLock` forfeit). `lib/yield-claim-nft` must contain 054.
4. **Gas.** OWNER needs about `20M gas x STEP_LOCK_GAS_PRICE_WEI x 1.2` of ETH. The preview prints `ETH_BUDGET|`.
5. **Preview against the live chain:**

   ```bash
   npm run step-lock:preview
   npm run pauser-v2-verify          # still passes before the cutover; 0x0683 untouched
   ```

   The preview simulates the old-reserve drain at step 11 and then runs the smoke. It rehearses the escrow paths with
   throwaway actors. A transfer lock burns 1 and escrows the rest. An early claim burns exactly `free`, and `withdraw`
   returns the remainder. A lapse forfeits the whole escrow. `settle()` is called by a stranger. The sweep lock is
   claimed in full. Accounting stays balanced at each point. To rehearse the real run-1 stop instead, run
   `STEP_LOCK_PREVIEW_DRAIN=false npm run step-lock:preview`.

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
- `step-lock:verify` passes, but ends with an **INCOMPLETE (awaiting_drain)** banner. At this stage it also requires
  a **fresh** escrow gate: `nftToken == NFTMinterV2`, no recorded lock, empty escrow, no pending burn, and nothing
  held or owed for ids 1-5. Look for the `ESCROW_GATE|fresh` line,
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

Do not treat a manual `npm run step-lock:verify` in this window as a health check. The stage stays `awaiting_drain`
until run 2, so the verifier still demands a fresh gate. Once any user has locked, a hand re-run fails with
`post: gate has a recorded lock (expected a fresh deployment)`. That failure is expected, not a fault (story 147,
Decision 2): the fresh check is meant for run 1's chained verify minutes after `enable()`. Run 2's chained verify, at
stage `complete`, only logs the lock.

## Run 2

```bash
STEP_LOCK_GAS_PRICE_WEI=<wei> npm run step-lock:broadcast
```

Run 2 resumes from chain state. It sends only step 11, `NFTMinterV2.setAuthorizedMinter(old, false)` and
`old.incrementAuthVersion()`, plus a forward of any unreserved residue the drain left. The progress stage becomes
`complete`, and `step-lock:verify` now also asserts the retirement. Any later re-run sends 0 transactions.

Locking is open from run 1's `enable()`, so a user may already have locked during the drain window. At stage
`complete` the verifier therefore **logs** a recorded lock (`ESCROW_GATE|user lock recorded ...`, live or lapsed)
instead of refusing it. It still requires `nftToken == NFTMinterV2`, balanced `accounting(id)` for ids 1-5 and no
pending burn.

## After the cutover

What to check after the broadcast (read-only, e.g. `cast call`):

- `gate.nftToken()` and `gate.nftMinter()` both equal NFTMinterV2 `0x39Af...E10F`.
- `gate.accounting(id)` returns two equal numbers for ids 1-5, at any time.
- `gate.pendingBurnIndices()` is empty. If it is not, anyone (including a script) can call `gate.settle()`. A burn
  that keeps failing means the gate lost its NFTMinterV2 burner right.
- `gate.lockInfo()` shows the current lock, if any, and whether it is live.

How users get refunds: after an early claim (or your `clearLock()` of a live lock), `gate.owed(holder, id)` is
non-zero. The holder calls `gate.withdraw([ids])` from their own wallet to collect. Nobody else can withdraw for them,
and the gate never sends refunds by itself. A lapsed lock has nothing to refund.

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
  after every transaction and refuses any credit. That includes the escrow smoke calls in the preview: lock transfer,
  `withdraw`, lapse batch and `settle()`. The OWNER Ledger never locks, so `withdraw` can never pay it.
