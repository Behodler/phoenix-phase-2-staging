# Relock Cooldown: Replace the Public-Batch Gap Rule With an Owner-Set Timer

**Status:** Story plan for review. No code written, nothing broadcast.
**Date:** 2026-12-03.
**Story numbers (corrected 2026-12-03, phStaging2:149):** the contract story is **nft-staking:046** (045 was
already taken by the pause-aware metering fix). The phStaging2 work is split in two: **phStaging2:148** (pin,
DeployMocks/Sepolia params, acceptance, anvil key, hooks 0.29.0; §4.1, §4.2, §4.4 anvil, §4.5) and
**phStaging2:149** (mainnet cutover, verifier, fork tests, owner-setter script and keys, runbook; §4.3, §4.4).
**Scope:** Replace `StepLockGate`'s hardcoded public-batch gap rule (D2) with a global relock cooldown
measured in whole hours. The owner can change it, and it is deployed at 1 hour. This needs one
contract story in nft-staking and one integration story in phStaging2. The integration story covers the
pin bump, DeployMocks, the mainnet step-lock cutover, its verifier and smoke, the npm keys and the hooks
package. Sepolia is out of scope and follows later.
**Parent design:** `docs/NudgeLock/step-lock-plan.md` (§3.1 gate, §4 cutover, §5 decisions). This plan
amends only the gap rule. Every other part of the escrow gate (nft-staking:043/044, phStaging2:146/147)
is unchanged.

---

## 1. Summary

**After any lock ends, nobody may lock again until `relockCooldownHours` hours have passed.** The
cooldown replaces the rule that a public batch must happen between two locks. Its purpose is the same:
a holder must not be able to claim and relock in one atomic action and keep the discount forever. The
cooldown achieves this with a better experience for users.

**The gap rule makes users wait for something they cannot see.** After a claim the pot is normally
empty, and a public batch reverts unless it delivers at least one free NFT. Nobody can lock until the
stream refills a whole step and someone chooses to batch it. At today's inflow one step arrives about
every 9.6 hours (plan §3.1), so the wait after a claim can be most of a day and has no predictable end.

**A timer gives a short wait at a known time.** The reopening time `lockEndedAt + cooldown` is public,
so the UI can show a countdown ("Locking reopens in 42 min"). Every bot and user can aim at the same
block, so the previous holder has no structural edge. This differs from today's situation without the
gap rule, where the holder is the only party who knows when the lock will end.

**The duration is owner-set in hours because it needs beta testing.** It deploys at 1 hour. The owner
can change it within bounds (section 3.2). A change takes effect immediately, including on a cooldown
already running.

---

## 2. Why the cooldown must be global

**The cooldown blocks every address, not only the previous holder.** A per-holder cooldown falls to a
second wallet: the whale claims from wallet A and relocks from wallet B in the same bundle. That is no
better than having no rule.

**Determinism favours whoever controls the timing.** Without any rule the holder chooses when their
claim lands, so they can put claim and relock in one smart-wallet batch, one EIP-7702 call or one
private bundle. No state ever exists in which a bot could lock in between. With a global timer the
reopening block is known to everyone, so the race is open.

**What the cooldown does not guarantee:**
- **The reopening race becomes a priority-fee auction.** A full 10-step lock nets about $76 (step
  ~$18.60 against ~$10.96 per protocol NFT, plan §2). Bidders may pass much of that to block builders.
  That is fairer than a monopoly, but some of the surplus leaks out of the protocol.
- **No public step is guaranteed between locks.** The gap rule forced at least one public batch per
  cycle. With the cooldown, if one party keeps winning the race, the public only gets steps that arrive
  while no lock is live (about 0.1 step per hour at today's inflow). Raising the cooldown is the lever
  if this matters. It is one reason the owner setter exists.
- **`block.timestamp` can drift by seconds.** Against a cooldown of at least an hour this is negligible.

---

## 3. Contract change (nft-staking, story nft-staking:046)

### 3.1 State, errors, events

| Change | Detail |
|---|---|
| Remove `bool public publicBatchRequired` | The gap rule's flag. |
| Remove `error StepLock__PublicBatchRequired()` | Replaced by the cooldown error below. |
| Add `uint256 public relockCooldownHours` | Whole hours. Set in the constructor, changed by the setter. |
| Add `uint256 public lockEndedAt` | `block.timestamp` of the most recent lock end. `0` until the first lock ends. |
| Add `uint256 public constant MIN_RELOCK_COOLDOWN_HOURS = 1` | See decision R1. |
| Add `uint256 public constant MAX_RELOCK_COOLDOWN_HOURS = 168` | One week. See decision R1. |
| Add `function relockAllowedAt() external view returns (uint256)` | `lockEndedAt == 0 ? 0 : lockEndedAt + relockCooldownHours * 1 hours`. The UI countdown reads this. |
| Add `error StepLock__RelockCooldown(uint256 allowedAt)` | Raised by a new lock inside the cooldown. |
| Add `error StepLock__RelockCooldownOutOfRange(uint256 hours_)` | Raised by the constructor and the setter. |
| Add `event RelockCooldownSet(uint256 previousHours, uint256 newHours)` | Emitted by the constructor and the setter. |

**The cooldown is stored as an end time plus a duration, not as a precomputed deadline.** Storing
`lockEndedAt` and computing the deadline from the live `relockCooldownHours` makes an owner change apply
at once. During beta testing, shortening the cooldown opens a running one early and lengthening it
extends it. A stored deadline would apply only from the next lock end.

### 3.2 Owner setter

`setRelockCooldownHours(uint256 newHours) external onlyOwner`:
- reverts `StepLock__RelockCooldownOutOfRange(newHours)` unless `MIN <= newHours <= MAX`,
- emits `RelockCooldownSet(previous, newHours)`,
- is not gated by pause or `enabled`, matching `setMaxReservedSteps` and `setMaxPriceSpreadBps`.

The constructor takes `relockCooldownHours_` as a new last parameter and applies the same bounds check.
Deploy scripts pass `1` explicitly and read it back (Configuration Safety). The contract has no default
value.

### 3.3 Where a lock ends (the cooldown starts)

| Path | Today | After this story |
|---|---|---|
| Holder's claim (`authorize`, live branch) | `publicBatchRequired = true` | `lockEndedAt = block.timestamp` |
| Public batch ends a lapsed lock (`authorize`, lapsed branch) | `publicBatchRequired = false` | `lockEndedAt = block.timestamp` (decision R2) |
| Public batch with no lock recorded | `publicBatchRequired = false` | no change to `lockEndedAt` |
| `clearLock()`, live or lapsed | `publicBatchRequired = true` | `lockEndedAt = block.timestamp` |

### 3.4 Admission (`_admit`)

In the new-lock branch, replace `if (publicBatchRequired) revert StepLock__PublicBatchRequired();` with:

```solidity
uint256 ended = lockEndedAt;
if (ended != 0) {
    uint256 allowedAt = ended + relockCooldownHours * 1 hours;
    if (block.timestamp < allowedAt) revert StepLock__RelockCooldown(allowedAt);
}
```

The check stays in the same position in the admission sequence. `LockRecorded`, which blocks a lock
while a lapsed lock is still recorded, still runs before it. Extensions by the live holder never reach
this branch, so the cooldown never blocks an extension.

### 3.5 Tests the story must carry (TDD)

- A claim starts the cooldown. A new lock by anyone, the previous holder included, reverts
  `StepLock__RelockCooldown(allowedAt)` until `allowedAt`, and succeeds at exactly `allowedAt`.
- A refused lock leaves the sender's NFTs untouched (the ERC1155 transfer reverts).
- A public batch that ends a lapsed lock starts the cooldown (R2). A public batch with no lock recorded
  does not.
- `clearLock()` on a live lock and on a lapsed lock both start the cooldown.
- The first lock ever is not blocked (`lockEndedAt == 0`).
- Same block, same bundle: a claim followed by a lock in the same transaction or block reverts. Cover
  the smart-wallet case with a contract holder that calls `batchMint` and then transfers to the gate in
  one call.
- Extending a live lock is never blocked by the cooldown.
- Setter: bounds at 0, 1, 168 and 169; owner-only; the event; shortening opens a running cooldown at
  once; lengthening extends it.
- The constructor rejects 0 and 169, and emits `RelockCooldownSet(0, hours_)`.
- `relockAllowedAt()` returns 0 before the first lock end and `lockEndedAt + hours * 3600` after it.
- Rewrite every existing `publicBatchRequired` / `PublicBatchRequired` test in `StepLockGate.t.sol`,
  `StepLockGateIntegration.t.sol` and `StepLockGateH01Regression.t.sol` for the cooldown. The H-01
  regression must still prove that a direct transfer cannot advance a lapse in the transaction it lands.
- Update `docs/multi-token-nudge.md` (§11 and every gap-rule mention).

The lockable minter (`BatchNFTMinterNudgeDiscountLockable`) and `IStepLockGate` need no change: the
minter never reads `publicBatchRequired`.

---

## 4. Integration (phStaging2, stories phStaging2:148 and phStaging2:149)

### 4.1 Pin

Bump `lib/nft-staking` to the merge that contains nft-staking:046 (and 045). Nothing inside `lib/` is edited.

### 4.2 DeployMocks (anvil)

- `script/helpers/StepLockLocalWiring.sol`: add `uint256 internal constant RELOCK_COOLDOWN_HOURS = 1;`
  with a source comment (this plan, decision R1, the product owner's 2026-12-03 instruction). Pass it to
  the `StepLockGate` constructor in `deployGate` and read it back: `require(gate.relockCooldownHours()
  == RELOCK_COOLDOWN_HOURS)` and `require(gate.lockEndedAt() == 0)`.
- `requireEmptyBalancedGate`: replace any freshness use of `publicBatchRequired` with
  `lockEndedAt() == 0`.
- `script/DeployMocks.s.sol`: no direct change is expected, because it deploys the gate through the
  wiring library. Check the residual-privilege sweep (`StepLockGate` block near the end of `run`) for
  any gap-rule reference.
- `script/DeployMocksSepolia.s.sol` shares the wiring library, so it must keep compiling, and
  `test/DeployMocksSepoliaStepLockParams.t.sol` must assert the new parameter. No Sepolia broadcast is
  part of this story.
- `script/AcceptStepLockLocal.s.sol` scenario 4 becomes the cooldown scenario: after the early claim,
  a lock transfer reverts `StepLock__RelockCooldown(allowedAt)` with `allowedAt == claim timestamp +
  3600`. Then `vm.warp(allowedAt - 1)` still reverts, `vm.warp(allowedAt)` succeeds, and the NFTs of the
  refused attempt are still with the sender. Add a scenario for the owner setter: set 2 hours, observe
  the running cooldown extend, set back to 1. Scenario 5 (lapse) asserts that the lapse-ending batch
  starts the cooldown. The script is simulation-only against the Anvil state, so `vm.warp` is safe.
- Regenerate the anvil artifacts (`local.json`, `local-addresses.ts`) from a fresh `npm run
  deploy:local`. Addresses should not move, because the deploy order is unchanged.

### 4.3 Mainnet step-lock cutover

The cutover has not broadcast, so the gate simply deploys with the new constructor.

- `script/helpers/StepLockMainnetBase.sol`: add `uint256 internal constant RELOCK_COOLDOWN_HOURS = 1;`
  to the D1 parameter block, with its source comment.
- `script/DeployMainnetStepLock.s.sol`:
  - Step 4 passes `RELOCK_COOLDOWN_HOURS` to the constructor and reads back `relockCooldownHours() ==
    1` and `lockEndedAt() == 0`.
  - Update the script header (step 4 text and the D1 parameter list).
  - Rewrite the escrow smoke (the claim / public batch / lapse block around the
    `smoke: claim must end the lock` and `smoke: public batch must clear the gap rule` requires). After
    the early claim, assert `lockEndedAt == block.timestamp` and that a stranger's lock transfer reverts
    `StepLock__RelockCooldown`. `vm.warp` past `relockAllowedAt()` and continue the existing lapse
    path. The smoke runs on a fork and is snapshot-reverted, so warping is safe.
  - Re-measure `CUTOVER_GAS_BUDGET` for the larger gate and record the figure in its comment.
- `StepLockMainnetBase._requireGateEnabled`: assert `MIN <= relockCooldownHours() <= MAX` and log the
  value. The owner may have changed it during beta testing, so the verifier must not demand exactly 1 at
  stage `complete`.
- `StepLockMainnetBase._requireGateFresh`: replace `!g.publicBatchRequired()` with `g.lockEndedAt() ==
  0` and add `g.relockCooldownHours() == RELOCK_COOLDOWN_HOURS`. This is the run-1 chained verify, minutes
  after `enable()`.
- `test/DeployMainnetStepLock.fork.t.sol`: update every test that touches the gap rule, and add a fork
  test that the cutover's gate reports 1 hour and that the cooldown blocks a relock right after the
  smoke's claim.
- `docs/runbooks/step-lock-mainnet.md`: replace the gap-rule text with the cooldown. Explain how to
  read it (`relockCooldownHours()`, `relockAllowedAt()`) and how to change it (section 4.4). Update the
  UI prerequisite: the "waiting for a public batch" state becomes a countdown from `relockAllowedAt()`.
- `docs/NudgeLock/step-lock-plan.md`: add a dated amendment under §5 pointing here. The original gap
  rule text stays for history.

### 4.4 npm keys

Append new keys at the end of `scripts` (package.json ordering rule), each with a `//` description:

| Key | What it does |
|---|---|
| `step-lock:set-relock-cooldown:preview` | Fork simulation of `script/SetRelockCooldownMainnet.s.sol` with `RELOCK_COOLDOWN_HOURS=<n>`. Refuses a value outside 1-168, refuses unless the gate is the book's `StepLockGate` and its owner is OWNER, prints the current and new values and the resulting `relockAllowedAt()`. |
| `step-lock:set-relock-cooldown:broadcast` | The same script, broadcast with the Ledger (`m/44'/60'/46'/0/0`, the `step-lock:broadcast` flags). Ends with `&& node scripts/ledger-record.js SetRelockCooldownMainnet.s.sol 1` (tax-ledger rule). `RELOCK_COOLDOWN_HOURS` has no default: unset, the script refuses. |
| `step-lock:anvil:skip-relock-cooldown` | Anvil only, for UI beta testing: reads `relockAllowedAt()` from the local gate, then `evm_increaseTime` to that point and `evm_mine`. Refuses any chain id other than 31337. |

Update the existing descriptions that mention the gap rule: `//step-lock:acceptance-local`,
`//step-lock:preview`, `//step-lock:broadcast` and `//step-lock:verify`.

`SetRelockCooldownMainnet.s.sol` follows the repo's hardened conventions: a mainnet chain-id guard, the
preview/broadcast split, and the OWNER balance invariant asserted after the transaction. It sends one
transaction and nothing else.

### 4.5 Hooks

Regenerate `hooks/generated.ts` so that `stepLockGateAbi` carries the new constructor, views, setter,
errors and event, without `publicBatchRequired` or `StepLock__PublicBatchRequired`. Bump
`hooks/package.json` to `0.29.0`, breaking for `stepLockGateAbi` only. Add a CHANGELOG entry covering:
- the removal of `publicBatchRequired` and `StepLock__PublicBatchRequired`,
- `relockAllowedAt()` as the source of the countdown,
- the new `StepLock__RelockCooldown(allowedAt)` error to decode on a refused lock.

Mark it **not published**: the human publishes.

---

## 5. Decisions

| # | Decision | Recommendation | Why |
|---|---|---|---|
| R1 | Bounds of `relockCooldownHours` | **1 to 168** | 0 would restore the atomic claim-and-relock monopoly, so it is excluded. One week covers any plausible beta setting. A typo such as 1000 is refused. |
| R2 | Does a lapse start the cooldown? | **Yes** | Today the public batch that ends a lapsed lock can be followed by a lock from the same sender in the same bundle. Starting the cooldown at every lock end makes the rule uniform and easy to explain. |
| R3 | Does an owner change apply to a running cooldown? | **Yes** (store `lockEndedAt`, compute the deadline) | Beta testing wants a change to show up immediately. |
| R4 | Global or per-holder | **Global** (decided 2026-12-03) | A per-holder cooldown falls to a second wallet (section 2). |
| R5 | Unit and default | **Whole hours, 1 hour at deploy** (decided 2026-12-03) | The product owner's instruction. Hours keep the setter readable on Etherscan and in the npm key. |

---

## 6. UI notes (phlimbo-ui, not part of these stories)

- The unlocked states become: **open** (no lock recorded and `block.timestamp >= relockAllowedAt()`),
  **cooling down** (no lock recorded and `block.timestamp < relockAllowedAt()`, with a countdown), and
  **lapsed lock recorded** (`lockInfo().holder != 0` and `live == false`; anyone may batch, and that
  batch starts the cooldown).
- A refused lock reverts `StepLock__RelockCooldown(allowedAt)`. Decode it and show the reopening time.
- The cooldown never blocks batching, so the batch button keeps its current rules.

---

## 7. Work breakdown

1. **nft-staking:046** — section 3, TDD, docs. Audit the change before the phStaging2 story merges
   (the gate audit covers 043/044; this is a delta on admission and lock-end paths).
2. **phStaging2:148** — section 4: pin, DeployMocks and acceptance, anvil key, hooks 0.29.0 (not
   published). **phStaging2:149** — the rest of section 4: mainnet cutover plus verifier plus fork tests,
   runbook, npm keys and the setter script.
3. **Later:** Sepolia (`DeployMocksSepolia` broadcast and its add-ons), and the phlimbo-ui countdown.

The step-lock mainnet cutover (`step-lock:broadcast`) must not run until phStaging2:149 is merged,
because it would otherwise deploy the gap-rule gate.
