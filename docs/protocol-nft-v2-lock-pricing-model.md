# protocol-nft-v2: lock-pricing model and inflation guards

**Status:** Model and recommendation (phStaging2:152), updated by phStaging2:161 (2027-01-01): Ratchet V2 is registered
from the start as a `RatchetTreasurySplit`, 60% nudge pot / 40% treasury Safe. Documentation only. Nothing here was broadcast, and no
transaction was sent to read it.
**Date:** 2026-12-19.
**Design source:** `docs/2026-12-19-protocol-nft-v2-and-ratchet-v2-plan.md` (§4, §5.1, §5.3).
**Read by:** phStaging2:156 (mainnet cutover). Its script header links the price recommendation (§4), and its
verifier enforces the inflation guards (§5).

New NFTMinterV2 indices used below (epic decision D6): **8 EYE V2, 9 SCX V2, 10 FLX V2, 11 Ratchet V2**, all
USDC prime. 8, 9 and 10 use stock `Uniboost` dispatchers. 11 is a `RatchetTreasurySplit` with `nudgeSplit = 60`: 60% of
each mint goes to the nudge pot and 40% to the Phoenix Treasury Safe. Nothing is pooled or kept on it.

---

## 1. Live mainnet reads

Every value was read at **block 26662103** (timestamp 1797655523) with read-only `cast call` against
`$RPC_MAINNET`, pinned with `--block 26662103`. The addresses come from `server/deployments/mainnet-addresses.ts`.

```bash
R="--rpc-url $RPC_MAINNET --block 26662103"
M=0x39af088408e815844c567037c157b31d48d2e10f   # NFTMinter (NFTMinterV2)
G=0x469D20a316bE3Ff01EE01b590211392B07fd98fB   # StepLockGate
L=0x67Ea62610B035EdfA767a7d55a99432A48D6E50f   # NudgeDiscountLockableBatchMinter
S=0xF54fD70F4767d675FB7dBb932132465db23213bc   # NudgeStreamerV2
USDC=0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
```

### 1.1 NFTMinterV2

`cast call $M "configs(uint256)(address,uint256,uint256,bool)" <i> $R` and `cast call $M "nextIndex()(uint256)" $R`.

| Index | NFT | Dispatcher | Price | Growth | Disabled |
|---|---|---|---|---|---|
| 1 | EYE (V1) | Uniboost `0x9cd4…f3B3` | 11.027061 USDC | 2 bp | false |
| 2 | SCX (V1) | Uniboost `0x6659…3585` | 11.040297 USDC | 2 bp | false |
| 3 | FLX (V1) | Uniboost `0xBda3…d183` | 11.160141 USDC | 2 bp | false |
| 4 | LSP (step) | BalancerPoolerV2 `0x5699…a3D2` | 18.721354563567324122 USDS | 1 bp | false |
| 5 | WBTC | UsdcToWbtcAccumulator `0xFD40…8cf6` | 10.958927 USDC | 2 bp | false |
| 6 | (retired) | `0x4da1…f73d` | 12.052677641070205219 USDS | 1 bp | true |
| 7 | Ratchet V1 | NudgeRatchet `0x7E3f…AA40` | 70 USDC | 0 bp | true |

`nextIndex() = 8`. The prices match the planning values exactly, so no protocol-token mint happened between
planning and this read.

V1 Uniboost wiring (`donationSplit()`, `nudgeStreamer()`, `hook()`, then `ratio()` on the hook):

| Uniboost | donationSplit | nudgeStreamer | Hook | Hook ratio |
|---|---|---|---|---|
| EYE `0x9cd4…f3B3` | 50 | NudgeStreamerV2 | `0x0F05…2683` | 50 |
| SCX `0x6659…3585` | 50 | NudgeStreamerV2 | `0xfe4E…A2A` | 50 |
| FLX `0xBda3…d183` | 50 | NudgeStreamerV2 | `0x8F48…B33C` | 50 |

All three pool their non-donated half against WETH (`pairToken() = WETH`), so the pooled half has no phUSD
supply effect. Index 5's hook `0x456E…da74` has no `ratio()` (it reverts), consistent with a `DefaultDispatchHook`.
Its codehash is `0x0e04f05e590f3e38d821478122e661f7816c2e85c7022fd8043855c021e4b4ac`.

### 1.2 V1 inventory

`cast call $M "totalSupply(uint256)(uint256)" <id> $R` and `balanceOf(address,uint256)` for the staker and the gate.

| Id | Supply | Staked in its V1 staker | Escrowed in StepLockGate | Liquid (neither) |
|---|---|---|---|---|
| 1 EYE | 482 | 481 | 0 | 1 |
| 2 SCX | 367 | 360 | 4 | 3 |
| 3 FLX | 197 | 195 | 0 | 2 |
| 7 Ratchet V1 | 343 | (not read) | 0 | (not accepted by the gate) |

Almost every V1 protocol NFT is staked. Only about **6** are liquid. More V1 inventory reaches the lock only when
stakers unstake, which costs them their share of the closed staking budget.

### 1.3 StepLockGate

`cast call $G "<getter>()" $R`.

| Field | Value |
|---|---|
| `enabled` | true |
| `maxPriceSpreadBps` | 10 |
| `maxReservedSteps` | 10 |
| `relockCooldownHours` | 1 |
| `acceptedIndices()` | [1, 2, 3] (`acceptedIndex(4..8)` all false) |
| `lockInfo()` | holder `0x4B75…2aBC`, reserved 5, live true |
| `lockEndedAt` / `relockAllowedAt` | 1797559403 / 1797563003 |
| Step price (`configs(4).price`) | 18.721354563567324122 USDS |

The live V1 spread is `(11.160141 − 11.027061) / 11.027061 = 120.7 bp`, twelve times `maxPriceSpreadBps`.
`enable()` is the only place the spread guard and the step-margin check run, so a `disable()` then `enable()` cycle
would now revert `StepLock__PriceSpread`. `setAcceptedIndex` runs no price check.

### 1.4 Lockable minter (index-4 pot)

`cast call $L "<getter>()" $R`, then `cast call $(cast call $L "mintDebtHook()(address)" $R) "ratio()(uint8)" $R`.

| Field | Value |
|---|---|
| `dispatcherIndex` | 4 |
| `discountPercent` | **50** (`MIN_DISCOUNT_PERCENT = 50`, `MAX_DISCOUNT_PERCENT = 99`) |
| `burnPercent` | 100 |
| `maxFreePerBatch` | 50 |
| `maxBoost` / `overflowNFTsPerBoostPoint` | 0 / 3 (boost off) |
| `mintDebtHook` | BalancerPoolerMintDebtHook `0x4A26…bEd7` (dispatcher = index-4 `0x5699…a3D2`) |
| **index-4 hook `ratio()`** | **50** (`setRatio` reverts above `MAX_RATIO = 50`) |
| `discountToken` / `nudgeStreamer` / `lockGate` | USDC / NudgeStreamerV2 / StepLockGate |
| `availablePotUSDC` (USDC balance, nothing reserved) | 14.560025 USDC |
| `pendingBuyUSDC` / `pendingStakerPhUSD` | 0 / 0 |
| `potSteps()` / `batchPotSteps()` | 2 / 2 |
| `previewBatch()` | free 2, total 4, paid 2, potUSD 55.473253, nextStepUSDC 0.690811 |

The PSM `tin` is zero at this block: `potUSD` equals the balance plus the pending stream to the wei.

### 1.5 NudgeStreamerV2, stream (lockable minter, USDC)

`cast call $S "streams(address,address)(uint256,uint256,uint256,uint256)" $L $USDC $R`, plus `pendingStream`,
`totalStreamed` and `minRestart($USDC)`.

| Field | Value |
|---|---|
| `duration` | 2592000 s (30 days) |
| `buffer` | 1680.086933 USDC (at `lastUpdate` 1797592403) |
| `rewardPerSecond` | 648181687114197530864 (÷1e18 = 0.000648 USDC/s) |
| **Release rate** | **≈ 56.00 USDC/day ≈ 2.99 steps/day** at the 18.72 step price |
| `pendingStream` | 40.913228 USDC (≈ 0.73 day since the last settle) |
| `totalStreamed` | 841.523389 USDC |
| `minRestart(USDC)` | 1 USDC |

The rate is `buffer / duration`, and every deposit of at least 1 USDC restarts the window. So the release rate is,
to a good approximation, **(USDC donated over the trailing ~30 days) / 30 days**. That is the lever the model below
turns on.

---

## 2. The lock in one paragraph

One locked NFT of any accepted index reserves **one** step. A step is one free LSP NFT at the step price `P0`
(18.72 USDS). The holder claims through their own batch, so at `discountPercent = 50` they also pay `P0` for one
paid NFT per free NFT. Claiming burns one locked NFT per step delivered and refunds the rest. A lock **lapses** when the
metered pot holds more whole steps than were reserved (`potSteps > reserved`), and a lapsed lock forfeits its
whole escrow. The value of a lock is exclusivity over a discount the public would otherwise race for. Its cost is the
price of the NFT burned per step. So a rational locker uses whichever accepted NFT costs them least.

---

## 3. Model

### 3.1 Which NFT a rational locker uses over time

At cutover V1 prices freeze (indices 1/2/3 disabled). V2 and Ratchet V2 start at the D2 prices (§4) and grow
with their own mints only.

| Phase | Cheapest lock NFT | Why |
|---|---|---|
| 0. Existing V1 inventory | **V1 (held)** | Zero new cost to its holder. Only ~6 are liquid (§1.2); the rest are staked, and unstaking gives up the staker's share of a budget that now only shrinks in claimants. Expect V1 locks to come mostly from the few liquid NFTs and from stakers who exit on purpose. |
| 1. First fresh mints | **Ratchet V2 = EYE V2** (both 11.027061) | They tie at the start. The first mint of either makes the other cheaper. |
| 2. Steady state | **Ratchet V2 ≈ 2 : 1 over EYE V2** | Buying the cheapest keeps the two prices equal. Equal prices need `1.0001^r = 1.0002^e`, so `r ≈ 2e`: about two Ratchet V2 mints per EYE V2 mint. |
| 3. SCX V2 joins | after ≈ 6 EYE V2 mints (≈ 12 Ratchet V2 mints) | SCX V2 starts 12.0 bp above EYE. |
| 4. FLX V2 joins | after ≈ 60 EYE V2 mints (≈ 120 Ratchet V2 mints) | FLX V2 starts 120.7 bp above EYE. |
| 5. Limit | none in practice | A fresh lock NFT stops paying once its price nears the value of a step. V2 reaches 18.72 after ≈ 2647 mints, Ratchet V2 after ≈ 5293, and `P0` itself also grows 1 bp per LSP mint. |

V2 protocol tokens are still minted for their own reason (each buys and pools its token). The table only covers
mints made *to lock*.

Price drift over N lock-driven mints of each kind (USDC):

| N | EYE V2 (2 bp) | Ratchet V2 (1 bp) | FLX V2 (2 bp) | Spread, Ratchet V2 to FLX V2 |
|---|---|---|---|---|
| 0 | 11.027 | 11.027 | 11.160 | 120.7 bp |
| 10 | 11.049 | 11.038 | 11.182 | 130.8 bp |
| 50 | 11.138 | 11.082 | 11.272 | 171.4 bp |
| 100 | 11.250 | 11.138 | 11.386 | 222.4 bp |
| 500 | 12.187 | 11.592 | 12.334 | 639.5 bp |
| 1000 | 13.468 | 12.187 | 13.631 | 1185 bp |

**The gate's spread guard no longer runs.** It runs only in `enable()`, and the gate stays enabled (D7). So the
spread among accepted indices is not bounded by anything on chain. The V1 indices are frozen while V2 and Ratchet V2
grow, so the spread only widens. That is acceptable: the guard existed to stop lockers buying a cheap NFT
to reserve an expensive step. Here the cheapest accepted NFT is also the one that funds the pot most (Ratchet V2, 60% of
its price against 50% for a V2 protocol NFT), and the "expensive" ones are simply not chosen.

### 3.2 Pot inflow per lock, by kind

One lock step uses one NFT. Pot inflow is the dispatcher's donation into the (lockable, USDC) stream.

| Lock NFT | New pot inflow per NFT | At start price 11.027 | As steps (÷ 18.72) | Share of the step it reserves |
|---|---|---|---|---|
| V1 (existing) | 0 | 0 | 0 | 0% |
| EYE/SCX/FLX V2 | 50% of price | 5.514 USDC | 0.295 | 29% |
| Ratchet V2 (`nudgeSplit` 60) | 60% of price | 6.616 USDC | 0.353 | 35% |

The other 40% of a Ratchet V2 mint, 4.411 USDC at the start price, goes to the treasury Safe and never reaches the pot.

So a Ratchet V2 lock is **about one third self-funding**: each step reserved puts back 35% of a step into the pot.
The donation is metered over the 30-day window, though. It raises the release rate by `donation / 30 d` and does not
arrive in the same lock's lifetime.

### 3.3 Effect on lock lifetime before lapse

A lock of `R` steps taken just after a batch (pot ≈ 0) lapses when the metered pot reaches `(R + 1) · P0`:
`T ≈ (R + 1) · 18.72 / rate`. At today's ~56 USDC/day:

| Reserved R | Lifetime at 56 USDC/day (today) | at 84/day (1.5×) | at 112/day (2×) |
|---|---|---|---|
| 1 | 0.67 day (16 h) | 0.45 day | 0.33 day |
| 5 | 2.0 days | 1.3 days | 1.0 day |
| 10 (`maxReservedSteps`) | 3.7 days | 2.5 days | 1.8 days |

How the rate moves:

- **One lock barely moves it.** Locking R = 10 with fresh Ratchet V2 adds 66.2 USDC to the buffer, so about
  +2.2 USDC/day (+3.9%). EYE V2 adds +1.8 USDC/day (+3.3%). V1 adds nothing.
- **The mix of mint volume moves it.** The rate tracks the trailing 30 days of donations. The same dollar volume of
  fresh protocol mints, moved from V1 or V2 (50%) to Ratchet V2 (60%), raises that volume's contribution by 20%. If every
  fresh protocol mint were Ratchet V2, the rate from those mints would be 1.2 times as high and lifetimes about 17%
  shorter.
- **A shorter lifetime is not a fault.** It means the pot fills faster, so locks must be claimed sooner and public
  batches come more often. `maxReservedSteps = 10` and the 1-hour relock cooldown still bound any one holder. The
  holder can always claim inside the window by batching. A lapse forfeits only escrow the holder chose to leave
  unclaimed.

### 3.4 phUSD supply change per dollar minted

Per pot dollar consumed by an LSP batch (design §2.1):

```
Δsupply per pot $ = ratio / discountPercent − 1 / price
```

`ratio` is the index-4 hook ratio, `discountPercent` the lockable minter's discount, and `price` the phUSD execution
price in `buyAndBurn`. With the live `ratio = 50`, `discountPercent = 50`:

- at **$1.00**: `50/50 − 1/1.00 = 0` (neutral)
- at **$0.88**: `50/50 − 1/0.88 = −0.1364` (deflationary)

Per dollar minted, by kind. "Hook" is the protocol-token Uniboost's own mint-debt hook (ratio 50 on V1, none on
V2). "Pot" is the donated share, then run through the formula above:

| Kind | Hook phUSD per $ | Pot share | **Δ phUSD per $ at $1.00** | **Δ phUSD per $ at $0.88** |
|---|---|---|---|---|
| V1 protocol token (before cutover) | +0.50 | 50% | **+0.500** | **+0.432** |
| V2 protocol token | 0 | 50% | **0.000** | **−0.068** |
| Ratchet V2 (`nudgeSplit` 60) | 0 | 60% | **0.000** | **−0.082** |
| Existing V1 used to lock | 0 (already accrued) | 0 | 0 | 0 |

The pooled half of a V1/V2 mint buys the target token against WETH, so it has no phUSD effect. A V1 hook's mint
debt already accrued stays owed and is paid (design §2.3). It is past supply, not a per-dollar effect of new mints.
The deflation lands when `buyAndBurn` executes, not at mint.

---

### 3.5 The Ratchet V2 treasury split (`nudgeSplit`, phStaging2:161)

The cutover registers a `RatchetTreasurySplit` (yield-claim-nft:058) at index 11 from the start, at `nudgeSplit = 60`. There
is no stock Uniboost at index 11 and no later swap (phStaging2:157 planned one, at 25; it was retired unbroadcast). Price
(start 11.027061) and growth (1 bp) do not depend on the split, so §3.1 holds at any split: the 2 : 1 Ratchet V2 : EYE V2
price equalisation, and the order in which SCX V2 and FLX V2 join, stay the same. The split only decides where each
mint's USDC goes: `nudgeSplit` percent to the nudge pot, the rest to the treasury Safe, which leaves the protocol.

Let `s = nudgeSplit / 100`. Every Ratchet V2 pot figure scales linearly by `s`. The treasury share never reaches the pot.
OWNER can change `s` later, so the table gives other values too:

| `nudgeSplit` | Pot inflow per Ratchet V2 (at 11.027) | As steps (÷ 18.72) | **Self-funding** (share of the step it reserves) | Treasury per mint |
|---|---|---|---|---|
| 100 (kill switch, or treasury 0) | 11.027 USDC | 0.589 | **59%** | 0 |
| 75 | 8.270 USDC | 0.442 | **44%** | 2.757 USDC |
| **60 (live from the cutover)** | **6.616 USDC** | **0.353** | **35%** | **4.411 USDC** |
| 50 | 5.514 USDC | 0.295 | **29%** (same as a V2 protocol token) | 5.514 USDC |
| 25 | 2.757 USDC | 0.147 | **15%** | 8.270 USDC |
| 0 | 0 | 0 | **0%** (same as locking a V1 NFT) | 11.027 USDC |

At 60, a Ratchet V2 lock is 35% self-funding. That is still more than an EYE/SCX/FLX V2 lock (29%), so the §3.1 remark
that "the cheapest accepted NFT is also the one that funds the pot most" holds. It stops holding at `nudgeSplit = 50` and
below: lockers would still pick Ratchet V2 on price, while it funded the pot no better than a V2 protocol NFT. Re-read
this section before retuning to 50 or less.

**Lock lifetime (§3.3).** The release rate tracks the trailing 30 days of donations. So:

- **One lock.** Locking R = 10 with fresh Ratchet V2 adds `110.3 · s` USDC to the buffer. At 60 that is 66.2 USDC, about
  +2.2 USDC/day (+3.9% of today's ~56/day). At 100 it would be +3.7 USDC/day. An EYE V2 lock adds +1.8 USDC/day.
- **The mix of mint volume.** At 60, moving mint volume from V2 protocol NFTs onto Ratchet V2 raises that volume's pot
  contribution by 20% (60% vs 50%). At 100 the same move would double it. For the share of the rate that comes from
  Ratchet V2 mints, lifetimes are about `1/s` times as long as at 100: about 1.7× at 60.
- **Longer lifetimes are not a fault either.** The pot fills more slowly, so public batches come less often and a
  lock holder has longer to claim. `maxReservedSteps = 10` and the 1-hour relock cooldown still bound any one holder.

**phUSD supply (§3.4).** The treasury share is USDC leaving the protocol. It mints no phUSD and burns none. Only the
pot share goes through the LSP batch, so Ratchet V2's Δ phUSD per minted dollar is `s · (ratio / discountPercent −
1 / price)`:

| `nudgeSplit` | Δ phUSD per $ at $1.00 | Δ phUSD per $ at $0.88 |
|---|---|---|
| 100 | 0.000 | −0.136 |
| **60** | **0.000** | **−0.082** |
| 25 | 0.000 | −0.034 |
| 0 | 0.000 | 0.000 |

So the treasury split is never inflationary, at any value. It only reduces how deflationary a Ratchet V2 mint is below
peg. Inflation guard 4 (§5) covers the splitter's configuration.

## 4. Recommendation (needs the human's sign-off where it deviates from D2; it does not)

**Start prices and growth: confirm D2.**

| Index | NFT | Start price | Growth | Source |
|---|---|---|---|---|
| 8 | EYE V2 | `configs(1).price` live at cutover (11.027061 USDC at block 26662103) | 2 bp | V1 EYE |
| 9 | SCX V2 | `configs(2).price` live at cutover (11.040297) | 2 bp | V1 SCX |
| 10 | FLX V2 | `configs(3).price` live at cutover (11.160141) | 2 bp | V1 FLX |
| 11 | Ratchet V2 | `min(configs(1/2/3).price)` live at cutover (11.027061) | 1 bp | lowest protocol-token price |

Reasoning:

- **V2 = V1 counterpart price** makes the switch invisible to a buyer (no price jump), and there is no on-chain
  constraint that wants a different number. A lower V2 start would undercut V1's secondary value and invite a mint
  rush. A higher start only makes the epic's own goal, fresh pot-funding locks, more expensive.
- **Ratchet V2 at the lowest price and 1 bp** makes it the preferred fresh lock NFT (§3.1). That is the outcome the
  protocol wants: at `nudgeSplit = 60` it still funds the pot most per dollar (60% against 50%, §3.2) and is the most
  deflationary below $1 (§3.4). Starting it *above* the lowest V1 price would make EYE V2 (5.514 USDC of pot inflow per
  mint instead of 6.616) the preferred lock NFT until the prices crossed. That costs pot inflow and buys nothing.
- **The split does not change the prices.** Start price, growth and gate parameters are the same at 60 as at 100.
- **Growth.** 2 bp for V2 keeps today's protocol-token curve. 1 bp for Ratchet V2 matches the index-4 step's own
  growth, so Ratchet V2's lock margin (`P0 − price`) erodes no faster than the step price rises. 0 bp, like Ratchet V1,
  was considered and rejected: an unbounded supply at a fixed price removes the only brake on lock demand.
- 156 re-reads the live V1 prices at cutover. If any V1 mint lands before the broadcast, those prices move by
  2 bp per mint, and that is still D2.

**StepLockGate parameters: no change needed.**

- `acceptedIndex`: add 8, 9, 10, 11 (`setAcceptedIndex(i, true)`, no price check). Keep 1/2/3 accepted so the V1
  inventory stays usable. Keep 7 unaccepted (Ratchet V1 is not a lock currency today, and adding it is out of
  scope).
- `maxPriceSpreadBps = 10`: leave it. It is inert while the gate stays enabled. Changing it would not bound
  anything, and it would suggest a guard that no longer runs. **Never `disable()` the gate** (D7): with the spread
  already at 120.7 bp, `enable()` would revert until the owner raised `maxPriceSpreadBps` past the live spread. If an
  emergency ever needs a disable/enable cycle, the owner must first raise `maxPriceSpreadBps` (it has no upper bound).
  That is a human decision at the time, not a cutover step. The other `enable()` check (`P0 > max accepted price`)
  holds by a wide margin (18.72 vs 11.16).
- `maxReservedSteps = 10`, `relockCooldownHours = 1`: leave them. Faster pot filling shortens lifetimes (§3.3), but
  a holder of 10 steps still has about 1.8 days even at twice today's rate. Revisit the cooldown only if one party
  keeps winning the relock race once locks turn over faster.

---

## 5. Inflation guards

**Normative.** phStaging2:156's verifier enforces all four, and any later script that touches these settings must
keep them. A change that breaks one reopens the protocol-token phUSD leak (design §2.1).

1. **V2 and Ratchet V2 hooks stay no-op.** The dispatcher at each of indices 8, 9, 10 (a `Uniboost`) and 11 (a
   `RatchetTreasurySplit`) must hold a `DefaultDispatchHook`, checked by **codehash equality** against a
   `DefaultDispatchHook` built by the same broadcast. Both contracts deploy one in their constructor. No mint-debt hook, ever. `setHook` is owner-only, so this guards
   against a mistake, not an attacker. (Reference: index 5's default hook `0x456E…da74` has codehash
   `0x0e04f05e…b4ac` at block 26662103. Compiler settings can change the hash, so prefer the same-broadcast
   comparison.)
2. **V1 minting stays disabled for good.** `NFTMinterV2.configs(i).disabled == true` for `i ∈ {1, 2, 3, 7}`.
   Re-enabling any of them reopens the leak and the staking commons problem (design §2.2). `burn` ignores `disabled`,
   so V1 holders keep Bonfire and the lock.
3. **The index-4 hook ratio stays at or below `discountPercent`.** The index-4 mint-debt hook `ratio()` (live 50,
   `BalancerPoolerMintDebtHook 0x4A26…bEd7`) must be `≤` the lockable minter's `discountPercent()` (live 50).
   Per pot dollar the LSP batch changes phUSD supply by

   ```
   Δsupply per pot $ = ratio / discountPercent − 1 / price
   ```

   Worked example at the live 50 / 50:
   - phUSD at **$1.00**: `50/50 − 1/1.00 = 0`. Neutral.
   - phUSD at **$0.88**: `50/50 − 1/0.88 = 1 − 1.1364 = −0.136` phUSD per pot dollar. Deflationary.
   - Counter-example, if the ratio were above the discount (only reachable by swapping in a hook with a higher
     `MAX_RATIO`, since this hook caps at 50 and the minter floors a non-zero discount at 50): ratio 60, discount 50,
     at $1.00 gives `1.2 − 1 = +0.2`. Inflationary at peg, whichever NFT funded the pot.

   Today the bounds make this hold by construction (`ratio ≤ MAX_RATIO = 50 ≤ MIN_DISCOUNT_PERCENT = 50`). It
   breaks only if the lockable minter's `mintDebtHook` is repointed to a hook with a higher cap, or if
   `setDiscountPercent(0)` is used, which stops batches instead. Any script that repoints the hook or changes
   either value must assert the inequality.
4. **Ratchet V2 sends its whole price to the pot and the treasury Safe, at the configured split.** Index 11 is the
   `RatchetTreasurySplit`, and the cutover's end state and the verifier require all of:
   - owner OWNER, minter NFTMinterV2, prime USDC, not paused, registered at 11 with 1 bp growth;
   - recipient the lockable minter and streamer NudgeStreamerV2, with the (lockable minter, USDC) stream registered and
     USDC whitelisted on the lockable minter (otherwise every mint at 11 reverts);
   - `treasury` equal to the pinned Phoenix Treasury Safe `0xB6B021c0df82Fb07E33bc58E2f844B04D1cB478D`, and never OWNER;
   - `nudgeSplit == 60`.

   No split is inflationary (§3.5). The guard is there so the two shares go where the owner decided. Nothing is pooled or
   retained on the dispatcher. Stray USDC sent to it by someone else only logs a WARN. A later retune or kill switch turns
   the verifier red on purpose: see `docs/runbooks/protocol-nft-v2-cutover.md`.
