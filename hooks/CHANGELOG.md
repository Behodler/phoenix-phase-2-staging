# Changelog

All notable changes to the @behodler/phase2-wagmi-hooks package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.29.1] - 2026-12-17

Story-150 (btc-batch-multipool). Adds `multiPoolerV2Abi`, generated from yield-claim-nft:057, which phase-2-staging
now pins (`lib/yield-claim-nft` `aadeaea` -> `a3af232`). Additive only: no existing export changes. Published with
`npm run update:hooks` (patch bump).

### Added (`multiPoolerV2Abi`)
- `execute((address uniboost, uint256 amountIn, uint256 minPairOut, uint256 minTargetOut, uint256 minLP)[] pools,
  (address accumulator, uint256 usdcIn, uint256 minWbtcOut, uint256 deadline)[] buys)`: pools every Uniboost row,
  then runs every `UsdcToWbtcAccumulator.buy` row, all-or-nothing. `onlyPooler`.
- `pooler()`, `setPooler(address)` (owner; `address(0)` disables batching), `owner()`.
- Events `PoolerSet(previousPooler, newPooler)`, `BatchExecuted(pooler, poolCount, buyCount)`.

### Address keys (NOT in this package)
This package carries ABIs only. The new `ContractAddresses` keys `MultiPoolerV2`, `WbtcBatchNFTMinter` and
`UniswapV3QuoterV2` reach phlimbo-ui by copying `server/deployments/addresses.ts` and the address books, not through
this package. On mainnet, `MultiPoolerV2` and `WbtcBatchNFTMinter` stay zero placeholders until the human broadcasts
phStaging2:151; gate on a non-zero address. `WbtcBatchNFTMinter` is a plain `BatchNFTMinter` (existing
`batchNftMinterAbi`) pinned to index 5 (Bitcoin Buildup).

## [0.29.0] - 2026-12-03

Story-148 (step-lock relock cooldown). `stepLockGateAbi` and `batchNftMinterNudgeDiscountLockableAbi` regenerated
from nft-staking:045 + nft-staking:046, which phase-2-staging now pins (`lib/nft-staking` `54a5c41` -> `f9bfb91`).
046 replaces the gate's public-batch gap rule with a global, owner-set **relock cooldown** in whole hours
(1 h at deploy, bounds 1-168). **Breaking for `stepLockGateAbi` only**: `publicBatchRequired()` and
`StepLock__PublicBatchRequired` are gone. The lockable minter's change (045) is additive: one new error. No other
export changes. **Not published — the human publishes.**

### How the relock cooldown works
- Every lock end starts it: the holder's claim, a public batch that ends a LAPSED lock, and the owner's
  `clearLock()` all set `lockEndedAt` to that block's timestamp.
- Until `relockAllowedAt()` (= `lockEndedAt + relockCooldownHours * 3600`, or 0 before any lock has ever
  ended) nobody, the previous holder included, can open a NEW lock: the ERC1155 lock transfer reverts
  **`StepLock__RelockCooldown(allowedAt)`** and the NFTs stay with the sender. Decode `allowedAt` from that
  error to tell the user when they can lock. Extensions of a live lock are never blocked.
- **UI countdown**: read `relockAllowedAt()` and compare it with the latest block timestamp. It tracks owner
  changes at once (an owner change applies to a cooldown that is already running), so re-read it rather than
  caching a deadline.
- A public batch no longer has to run between two locks; `publicBatchRequired()` no longer exists to poll.

### Changed (`stepLockGateAbi`)
- Removed `publicBatchRequired()` and the error `StepLock__PublicBatchRequired()`.
- Constructor gains a LAST parameter `relockCooldownHours_` (`uint256`, whole hours, `[1, 168]`).
- Added views `relockCooldownHours()`, `lockEndedAt()`, `relockAllowedAt()`, and the constants
  `MIN_RELOCK_COOLDOWN_HOURS()` (1) and `MAX_RELOCK_COOLDOWN_HOURS()` (168).
- Added owner setter `setRelockCooldownHours(uint256)`.
- Added errors `StepLock__RelockCooldown(uint256 allowedAt)` and
  `StepLock__RelockCooldownOutOfRange(uint256 hours_)`.
- Added event `RelockCooldownSet(uint256 previous, uint256 current)` (emitted by the constructor with
  `previous` 0, and by every `setRelockCooldownHours`).
- Behaviour (045, no ABI change): a pause of the lockable minter freezes the metered pot, so time spent paused
  cannot lapse a lock. `clearLock()` forfeits only a lock the holder could have claimed; it REFUNDS the escrow
  when the lock is live, `potSteps()` reverts, the minter is paused, the minter's `lockGate()` is not this gate,
  or NFTMinterV2 is paused.

### Changed (`batchNftMinterNudgeDiscountLockableAbi`, nft-staking:045)
- Added error `BatchMint__UnpauseSettleFailed()`: `unpause()` reverts with it if the stream checkpoint cannot be
  settled. Pause-aware metering: stream accrual during a pause is not credited to the metered pot. No function,
  event or existing error changed. `paused()` was already exported.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
- No key changes. `StepLockGate` keeps its key; the anvil addresses are unchanged (same deploy order and nonces).

### Not published
Regenerated, version-bumped and logged here only. `update:hooks` / `publish:hooks` were not run;
publishing is the human's step.

## [0.28.0] - 2026-12-01

Story-146 (step-lock escrow). `stepLockGateAbi` regenerated from the escrow `StepLockGate`
(nft-staking:043, with 044's `clearLock` fix), which phase-2-staging now pins (`lib/nft-staking`
`cfafe82` -> `54a5c41`). **Breaking for `stepLockGateAbi` only**: `lock(index, steps)` is gone. No other
export changes. **Not published — the human publishes.**

### How to lock now
- A lock is an ERC1155 transfer to the gate, made on NFTMinterV2 (the protocol ERC1155, the gate's
  `nftToken()`): `safeBatchTransferFrom(holder, gate, ids, amounts, "")` (or `safeTransferFrom` for a
  single id), any mix of accepted indices 1/2/3. **`operator == from`**: the holder must send their own
  NFTs; an approved operator's transfer reverts `StepLock__OperatorNotHolder`. No approval to the gate
  is needed.
- `reserved = Σ amounts`. A NEW lock burns one NFT of `ids[0]` at once; the rest is held in escrow. An
  extension by the live holder escrows everything and burns nothing. Admission errors are unchanged
  (`StepLock__Locked`, `StepLock__PublicBatchRequired`, `StepLock__WouldBeLapsed`, ...) and bubble up
  through the ERC1155 transfer.

### How to collect a refund
- When the holder's `batchMint` delivers `k` free NFTs, `k` NFTs are burned in total (the compulsory one
  plus `k - 1` from escrow, ascending index); the rest is owed. Read `owed(holder, id)` and collect with
  **`withdraw(ids)`** (pull only; reverts `StepLock__NothingOwed` when nothing is owed for any id).
- `clearLock()` (owner) on a LIVE lock also makes the whole escrow owed to the holder.

### Lapse forfeits
- A public batch that ends a LAPSED lock burns the whole escrow; nothing is owed back. `clearLock()` on a
  lapsed lock forfeits the same way (nft-staking:044).

### Changed (`stepLockGateAbi`)
- Removed `lock(index, steps)`.
- Constructor gains `nftToken_` (`IERC1155`); new view `nftToken()`.
- Added `onERC1155Received` / `onERC1155BatchReceived` (the lock hooks), `supportsInterface`.
- Added `settle()` (permissionless, idempotent: burns anything still pending) and `withdraw(ids)`.
- Added escrow views: `escrow()` -> `(ids, amounts)`, `escrowOf(id)`, `owed(holder, id)`, `totalOwed(id)`,
  `pendingBurn(id)`, `pendingBurnIndices()`, `accounting(id)` -> `(balance, accounted)` (must be equal).
- Added owner `rescueERC20(token, to, amount)` (stray ERC20s only, never to `owner()`; there is no NFT
  rescue).
- Events: `Locked` / `LockExtended` now carry `(holder, ids, amounts, reserved, potSteps)`; `LockClaimed`
  carries `k` and `refunded`; `LockLapsed` gains `forfeited` (`holder, reserved, potSteps, forfeited`);
  `LockCleared` gains `refunded` (`holder, reserved, refunded`; 0 when a lapsed lock is cleared, after a
  `LockLapsed`). New: `Settled(id, amount)`, `BurnDeferred(id, amount)`,
  `Withdrawn(holder, ids, amounts)`, `ERC20Rescued(token, to, amount)`.
- New errors include `StepLock__WrongToken`, `StepLock__MintRejected`, `StepLock__OperatorNotHolder`,
  `StepLock__NothingOwed`, `StepLock__RecipientIsOwner`.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
- No key changes. `StepLockGate` keeps its key; the anvil address is unchanged (same deploy nonce).

### Not published
Regenerated, version-bumped and logged here only. `update:hooks` / `publish:hooks` were not run;
publishing is the human's step.

## [0.27.0] - 2026-11-28

Story-141 (step-lock). Adds the ABIs of `BatchNFTMinterNudgeDiscountLockable`, `StepLockGate` and
`NudgeStreamerV2` (nft-staking:036-042) and `UsdcToWbtcAccumulator` (yield-claim-nft:054), which
phase-2-staging now pins (`lib/nft-staking` `d7eb782` -> `cfafe82`, `lib/yield-claim-nft` `c5ad56d` ->
`aadeaea`) and DeployMocks deploys in Phase 11.21. Strictly additive: no existing export changes or
disappears. **Not published — the human publishes.**

### Added
- `batchNftMinterNudgeDiscountLockableAbi` — the lockable successor to the nudge-discount minter. Same
  surface as `batchNftMinterNudgeDiscountAbi`, plus:
  - `lockGate()`, `setLockGate(gate)`;
  - `previewBatchFor(caller)` returns the `previewBatch` fields capped by the caller's lock, plus
    `lockedOut` (true when `batchMint` from `caller` would revert at the gate). A holder must call
    `batchMint` directly (the holder is `msg.sender`);
  - `potSteps()` — uncapped whole METERED steps (lapse figure); `batchPotSteps()` — the batch-sizing
    figure (nft-staking:042 rename of 041's `rawPotSteps`; equals `potSteps()` with a streamer set);
  - `sweepUnmetered()` (permissionless) and `SWEEP_FLOOR_USDC()` (`1e6`): unmetered pot of at least
    1 USDC is pushed into the NudgeStreamerV2 stream; dust below it is never batchable;
  - `streamedPotUSDC()`, `availablePotUSDC()`.
- `stepLockGateAbi`
  - `lock(index, steps)` burns `steps` NFTs of an accepted index (1/2/3) from `msg.sender`;
  - `lockInfo()` returns `(holder, reserved, live)`; `previewCap(caller, potSteps)`;
    `publicBatchRequired()`, `enabled()`, `acceptedIndex(i)`, `acceptedIndices()`,
    `maxReservedSteps()`, `maxPriceSpreadBps()`, `NFTS_PER_STEP()`;
  - errors `StepLock__Locked(holder, reserved)`, `StepLock__PublicBatchRequired()`,
    `StepLock__WouldBeLapsed(potSteps, reserved)`, `StepLock__NotEnabled()`, and the rest;
  - owner `enable()` / `disable()` / `clearLock()` and setters; `pause()` / `unpause()` via PauserV2.
- `nudgeStreamerV2Abi` — the metered streamer: `streams(minter, token)`, `pendingStream`,
  `totalStreamed(minter, token)`, `collectNudge`, `minRestart(token)` / `setMinRestart`,
  `hasStream(token)`, owner `rescueFromStream(minter, token, to, amount)` and `rescueERC20` (never to
  the owner).
- `usdcToWbtcAccumulatorAbi` — the index-5 dispatcher: `primeToken()` (USDC), `targetToken()` (WBTC),
  authorised `buy(usdcIn, minWbtcOut, deadline)`, `treasuryRecipient()` (unset at deploy),
  `rescueERC20(token, amount)` (to `treasuryRecipient` only), `router()`, `poolFee()`. Index 5 now
  mints with **USDC** approvals at the equalised protocol-NFT price (growth 2 bp).

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
- `NudgeDiscountLockableBatchMinter`, `StepLockGate`, `NudgeStreamerV2`, `UsdcToWbtcAccumulator` —
  anvil addresses; zero placeholders on Sepolia and mainnet until those deploys.
- `NudgeDiscountBatchMinter` still resolves to the OLD minter, frozen on anvil (off PauserV2, paused).
- `GatherWBTC` kept: the retired index-5 dispatcher, address unchanged.

### Not published
Regenerated, version-bumped and logged here only. `update:hooks` / `publish:hooks` were not run;
publishing is the human's step.

## [0.26.0] - 2026-11-21

Story-138 (antimatter-boost). Adds the ABI of `AntimatterBooster` (antimatter:005), which
phase-2-staging now pins (`lib/antimatter` `a5570ce` -> `70ea8f3`, purely additive) and DeployMocks
deploys in Phase 11.20. Strictly additive: no existing export changes or disappears. Not published.

### Added
- `antimatterBoosterAbi`
  - `boostedAnnihilate(stable, recipient, amount, minPhUSDOut)` returns `totalOut`. Pulls `amount`
    Antimatter and the matching stable half from the caller (approve BOTH to the booster), annihilates
    through `Antimatter`, then mints `floor(base * boostBps / 10_000)` phUSD on top to `recipient`.
    `minPhUSDOut` is checked against base + bonus. Reverts if the stable is ineligible.
  - `previewBoost(stable, amount)` (view, never reverts) returns
    `(eligible, reason, stableQty18, totalQty18, expectedBase, expectedBonus)`. Eligible iff the
    stable's minter principal is at most 1/6 of the tracked total (`THRESHOLD_DENOMINATOR = 6`).
  - `boostBps()`, `trackedStables()`, `isTracked(stable)`, `paused()`, `pauser()`.
- `ContractAddresses.AntimatterBooster` (anvil address; zero placeholder on Sepolia and mainnet).

## [0.25.0] - 2026-11-12

Story-118 (nudge-discount). Adds the ABI of `BatchNFTMinterNudgeDiscount` (nft-staking:033, with the
audit-27 fixes nft-staking:034 M-01/L-04 and nft-staking:035 L-01), which phase-2-staging now pins
(`lib/nft-staking` `9611312` -> `d7eb782`). It replaces the multi-token minter as the index-4 nudge
donor sink: the USDC nudge pot no longer pays out to a batcher but SETS a pot-sized discount batch,
and the pot itself is reserved for a later authorised `buyAndBurn`. Strictly additive: no existing
export changes or disappears. Not published.

`0.23.0` was reserved for this story but phStaging2:130 landed first and released `0.24.0`, so this
release takes the next free minor above it.

### Added
- `batchNftMinterNudgeDiscountAbi`
  - `batchMint(expectedTotal, quotedBoost, recipient, maxPayment, bonusTokens, bonusMinRewards)`
    returns `(totalPaid, free, paid)`. Pass `expectedTotal = previewBatch().total`,
    `quotedBoost = previewBoost().boost`, a `maxPayment` of at least `previewBatch().paidCost` (in the
    index-4 prime token, USDS), and `bonusTokens = getBonusTokens()` with `bonusMinRewards` parallel to
    it from the SAME read. `free` NFTs come from `NFTMinterV2.mintFor` (no payment, no price growth);
    `paid` NFTs go through the normal `mint`. The recipient never receives the USDC pot; every bonus
    token balance (phUSD, Kendu) is paid in full on every batch.
  - `previewBatch()` (view) returns `(free, total, paid, paidCost, owed, potUSD, nextStepUSDC)`;
    `previewBoost()` (view) returns `(overflowFree, boost, effectivePercent, reservedUSDC)`. Batch
    fields read zero when the pot is below one NFT (`nextStepUSDC` is the USDC still needed).
  - `buyAndBurn(usdcIn, minPhusdOut, deadline)`: authorised buyers only (`setAuthorizedBuyer`,
    `incrementAuthVersion` kill switch). USDC -> PSM -> USDS -> sUSDS -> UniV2 -> phUSD; the owed share
    goes to NFTStaker, the extra is split by `burnPercent` between a burn and NFTStaker.
  - Views `getBonusTokens()`, `getNudgeTokens()`, `isNudgeToken()`, `availablePotUSDC()`,
    `pendingBuyUSDC()`, `pendingStakerPhUSD()`, `boostDonationSafe()`, and getters for every setting
    (`discountToken`, `discountPercent`, `burnPercent`, `maxFreePerBatch`, `overflowNFTsPerBoostPoint`,
    `maxBoost`, `nftStaker`, `mintDebtHook`, `psm`, `sUSDS`, `router`, `pair`, `phUSD`, `authVersion`,
    `buyerAuthVersion`, `MIN_DISCOUNT_PERCENT` = 50, `MAX_DISCOUNT_PERCENT` = 99).
  - Owner setters (each emits an event): `setDiscountToken`, `setDiscountPercent` ({0} or 50..99),
    `setMaxFreePerBatch`, `setOverflowNFTsPerBoostPoint`, `setMaxBoost`, `setBurnPercent`,
    `setNFTStaker`, `setMintDebtHook`, `setPSM`, `setSUSDS`, `setSwapRoute`, `setAuthorizedBuyer`,
    `incrementAuthVersion`, plus the inherited `setTokenMinter`, `setDispatcherIndex`,
    `setNudgeTokenWhitelist`, `setNudgeStreamer`, `setPauser`, `rescueERC20`.
  - Events `BatchMinted`, `BoughtAndBurned`, `TempDiscountApplied`, `NudgePaid`, and the setter events.
  - Errors include `BatchMint__TotalMismatch`, `BatchMint__MaxPaymentExceeded`,
    `BatchMint__NoDiscountAvailable`, `BatchMint__BoostNotAvailable`, `BatchMint__BonusTokenMismatch`
    (a stale `bonusTokens` read), `BatchMint__ArrayLengthMismatch`, `BatchMint__RewardBelowMinimum`,
    `BatchMint__UnauthorizedBuyer` and `BatchMint__BuyExceedsReserve`.

### Unchanged
- `batchNftMinterMultiTokenAbi` is kept. The multi-token minter stays deployed under the
  `BatchNFTMinter` key and the UI keeps using it until phlimbo-ui:091, but on anvil it no longer
  receives donations.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
New key `NudgeDiscountBatchMinter`: deployed on anvil (DeployMocks Phase 11.18, which also repoints
every local USDC donor to it); a zero placeholder on Sepolia and mainnet until the phStaging2:119
cutover. Gate the UI on a non-zero address. The `BatchNFTMinter` key is unchanged.

## [0.24.0] - 2026-11-07

Story-130 (nft-bonfire). Regenerates `stableYieldAccumulatorAbi` from yield-accumulator:029
(audit-15 M-01), which phase-2-staging now pins (`lib/stable-yield-accumulator` `6eab35c` ->
`105f22b`, which also carries yield-accumulator:028's optional NFT claim gate). The SYA now fails
closed on tokens that `setTokenConfig` never configured. **Breaking** for anyone who reads
`tokenConfigs` positionally. Not published.

`0.23.0` is skipped on purpose: it is reserved for phStaging2:118. If 118 lands after this release,
it takes the next free minor version above this one.

### Changed (breaking)
- `stableYieldAccumulatorAbi.tokenConfigs(address)` now returns
  `(uint8 decimals, uint256 normalizedExchangeRate, bool paused, bool configured)`. It returned
  three values before. Positional consumers must take the 4th field.
- `stableYieldAccumulatorAbi.getTokenConfig(address)` now returns the 4-field `TokenConfig` struct
  (`decimals`, `normalizedExchangeRate`, `paused`, `configured`).
- **Live mainnet SYA**: until phStaging2:131 deploys the gate-free 029 SYA and the human broadcasts
  it, the mainnet `StableYieldAccumulator` is the pre-029 build. Its `tokenConfigs` / `getTokenConfig`
  return 3 words, so this ABI cannot decode them there. Every other function is unchanged.

### Added
- Error `TokenNotConfigured(address token)`. `setRewardToken`, `addYieldStrategy` and the internal
  normalize/denormalize paths (so `claim` and `calculateClaimAmount` too) revert with it for a token
  that has no config.
- Error `InvalidExchangeRate()`. `setTokenConfig` reverts with it when `normalizedExchangeRate == 0`.
  It also rejects `decimals == 0` with the existing `InvalidDecimals`, so the valid range is 1..18.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
No new key. On anvil, the new terminal DeployMocks Phase 11.17 turns the SYA claim gate off
(`nftMinter() == address(0)`, so `canClaim` is true for everyone). No address moves.

## [0.22.0] - 2026-11-03

Story-127 (global-pauser-v2). Adds the ABI of `PauserV2` (Behodler/pauser, pauser-RM:003), the
global emergency pause that tolerates registrants in known-benign states. DeployMocks Phase 11.16
deploys it on anvil and rotates every live V1 registrant onto it. Strictly additive: `pauserAbi` (V1)
is kept and no existing export changes or disappears. Not published.

### Added
- `pauserV2Abi`
  - Every V1 function and event keeps its signature (`pause()`, owner `unpause()`, `register`,
    `unregister`, `config`, `getPausableContracts()`, `isRegistered`, `eyeToken()`, `eyeBurnAmount()`),
    so a V1 consumer works against V2 unchanged.
  - `pause()` (EYE-burning, permissionless) skips a registrant only on positive evidence of a benign
    state (no code, another pauser, already paused) and emits `PauseSkipped(c, reason)`; it reverts
    `"PauserV2: nothing to pause"` when every registrant was skipped.
  - `unpause()` is per-registrant tolerant: `UnpauseSkipped(c, reason)` and `UnpauseFailed(c, reason)`;
    re-running it is the recovery path.
  - `health()` (view) returns `(notPauser, alreadyPaused, noPausedGetter, unreachable)` address arrays:
    whether a `pause()` would reach every registrant, for a Safety/Admin panel.
  - `SkipReason` enum: `NO_CODE`, `NOT_PAUSER`, `ALREADY_PAUSED`, `NOT_PAUSED`, `UNREACHABLE`.
  - `unregister` is unconditional in V2.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
No new key. On anvil the existing `Pauser` key now resolves to the PauserV2 address (DeployMocks
Phase 11.16); V1 stays deployed, orphaned, at its old address. Sepolia and mainnet are unchanged
(mainnet: phStaging2:128).

## [0.21.0] - 2026-11-02

Story-125 (nft-bonfire). Adds the ABI of `NFTBonfire` (yield-claim-nft, audited run 23), which lets a
holder burn one of their own NFTMinterV2 claim NFTs for the antimatter pot that has accrued since the
last burn. DeployMocks Phase 11.15 deploys and wires it on anvil (10 AM/day, 100 AM cap). Strictly
additive: no existing export changes or disappears. Not published.

### Added
- `nftBonfireAbi`
  - `burn(tokenId, minPayout)` returns `payout`. Always burns ONE unit from `msg.sender` (no holder
    argument, no ERC1155 approval needed) and mints the whole pot in Antimatter to the caller, then
    resets the pot to zero. Reverts `NFTBonfire__BurningDisabled` while `ratePerDay == 0`,
    `NFTBonfire__PayoutBelowMinimum(payout, minPayout)` below the caller's floor, and `EnforcedPause`
    while paused. The pot can be front-run (audit Q-26): pass a `minPayout` derived from
    `pendingPayout()`.
  - `pendingPayout()` (view): the current pot, `accruedStored + elapsed * ratePerDay / 1 days`, capped
    at `maxPayout` when that is non-zero.
  - Getters `ratePerDay()`, `maxPayout()`, `accruedStored()`, `lastUpdate()`, `pauser()`, `paused()`,
    `owner()`, and immutables `nftMinter()` / `antimatter()`.
  - Owner setters `setRatePerDay`, `setMaxPayout`, `setPauser`; pauser-only `pause` / `unpause`.
  - Events `Burned(burner, tokenId, payout)`, `RatePerDayUpdated`, `MaxPayoutUpdated`, `PauserChanged`.
  - Pausing NFTMinterV2 does NOT stop bonfire burns; the bonfire is registered with the global Pauser
    in its own right.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
New key `NFTBonfire`: deployed on anvil (DeployMocks Phase 11.15); a zero placeholder on Sepolia and
mainnet until a later cutover story deploys it. Gate the UI on a non-zero address.

## [0.20.0] - 2026-10-29

Story-121 (balancer-lp-migrator). Adds the ABI of `BalancerLPMigrator`, the user-facing helper that
moves a holder's Balancer V3 phUSD/sUSDS BPT into the Uniswap V2 phUSD/sUSDS pair in one transaction,
for a later phlimbo-ui migration modal. It is a deliberate, commented exception to the
`wagmi.config.ts` DeployMocks rule: the contract is mainnet-only (anvil has no Balancer V3), and it
is short-lived (BIP-928 wind-down). Strictly additive: no existing export changes or disappears.
Not published.

### Added
- `balancerLpMigratorAbi`
  - `migrate(bptAmount, minSUSDSOut, minPhUSDOut, amountSUSDSMin, amountPhUSDMin, to, deadline)`
    returns `(sUSDSOut, phUSDOut, liquidity, sUSDSRefund, phUSDRefund)`. All four minimums must be
    non-zero. The exit mode is chosen **on-chain**: proportional while the pool is live; recovery
    when the pool is already in Recovery Mode, or when the pool or the Vault is paused (the migrator
    then calls the permissionless `enableRecoveryMode` itself). LP goes to `to`; the leftover sUSDS or
    phUSD is refunded to the caller as the raw token.
  - `previewMigrate(bptAmount)` (view) returns `(sUSDSOut, phUSDOut, sUSDSUsed, phUSDUsed,
    leftoverToken, leftoverAmount, recoveryMode, expectedLiquidity)`. Derive the slippage floors and
    the leftover warning from it.
  - Immutable getters `pool()` (the BPT), `pair()` (the V2 phUSD/sUSDS pair), `sUSDS()`, `phUSD()`,
    `vault()`, `v3Router()`, `uniRouter()`, plus `sUSDSIndex()` / `phUSDIndex()`.
  - Event `Migrated(user, to, bptAmount, recoveryMode, sUSDSOut, phUSDOut, liquidity, sUSDSRefund,
    phUSDRefund)`.
  - The BPT is a plain ERC20 and this package carries no generic ERC20 ABI. Read its `balanceOf` /
    `allowance(user, migrator)` and send `approve(migrator, amount)` with viem's `erc20Abi` (viem is
    already a peer dependency) at the address `pool()` returns.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
New key `BalancerLPMigrator`: a zero placeholder on anvil and Sepolia (nothing deploys it there), and
a zero placeholder on mainnet until the human broadcasts `balancer-lp-migrator:broadcast`. Gate the
modal on a non-zero address. The BPT has no key (story 107 removed the Balancer keys): read it from
`pool()`.

## [0.19.0] - 2026-10-28

Story-120 (antimatter-route). `UniswapHelper` is upgraded in place to also route Antimatter (AM).
**Additive for callers**: every existing function, event and error keeps its signature, so the
phUSD routes work unchanged against the helper deployed on mainnet today. The constructor gains
one argument, so the ABI's `constructor` entry changes. Not published.

### Changed
- `uniswapHelperAbi`
  - Constructor: new `antimatter_` address, between `curveUsdePool_` and `v3Fee_` (15 args).
  - Added getters `antimatter()` and `amPair()`. `amPair()` is `factory.getPair(sUSDS, AM)`,
    resolved at call time, and is zero until the AM/sUSDS pair exists.
  - Added AM swaps: `swapToAM` / `swapFromAM` (DOLA, USDC, USDe, USDS, sUSDS),
    `swapETHToAM` / `swapAMToETH`, and `swapPhUSDToAM` / `swapAMToPhUSD`. The phUSD <-> AM
    swaps make a single Router02 call over [phUSD, sUSDS, AM].
  - Added AM quotes: `quoteToAM` / `quoteFromAM` and `quotePhUSDToAM` / `quoteAMToPhUSD` (view),
    plus `quoteETHToAM` / `quoteAMToETH`, which are non-view (QuoterV2), so call them with
    `simulateContract` / `eth_call` only.
  - Added AM/sUSDS liquidity: `addLiquidityAMSUSDS` / `addLiquidityAMUSDS` and
    `removeLiquidityAMSUSDS` / `removeLiquidityAMUSDS`. The events are the existing
    `LiquidityAdded` / `LiquidityRemoved`: their `phusdIn` / `phusdOut` fields carry the AM
    amount, and the pair address tells the two pools apart.
  - Every AM function reverts `PairNotFound` while the AM/sUSDS pair does not exist. That is the
    state on mainnet (until the AM pool cutover and the helper redeploy) and on Sepolia.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
No key changes. The anvil `UniswapHelper` is redeployed at the same address (DeployMocks Phase 11.8,
whose CREATE nonce is unchanged). Gate the AM options on `AntimatterSusdsPair` being non-zero: it is
live on anvil and zero on mainnet and Sepolia.

## [0.18.0] - 2026-10-24

Story-106 (Balancexit, post-cutover). The mainnet BalancerPoolerV2 -> UniPoolerV2 cutover has
executed, so the anvil cutover rehearsal and the Balancer mocks are retired and DeployMocks no
longer deploys `BalancerPoolerV2`. **Breaking**: one ABI export is removed. Not published.

### Removed
- `balancerPoolerV2Abi` (and every hook generated from it). The pooler is retired on mainnet;
  index 4 is `UniPoolerV2` (`uniPoolerV2Abi`). Consumers still reading the old pooler for
  wind-down display must pin `0.17.x` or carry the ABI themselves.

### Unchanged
- `balancerPoolerMintDebtHookAbi` stays: the hook contract is live and unchanged, only its
  dispatcher moved to UniPoolerV2.
- `uniPoolerV2Abi` stays.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
No key changes. `BalancerPooler`, `BalancerPool`, `BalancerVault` and `BalancerRouter` are now
zero-address placeholders on anvil as well as Sepolia; they are removed by story 107 after the
wind-down. `BalancerPoolerMintDebtHook` is unchanged.

## [0.17.0] - 2026-10-12

Story-110 (Balancexit side-track). Adds the ABI for `UniswapHelper`, the stateless periphery
contract that turns every phUSD swap and phUSD/sUSDS liquidity operation into one transaction.
**Strictly additive**: no ABI export was removed and no existing ABI changed. Not published.

### Added
- `uniswapHelperAbi` — `swapToPhUSD` / `swapFromPhUSD` (DOLA, USDC, USDe, USDS, sUSDS),
  `swapETHToPhUSD` / `swapPhUSDToETH`, `addLiquiditySUSDS` / `addLiquidityUSDS`,
  `removeLiquiditySUSDS` / `removeLiquidityUSDS`, and the quotes. `quoteETHToPhUSD` and
  `quotePhUSDToETH` are non-view (Uniswap QuoterV2): call them with `simulateContract` /
  `eth_call` only.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
One new key: `UniswapHelper`. Live on anvil (DeployMocks Phase 11.8, against local V3/Curve venue
mocks, which have no keys of their own); a zero placeholder on mainnet until story 111's patcher
fills it after the mainnet broadcast, and on Sepolia (deployment there is out of scope).

## [0.16.0] - 2026-10-02

Story-102, Balancexit Stage 1c (end of Stage 1). Adds the ABI for the pooler that replaces
`BalancerPoolerV2` at NFTMinter dispatcher index 4. **Strictly additive**: no ABI export was
removed, and no existing ABI's content changed. Not yet published; publish after the Stage 1 audit.

### Added
- `uniPoolerV2Abi` — the UniswapV2 phUSD/sUSDS pooler (yield-claim-nft `UniPoolerV2`). Its
  `ContractAddresses` key is `UniPooler`. The admin pool action targets its zap, with slippage
  floors taken from `quotePool`.

### Address keys (phStaging2 `ContractAddresses`, not part of this package)
Three new keys accompany this release: `UniPooler` (the live index-4 dispatcher),
`PhusdSusdsPair` (the phUSD/sUSDS UniswapV2 pair) and `UniswapV2Router` (canonical Router02).
On mainnet `UniPooler` and `PhusdSusdsPair` are zero placeholders until the Stage 2 cutover.

### Unchanged
`balancerPoolerV2Abi` and `balancerPoolerMintDebtHookAbi` stay for the wind-down: the
`BalancerPooler` key keeps naming the retired pooler until the Balancer keys are removed in a
later release.

## [0.15.0] - 2026-09-12

Story-080 plus a scope cut. Two things happened at once: the stable farm moved from
`StableStaker` (now the frozen V1 snapshot) to `StableStakerV2`, which pays **Antimatter**
instead of phUSD, and the include list in `wagmi.config.ts` was re-scoped onto a single rule —
an ABI ships only if `script/DeployMocks.s.sol` (the `npm run dev` stack) actually deploys an
instance of that type. **This release removes ABI exports.** Every removal is a generation whose
mainnet cutover has already executed.

### Removed (breaking)
- `stableStakerAbi` — the farm it described no longer exists as a deployable type. There is no
  `out/StableStaker.sol/` artifact any more, so this export had been a frozen leftover carrying
  the V1 constructor shape since the stable-staker repo split. Replaced by `stableStakerV2Abi`.
- `phlimboV2Abi` and `migratorV2V3Abi` — the V2 → V3 cutover and its one-shot migration have run.
- `nftStakerDepletionAbi` and `nftStakerMigratorAbi` — the depletion-staker migration to V2 has run.
- `depositViewAbi` and `depositPageViewAbi` — both were typed against the V1/V2-shaped
  `IPhlimbo` and went with `PhlimboV2`. Use `depositPageViewV3Abi`, resolved through `ViewRouter`.
- `iPhlimboAbi` — same 3-tuple `userInfo` shape, which silently mis-decodes PhlimboV3's 4-tuple.
  Use `phlimboV3Abi`.

`nudgeRatchetDelayReleaseAbi` is also gone from the config, but it was never actually emitted:
the artifact it named had already stopped resolving, and `wagmi generate` drops an unresolved
include **silently**. Nothing depended on it.

### Added
- `antimatterAbi` — the ERC20 reward token StableStakerV2 pays.
- `stableStakerV2Abi` — replaces `stableStakerAbi`. Not a rename: the reward leg changed token
  and the surface grew. Gone are `phUSD`, `phusdPerDay`, `phusdPerSecond` and `accPhusdPerShare`;
  in their place are `antimatter`, `antimatterPerDay`, `antimatterPerSecond` and
  `accAntimatterPerShare`, alongside a claim gate (`claimEnabled` / `setClaimEnabled`, closed by
  default, so accrued rewards bank rather than pay until an owner opens it), auto-annihilation
  (`autoAnnihilate`, `autoAnnihilateAvailable`, `antimatterBurned`), and phUSD-mint accounting
  retained on the side (`phUSDMinted`, `phUSDPaid`, `phUSDMintAvailable`, `phUSDMinterContract`).
  New events: `AutoAnnihilated`, `ClaimEnabledSet`, `PrincipalDivergence`, `ProtocolPrincipalSwept`.
- `nudgeRatchetMintDebtHookAbi` — the mint-debt hook installed on the index-7 `NudgeRatchet`.
  It has had a `NudgeRatchetMintDebtHook` address key for some time; only the ABI was missing.

### Unchanged
No retained ABI's content changed in this release. `StableStakerV1` and `CrossVersionMigrator`
are still deployed by `DeployMocks` — purely as the source and the vehicle of the V1 → V2 cutover
rehearsal — but both are untracked, get no `ContractAddresses` key, and are therefore not exported.

## [0.14.0] - 2026-08-07

Story-078. The read side of the PhlimboV3 cutover. **This is the first published release since
0.12.0** — 0.13.0 was version-bumped in the repo but never pushed to the registry, so a consumer
upgrading from 0.12.0 receives both releases' contents at once. The 0.13.0 notes below therefore
apply to this upgrade too.

Strictly additive across both releases: no ABI export was removed, and no existing ABI's content
changed.

### Added
- `depositPageViewV3Abi` — `IPageView` implementation for the deposit page, typed against
  `IPhlimboV3`.

### UI-breaking note (not an ABI change)
**`DepositPageViewV3` is NOT a drop-in re-cast of `DepositPageView`, and the failure is silent.**
`PhlimboV3.userInfo` returns a **4**-tuple (`amount`, `phUSDDebt`, `stableDebt`, `promoDebt`)
where V1/V2 returned 3. Solidity's decoder tolerates extra trailing returndata for static types,
so pointing the old V1-typed page at a V3 farm does **not** revert — it returns
undefined-by-accident data carrying none of the promo fields. Field count grows 7 → 23.

Resolve the page through the router, never through a hardcoded address:
`address impl = await router.pages(keccak256("deposit"))`. This package deliberately ships **no
addresses** (`wagmi.config.ts` declares no `deployments:`), because a second address-resolution
path competing with `ViewRouter` is exactly how the mainnet deposit page sat on a stale view
unnoticed for months.

Two scaling traps in the returned array, both inherited unchanged from the predecessor so that
existing consumers are not silently broken by `1e18`:
- field 1 `phUSDRewardsPerSecond` is **RAW** (phUSD wei/second, not PRECISION-scaled)
- field 2 `stableRewardsPerSecond` and field 13 `promoRewardPerSecond` are **PRECISION-scaled**

Also note `pendingX` is **not** the user's entitlement: V3 banks a failed transfer or mint per
user and `pendingX` then reads zero by design. True entitlement is `pendingX + bank` — read
fields 20/21/22 (`unclaimablePromo` / `unclaimableStable` / `unclaimablePhUSD`) or a banked user
will be told they have nothing.

## [0.13.0] - 2026-08-04

Story-076. Phase 4e of the mainnet promotion-ready cutover: a new `PhlimboV3` farm and the
one-shot migration of the `PhlimboV2` user base into it. **Never published to the registry** —
see the 0.14.0 note above.

### Added
- `phlimboV3Abi` — the post-cutover farm. Adds a single rotating promotional reward slot
  (`promoPhase` is `0 = None`, `1 = Active`, `2 = Flushing`), staker enumeration
  (`stakerCount` / `stakerAt`), and non-reverting reward settlement with per-user banks
  (`claimUnclaimablePromo` / `claimUnclaimableStable` / `claimUnclaimablePhUSD`).
- `migratorV2V3Abi` — the transient V2→V3 migrator. Included for **event decoding**, not for
  calling: a misconfigured pass completes without reverting, and `UserMigrationSkipped` carries
  the raw revert data that tells a genuinely bad position apart from a wiring mistake.

### UI-breaking note (not an ABI change)
`stake`, `withdraw` and `claim` all take an explicit `user` argument on V3, gated on
`msg.sender == user || msg.sender == migrator`. The V1 shapes (`withdraw(uint256)`,
`claim()`, and the `withdraw(0)`-to-claim idiom) are gone; V3 exposes a first-class
`claim(address)`. While `promoPhase == Flushing` the contract is paused and `pendingPromo` is
frozen — read the promo phase and the paused flag together, or a UI shows a stalled counter with
no explanation.

## [0.12.0] - 2026-08-01

Story-072 mainnet promotion-ready cutover. ABIs regenerated against the pinned upstream tips
(`lib/nft-staking` @ `9611312`, `lib/yield-claim-nft` @ `9c18020`,
`lib/stable-yield-accumulator` @ `6eab35c`). 0.11.0 already named every contract in this
release, so the package `description` is unchanged; what moved is the ABI content below.

### Changed
- `batchNftMinterMultiTokenAbi`: **`BatchMint__RewardTokenIsPaymentToken` REMOVED.** `nft-staking:032`
  deleted the error and the `_resolvePaymentPath()` call from `setNudgeTokenWhitelist`'s add
  branch, so a reward token may now be whitelisted on a bare, unconfigured minter and the
  payment token may itself be a reward token. Any UI decoding that error must drop it.
- `nudgeStreamerAbi`: **`NudgeStreamer__ZeroReceived` ADDED.** `nft-staking:031` made
  `collectNudge` credit the MEASURED receipt (`min(balanceDelta, amount)`) rather than the
  requested amount, and revert when a non-zero request delivers a zero delta.

### UI-breaking note (not an ABI change)
`batchMint(count, recipient, paymentAmount, minRewards)` now runs against a THREE-token
whitelist (USDC / phUSD / Kendu) on the shared batch minter. `minRewards.length` must equal
`getNudgeTokens().length` or the call reverts `BatchMint__ArrayLengthMismatch`, and the token
order changes on removal (swap-and-pop), so callers must re-fetch `getNudgeTokens()`
immediately before each batch. Two batch-minter ABIs now coexist on mainnet: the multi-token
one on the shared minter, and the legacy `batchNftMinterAbi` on the four nudge-disabled
per-token UI entrypoints.

## [0.11.0] - 2026-07-31

Catch-up release: `generated.ts` was regenerated in story-073 without a version bump, so 0.10.1 on the registry was missing everything below.

### Added
- BatchNFTMinterMultiToken hooks — multi-token batch mint helper
- NudgeStreamer & NudgeRatchet hooks — story-073 nudge stream cutover
- NFTStakerDepletionV2 & NFTStakerMigrator hooks
- MockKendu hooks (local/test token)
- BalancerPoolerV2, Uniboost: `nudgeStreamer` / `setNudgeStreamer` + `NudgeStreamerUpdated` event
- StableYieldAccumulator: `nudgeStreamer` / `setNudgeStreamer`, `batchMinter`, reward-token setter, plus `NudgeStreamNotRegistered` / `NudgeStreamerNotConfigured` errors and `NudgeStreamerUpdated` / `RewardTokenUpdated` events

## [0.10.0] - 2026-06-27

### Added
- NFTStakerDepletion hooks — audited (M-01 fix) depletion-window staking model (nft-staking story-018/020)
- NFTStakerPriceScaled hooks — price-scaled staker variant (nft-staking)
- NudgeRatchetDelayRelease hooks — yield-claim-nft dispatcher wired at index 7 (story-043)
- Uniboost & UniboostMintDebtHook hooks — buy-and-pool UniV2 dispatcher + mint-debt hook (yield-claim-nft story-040/041)

### Removed
- NFTMinter, BalancerPooler, BurnerV2, NFTMigrator (NFT V1) hooks — removed upstream in yield-claim-nft story-039's src flatten

## [0.9.0] - 2026-06-16

### Added
- ERC4626YieldStrategy & ERC4626MarketYieldStrategy: `previewDeposit` / `previewRedeem` view functions
- ERC4626YieldStrategy & ERC4626MarketYieldStrategy: set-aside-buffer recipient wiring — `setAsideBufferRecipient` (getter), `setSetAsideBufferRecipient` (setter), and `SetAsideBufferRecipientSet` event

### Removed
- Burner and Gather (NFT V1) hooks — V1 contracts removed from the build (story 059)

## [0.8.0] - 2026-06-03

### Added
- StableStaker hooks (ERC4626-style staking vault for stablecoins with a configurable set-aside buffer, wired into the global Pauser)

## [0.5.0] - 2026-04-29

### Added
- NFTStaker hooks (Masterchef-style staking pool over BalancerPoolerV2 NFT id 4, paying phUSD rewards sized off targetAPY)
- BalancerPoolerMintDebtHook hooks (dispatch hook that accrues phUSD mint debt on BalancerPoolerV2 mints; owner/recipient can call pull())
- BatchNFTMinter hooks (stateless helper that loops ITokenMinterV2.mint() and refunds dust)

## [0.2.0] - 2026-01-24

### Removed
- Removed StableYieldAccumulator hooks (contract deprecated from architecture)
- Removed IStableYieldAccumulator interface hooks

### Changed
- PhlimboEA constructor now takes only 3 parameters (phUSD, rewardToken, depletionDuration)
- Simplified architecture: rewards are now injected directly via collectReward()

## [0.1.5] - 2026-01-16

### Added
- DepositView contract for efficient UI polling
  - Aggregates all deposit-related data in a single RPC call
  - Returns userPhUSDBalance, phUSDRewardsPerSecond, stableRewardsPerSecond, pendingPhUSDRewards, pendingStableRewards, stakedBalance, and userAllowance
  - Enables consistent data snapshots for reactive UI updates

## [0.1.0] - 2025-12-20

### Added
- Initial release of @behodler/phase2-wagmi-hooks package
- Type-safe wagmi hooks for Phoenix Phase 2 protocol contracts
- Support for PhusdStableMinter contract (phUSD minting mechanisms)
- Support for Phlimbo contract (yield farm for phUSD staking)
- Mock contract hooks for testing:
  - MockPhUSD (mock phUSD token)
  - MockRewardToken (mock reward token for yield distributions)
  - MockYieldStrategy (mock yield strategy for accumulation logic)
- Interface hooks for:
  - IFlax (Flax token interface)
  - IPhlimbo (Phlimbo interface)
  - IYieldStrategy (Yield strategy interface)
  - IPhusdStableMinter (phUSD minter interface)
- Comprehensive README with installation and usage examples
- Published to GitHub Package Registry under @behodler organization

### Notes
- This package provides hooks for Phoenix Phase 2 contracts
- Sibling package @behodler/wagmi-hooks covers Phase 1 contracts
- All documentation uses correct terminology: phUSD (Phoenix USD), not pxUSD
- Initial contract coverage includes stable minting and yield farming functionality
