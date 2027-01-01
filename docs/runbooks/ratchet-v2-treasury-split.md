# Runbook: Ratchet V2 treasury split (phStaging2:157) - SUPERSEDED

> **Superseded by phStaging2:161 (2027-01-01). The swap described here was never broadcast and never will be.**
> The protocol-nft-v2 cutover registers the `RatchetTreasurySplit` at index 11 itself, at 60% nudge pot / 40% treasury Safe.
> Use `docs/runbooks/protocol-nft-v2-cutover.md` for the broadcast, its prerequisites, the verifier and the kill switches.
> The `ratchet-treasury-split:preview`, `:broadcast` and `:verify` keys are gone, and both scripts are in
> `script/archives/`. Only `ratchet-treasury-split:acceptance-local` still exists.

## Still valid: retune, kill switches, sink rotation

Each is a direct OWNER call on the splitter (book key `RatchetTreasurySplit`).

- **Retune:** `setNudgeSplit(n)` with n in 1-99 (percent to the pot), or `setTreasury(<new Safe>)`. Then update the pinned
  constants so the verifier matches.
- **Kill switches:** `setNudgeSplit(100)` or `setTreasury(0x0)`. Either one sends 100% to the pot. The verifier then stays
  red until the pinned values are restored on chain. There is no stock Uniboost to roll back to.
- **Wire the sink before the treasury.** `setTreasury(<nonzero>)` reverts unless the splitter's streamer and recipient are
  both set (yield-claim-nft:059, audit ycn26l36).
- **Before rotating the streamer or the recipient**, register the stream for the new pair first:
  `registerStream(<recipient>, USDC, <duration>)` on the streamer that will be used (USDC must already be whitelisted on
  that recipient). `setNudgeStreamer` and `setRecipient` do **not** check the registration (ycn26l39), and an
  unregistered stream makes every mint at index 11 with a nudge share revert. Neither can be set back to zero. Never
  re-register a pair that is already live, because that resets its stream window. The verifier is pinned to the lockable
  minter and NudgeStreamerV2, so it fails after a rotation until those constants are updated.
- **Pause minting at 11:** `NFTMinterV2.setDispatcherDisabled(11, true)`. This also blocks Ratchet V2 batch mints.
- **Stray tokens** leave only through `rescueERC20(token, amount)`, which always pays the treasury and reverts while the
  treasury is unset or is the owner.

---

# HISTORICAL: the retired swap

Everything below describes the swap as planned by story 157. Its commands no longer exist. Do not follow it.

Epic ratchet-treasury-split (yield-claim-nft:058 → phStaging2:157). The contract is `RatchetTreasurySplit`
(`lib/yield-claim-nft/src/dispatchers/RatchetTreasurySplit.sol`). The effect on lock pricing is in
`docs/protocol-nft-v2-lock-pricing-model.md` §3.5.
Script: `script/SwapRatchetV2TreasurySplitMainnet.s.sol`. Verifier: `script/VerifyRatchetV2TreasurySplitMainnet.s.sol`.
Patcher: `scripts/patch-mainnet-addresses-ratchet-treasury-split.js`.
Fork test: `test/RatchetV2TreasurySplit.fork.t.sol`. Off-chain test: `npm run test:ratchet-treasury-split-offchain`.
Local: DeployMocks / DeployMocksSepolia Phase 11.24 (`script/helpers/RatchetTreasurySplitWiring.sol`),
`npm run ratchet-treasury-split:acceptance-local`.

**Only the human broadcasts.** No story or agent ever runs `ratchet-treasury-split:broadcast`.

**This is a parked option.** Run it only after every prerequisite below is met.

## What it does

NFTMinterV2 index 11 (Ratchet V2) currently holds the stock `Uniboost` with `donationSplit = 100`, so every mint goes to
the nudge pot. The swap replaces it **in place** with a `RatchetTreasurySplit`. `nudgeSplit` percent of each mint goes
to the nudge pot (through NudgeStreamerV2 to the lockable batch minter), and the rest goes to the treasury Safe. Example:
`nudgeSplit = 25` sends 25% to the pot and 75% to the treasury.

`replaceDispatcher(11, …)` keeps index 11's price, growth and disabled flag. StepLockGate acceptance,
`RatchetV2BatchNFTMinter` and the MintPageView row are all keyed by index, so they carry over unchanged. Existing id-11
NFTs are unaffected. The book key `UniboostRatchetV2` keeps pointing at the retired stock Uniboost. The splitter gets its
own key, `RatchetTreasurySplit`.

Every transaction is sent by OWNER `0xCad1…D0B6` (the Ledger). In order:

0. **Preflight** (no tx). The book matches the pinned addresses (story 156's checks) and has the `RatchetTreasurySplit`
   key. The config gate passes (below). Index 11 is registered. The (lockable minter, USDC) stream exists and USDC is
   whitelisted. `registerStream` is **never** called, because it would reset the stream window. The old Ratchet V2 is
   the stock split-100 Uniboost owned by OWNER. Index 11's price and growth are snapshotted. ETH budget check.
1. `new RatchetTreasurySplit(USDC, OWNER)`, unless one is adopted (see *Resume*).
2. `setMinter(NFTMinterV2)`, `setRecipient(lockable minter 0x67Ea…E50f)`, `setNudgeStreamer(NudgeStreamerV2 0xF54f…13bc)`.
3. **Treasury mode only**: `setTreasury(<Safe>)`, then `setNudgeSplit(<split>)`.
4. `setMetadata` copied from the old Ratchet V2, but only when it differs. It is empty on mainnet, so no tx is expected.
5. **Last**: `NFTMinterV2.replaceDispatcher(11, splitter)`, sent only once the splitter is fully wired.

There is no `setHook` (the splitter keeps its no-op `DefaultDispatchHook`) and no PauserV2 work (dispatchers have no
pauser, as in story 156 D4). **No funds move to OWNER**: OWNER's ETH (must not rise), USDC, WBTC, phUSD and NFT ids
0..11 are asserted unchanged after **every** transaction.

Tx count (fork-measured): **7** in treasury mode (1 CREATE + 6 calls), **5** in treasury-unset mode. A later switch from
unset mode to treasury mode is **2**.

## The two modes

| Mode | Config | Effect | Use when |
|---|---|---|---|
| **Treasury-unset** | `RATCHET_SPLIT_TREASURY=none` (`RATCHET_SPLIT_NUDGE_SPLIT` unset or 100) | Splitter at the contract defaults: split 100, treasury 0. Index 11 sends 100% to the pot, exactly like the stock Ratchet V2. | The swap should land before the Safe exists, or before the split is approved. |
| **Treasury** | `RATCHET_SPLIT_TREASURY=<Safe address>`, `RATCHET_SPLIT_NUDGE_SPLIT=<0..100>` (e.g. 25) | `nudgeSplit`% to the pot, the rest to the Safe on every mint. | All prerequisites are met. |

To turn the split on after an unset-mode swap, re-run the broadcast in treasury mode. The script adopts the booked
splitter and sends only `setTreasury` and `setNudgeSplit`. You can also make those two OWNER calls by hand, in that
order. Then run the verifier with the same config.

**Wire the sink before the treasury.** `setTreasury(<nonzero>)` reverts unless the splitter's streamer and recipient are
both already set (yield-claim-nft:059, audit ycn26l36). The script always does this (step 2 before step 3). Keep the same
order when making the calls by hand.

**Before rotating the streamer or the recipient**, register the stream for the new pair first:
`registerStream(<recipient>, USDC, <duration>)` on the streamer that will be used (USDC must already be whitelisted on
that recipient). `setNudgeStreamer` and `setRecipient` do **not** check the registration (ycn26l39), and an unregistered
stream makes mints at index 11 with a nudge share revert. Neither can be set back to zero. Never re-register a pair that is already live,
because that resets its stream window. The verifier is pinned to the lockable minter and NudgeStreamerV2, so it fails
after a rotation until those constants are updated.

The config gate refuses a treasury that is zero (outside unset mode), the OWNER Ledger, an address with **no code** (an
EOA or an exchange deposit address: the treasury must be the Safe), or a protocol contract this swap wires. It also
refuses a split above 100. The splitter enforces `treasury != owner()` on chain as well.

## Prerequisites (all required before the broadcast)

1. **The protocol-nft-v2 cutover is broadcast and patched.** Index 11 must exist (`npm run protocol-nft-v2:broadcast`,
   docs/runbooks/protocol-nft-v2-cutover.md), and `UniboostRatchetV2` must be filled in the book. Until then the
   broadcast refuses, and the preview logs `SKIP`.
2. **The treasury Safe is deployed and recorded as a company wallet.** Treasury mode only.
3. **Business sign-off obtained** for routing part of the Ratchet V2 mint price to the treasury. Treasury mode only.
4. **UI disclosure is live**: the mint page says that a share of the Ratchet V2 mint price funds development. This is
   needed before any split below 100.
5. The script-audit pipeline has run on this script.
6. OWNER has ETH for ~6M gas (the preview logs `ETH_BUDGET|`).

## Preview (read-only, nothing signed)

```bash
# treasury mode
RATCHET_SPLIT_TREASURY=<Safe> RATCHET_SPLIT_NUDGE_SPLIT=25 npm run ratchet-treasury-split:preview
# treasury-unset mode (the preview key's default)
npm run ratchet-treasury-split:preview
# before the protocol-nft-v2 cutover is live: preview the cutover and then the swap, on one fork
RATCHET_SPLIT_PREVIEW_WITH_CUTOVER=true RATCHET_SPLIT_TREASURY=<Safe> RATCHET_SPLIT_NUDGE_SPLIT=25 \
  npm run ratchet-treasury-split:preview
```

Check: `CONFIG|` shows the intended treasury and split. `SNAPSHOT|` shows index 11's price at 1 bp. Every step ends
with `OWNER invariant OK`. `Transactions sent (or simulated):` is 7 (or 5 in unset mode).

## Broadcast (the human only)

```bash
RATCHET_SPLIT_TREASURY=<Safe address or none> RATCHET_SPLIT_NUDGE_SPLIT=<split> \
RATCHET_SPLIT_GAS_PRICE_WEI=<wei, >= 2 x basefee; default 300000000> \
  npm run ratchet-treasury-split:broadcast
```

The key backs up `mainnet-addresses.ts`, then broadcasts with the Ledger (`m/44'/60'/46'/0/0`, `--legacy`). It then runs
the patcher, which fills the `RatchetTreasurySplit` zero placeholder behind an on-chain gate: index 11 is the splitter,
it is OWNER's, it is wired to the lockable stream, and its treasury is not OWNER. Next it runs `ratchet-treasury-split:verify`.
It **always** ends with the tax-ledger recorder (gas only: no token moves to or from the wallet; override the note with
`LEDGER_NOTE`). `RATCHET_SPLIT_TREASURY` has no default on this key. If it is unset, forge refuses to start.

**Resume after a partial broadcast.** Re-run the same command. Completed steps are skipped. If only the CREATE landed
and the book key is still zero, pass the splitter's address from the broadcast log:
`RATCHET_SPLIT_ADOPT=<splitter> npm run ratchet-treasury-split:broadcast`. The script checks that it is OWNER's, has
USDC as prime and is not registered at another index. The patcher is then given the same address.

## Verify

```bash
RATCHET_SPLIT_TREASURY=<same as broadcast> RATCHET_SPLIT_NUDGE_SPLIT=<same> npm run ratchet-treasury-split:verify
```

The verifier is read-only. It checks: `configs(11)` == the splitter (the book key, or `configs(11)` while the key is
still zero); `DefaultDispatchHook` codehash; owner OWNER; minter NFTMinterV2; recipient = lockable minter; streamer =
NudgeStreamerV2; treasury and split as configured; treasury ≠ OWNER; the splitter holds no USDC; StepLockGate accepts 11;
MintPageView row 11 resolves the splitter's `primeToken()` (USDC); the old Ratchet V2 holds no USDC; V1 indices 1/2/3/7
are disabled; the (lockable minter, USDC) stream is registered on NudgeStreamerV2 and USDC is whitelisted on the lockable
minter. That last check is shared with the swap, so its failure messages start with `preflight:`.

## After the broadcast

- **UI**: no UI change is needed for minting. Index 11, its batch minter and the MintPageView row are unchanged. Copying
  the new `RatchetTreasurySplit` key into the UI's address book is a manual step, as for every mainnet address.
- **Hooks**: the splitter is not a hook-generated contract. No `update:hooks` publish is needed for this swap.
- **Treasury**: the Safe receives USDC on every Ratchet V2 mint. Each receipt goes to the company wallet, **never to the
  OWNER Ledger**.

## Rollback and kill switches (OWNER txs)

- **Rollback**: `NFTMinterV2.replaceDispatcher(11, <UniboostRatchetV2 from the book>)`. The stock Uniboost is untouched
  and still wired, so index 11 goes back to 100% to the pot, with the same price and growth. The fork test
  `test_fork_a_rollbackRestoresStockRatchet` proves this. After a rollback, set the book key `RatchetTreasurySplit` back
  to zero by hand, or the verifier will report a mismatch.
- **Stop the treasury share without a swap**: `splitter.setNudgeSplit(100)`, or `splitter.setTreasury(0x0)`. Either one
  sends 100% to the pot again. `setTreasury(0x0)` works in every state, and the sink behind it (streamer and recipient)
  cannot be unset. The stream must still be registered, which the verifier checks.
- **Pause minting at 11**: `NFTMinterV2.setDispatcherDisabled(11, true)`. Note that this also blocks Ratchet V2 batch mints.
- Stray tokens on the splitter can leave only through `rescueERC20(token, amount)`, which always pays the **treasury**.
  The function has no `to` argument and reverts while the treasury is unset or is the owner.
