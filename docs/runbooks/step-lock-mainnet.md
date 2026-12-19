# Runbook: step-lock mainnet cutover (phStaging2:142, escrow gate since phStaging2:147, relock cooldown since phStaging2:149)

The human runs every broadcast in this runbook by hand with the Ledger (`m/44'/60'/46'/0/0`). No story or agent broadcasts.

Design: `docs/NudgeLock/step-lock-plan.md` (§4 is the cutover, §6 the price-equalisation guard).
Script: `script/DeployMainnetStepLock.s.sol`. Verifier: `script/VerifyStepLockMainnet.s.sol`.

**Escrow gate (nft-staking:043/044, amended here by phStaging2:147).** The gate deployed in step 4 is the escrow
`StepLockGate` with the relock cooldown (nft-staking:046, wired here by phStaging2:148/149), built from the
`lib/nft-staking` pin `f9bfb91` or later (nft-staking main, containing 045 and 046). Do not broadcast the older
burn-at-lock script from 142, or the 147-only script: that one deploys the retired gap-rule gate. How it behaves:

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
  public batch ends it, and the **whole** escrow burns. Nothing is owed. That lapse-ending batch also starts the relock
  cooldown (see below).
- **`settle()` is permissionless.** Anyone may call `gate.settle()`. It retries any burn that failed inline, and burns
  only the gate's own balance. With nothing pending it is a no-op, and it never reverts.
- **`clearLock()` (owner lever).** A live lock is refunded in full (owed, collected via `withdraw`). A lapsed lock is
  forfeited. Either way the relock cooldown starts.
- **Relock cooldown (replaces the old rule that a public batch had to follow every lock end).** Every lock end (claim, lapse forfeit or `clearLock`)
  stamps `gate.lockEndedAt()` with its timestamp. No **new** lock is admitted before
  `relockAllowedAt() = lockEndedAt + relockCooldownHours * 1 h`; a lock transfer inside the window reverts
  `StepLock__RelockCooldown(allowedAt)` and the NFTs stay with the sender. The cutover deploys it at **1 h**. Extending a
  live lock is never blocked. `lockEndedAt` never resets. No public batch is needed between locks any more.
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
   that a lapsed lock forfeits its whole escrow. With no lock recorded, the lock panel has three states: **open**
   (`relockAllowedAt() <= now`), **cooling down** (a countdown to `relockAllowedAt()`), and **lapsed lock recorded**
   (the next public batch forfeits it and restarts the cooldown). The UI must decode
   `StepLock__RelockCooldown(uint256 allowedAt)` (hooks 0.29.0, phStaging2:148) into the countdown.
2. **Upstream audits.** The audits of nft-staking:036/037 (and 038-042) and yield-claim-nft:054 should be clean (plan §7).
3. **Pins.** `lib/nft-staking` must contain nft-staking:038-046 (`f9bfb91` or later, phStaging2:148: 043's escrow gate,
   044's lapsed-`clearLock` forfeit, 045's pause-aware metering and 046's relock cooldown). `lib/yield-claim-nft` must
   contain 054.
4. **Gas.** OWNER needs about `20M gas x STEP_LOCK_GAS_PRICE_WEI x 1.2` of ETH. The preview prints `ETH_BUDGET|`.
5. **Preview against the live chain:**

   ```bash
   npm run step-lock:preview
   npm run pauser-v2-verify          # still passes before the cutover; 0x0683 untouched
   ```

   The preview simulates the old-reserve drain at step 11 and then runs the smoke. It rehearses the escrow paths with
   throwaway actors. A transfer lock burns 1 and escrows the rest. An early claim burns exactly `free`, and `withdraw`
   returns the remainder. The claim starts the 1 h relock cooldown: a stranger's lock transfer reverts
   `StepLock__RelockCooldown(relockAllowedAt())` and keeps its NFT. A lapse forfeits the whole escrow and restarts it. `settle()` is called by a stranger. The sweep lock is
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
  a **fresh** escrow gate: `nftToken == NFTMinterV2`, no recorded lock, empty escrow, no pending burn, nothing
  held or owed for ids 1-5, `lockEndedAt() == 0` and `relockCooldownHours() == 1`. Look for the `ESCROW_GATE|fresh`
  and `GATE|relockCooldownHours` lines,
- the ledger recorder runs last.

Commit the book, the registry, `progress.step-lock.1.json` and `ledger/transactions.csv`.

After run 1 the old minter is off PauserV2, `pauser() == OWNER` and paused. It still has its reserve and its
NFTMinterV2 minter right, but it cannot batch while it is paused.

## Drain (between the runs)

> **Historical (2026-12-05).** The cutover is complete and 0xD412 is drained. `BUY_AND_BURN_MINTER` has since been
> removed: `nudge-discount:buy-and-burn` now always targets `NudgeDiscountLockableBatchMinter`, so the commands below
> no longer reach the old minter.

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

The relock cooldown (phStaging2:149) adds two more cases of the same kind, and they are permanent for this stage,
because `lockEndedAt` never resets:

- once any lock has **ended** in the window (a claim, a lapse forfeit or a `clearLock`), a hand re-run fails with
  `post: gate lockEndedAt set on a fresh deployment (a lock has ended)`;
- once you have **tuned** the cooldown in the window (`step-lock:set-relock-cooldown:broadcast` with anything but 1),
  it fails with `post: gate relockCooldownHours != RELOCK_COOLDOWN_HOURS (1) on a fresh deployment`.

Both are expected. Run 2 moves the stage to `complete`, where the verifier only requires the cooldown to be within
1-168 h and logs `lockEndedAt` / `relockAllowedAt`. Run 2's step 4 likewise accepts any in-bounds value on the adopted
gate.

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
- The relock cooldown: see the next section.

How users get refunds: after an early claim (or your `clearLock()` of a live lock), `gate.owed(holder, id)` is
non-zero. The holder calls `gate.withdraw([ids])` from their own wallet to collect. Nobody else can withdraw for them,
and the gate never sends refunds by itself. A lapsed lock has nothing to refund.

- Later buys on the new minter: `npm run nudge-discount:buy-and-burn:broadcast` (always the lockable minter).
- The UI's mainnet address swap is manual (no story).
- **Index-4 hook ratio and `discountPercent` (inflation guard).** Never raise the index-4 mint-debt hook's `ratio()`
  above the lockable minter's `discountPercent()` (live: 50 / 50), and never repoint the minter's `mintDebtHook` to a
  hook that allows it. Per pot dollar, supply changes by `ratio / discountPercent - 1 / price`, so a ratio above the
  discount inflates phUSD at peg. See `docs/protocol-nft-v2-lock-pricing-model.md`, section 5 "Inflation guards".
- The accumulator's `treasuryRecipient` is unset on purpose. Until the owner sets it to a contract or multisig (never
  the owner EOA), no WBTC can leave the accumulator. The weekly WBTC buy uses phStaging2:143's `wbtc-accumulator:buy` keys.

## Relock cooldown (read and change)

Read it at any time:

```bash
GATE=<StepLockGate address from server/deployments/mainnet-addresses.ts>
cast call $GATE "relockCooldownHours()(uint256)" --rpc-url $RPC_MAINNET   # 1 after the cutover
cast call $GATE "lockEndedAt()(uint256)"         --rpc-url $RPC_MAINNET   # 0 until the first lock ends
cast call $GATE "relockAllowedAt()(uint256)"     --rpc-url $RPC_MAINNET   # 0, or lockEndedAt + hours * 3600
```

A new lock is admitted once the latest block timestamp is at least `relockAllowedAt()`.

Change it (owner only, whole hours, bounds `MIN_RELOCK_COOLDOWN_HOURS` 1 to `MAX_RELOCK_COOLDOWN_HOURS` 168):

```bash
RELOCK_COOLDOWN_HOURS=<n> npm run step-lock:set-relock-cooldown:preview
RELOCK_COOLDOWN_HOURS=<n> LEDGER_NOTE="relock cooldown -> <n> h" npm run step-lock:set-relock-cooldown:broadcast
```

`RELOCK_COOLDOWN_HOURS` has no default: unset or outside 1-168, the script refuses before sending. It sends exactly one
transaction, `setRelockCooldownHours(n)`, reads it back, asserts the OWNER balances are unchanged and logs the new
`relockAllowedAt()`. The broadcast key ends with the tax-ledger recorder. The setter is not pause- or `enabled`-gated.

The change applies **at once**, to a cooldown that is already running too, because the gate stores `lockEndedAt`, not
a deadline. Shortening it can open the gate immediately; lengthening it pushes a running cooldown out. Before the
cutover is broadcast and patched the book's `StepLockGate` is the zero placeholder, so the setter refuses with
`preflight: mainnet-addresses.ts StepLockGate is the zero placeholder ...`. During the drain window, read the caveat in
"Drain" above before tuning.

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
