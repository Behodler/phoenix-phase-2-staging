# Protocol NFT V2 and Ratchet V2: Burn-and-Lock NFTs Without Staking

**Status:** Intent and design for product-owner story planning. No code written, nothing broadcast.
**Date:** 2026-12-19.
**Scope:** Freeze minting of the existing protocol NFTs (EYE, SCX, FLX), introduce mintable V2
versions of them, and reopen the ratchet as a new mintable index. None of the new NFTs can be staked.
They are used through NFTBonfire and StepLockGate only. Existing ("V1") protocol NFTs keep every
use they have today, including staking.

Naming in this document: "protocol tokens" means the protocol NFTs EYE, SCX and FLX (dispatcher
indices / ERC-1155 ids 1, 2 and 3). "V1" is the status quo. "V2" is the new mintable set. "Ratchet
V1" is the existing, already disabled ratchet at index 7. "Ratchet V2" is the new ratchet index.

---

## 1. Summary

**New mints of protocol tokens and the ratchet stop creating phUSD.** Today every protocol-token
mint accrues phUSD mint debt through its Uniboost mint-debt hook (50% of the mint price) for its
staker. That phUSD is new supply. When the USDC for the mint came from selling phUSD (looping),
nothing new backs it. After this change:

- V1 protocol-token minting is disabled. V1 NFTs stay fully usable: staking, Bonfire and locking.
- V2 protocol tokens are minted at new indices through new Uniboost dispatchers that carry no
  mint-debt hook. They can be burned on Bonfire and escrowed in StepLockGate, but never staked.
- Ratchet V2 is a new index that can be minted, burned on Bonfire and locked, with no staking and no
  mint-debt hook. All of its mint price goes to the nudge pot.
- The UI shows the stake option only to wallets that hold or have staked V1 NFTs. A wallet that
  sees the stake option and mints a V2 token of the same family gets a warning that the new NFT
  cannot be staked. Nobody else sees any of this.

## 2. Motivation

### 2.1 The leak this closes

The index-4 (LSP) batch path is already protected against looping. A whale who sells phUSD for USDC
and mints LSP NFTs triggers the LSP mint-debt hook, but the nudge pot's deferred `buyAndBurn`
offsets it. Per pot dollar the LSP batch changes phUSD supply by `ratio / discountPercent − 1/price`,
which is zero at $1 with the live 50/50 settings and deflationary below $1.

The protocol-token indices have no such offset. A looped protocol-token mint adds +0.5 phUSD per
dollar through the Uniboost hook. Its 50% pot share cannot cancel that, because the pot is consumed
entirely neutralising the LSP batch it funds. The step lock does not create this leak, but it gives
whales a reason to run the loop: the lock buys an ~$18.60 LSP discount step for one ~$11 protocol
NFT (step-lock plan §2).

### 2.2 Why not just set the Uniboost hook ratio to zero

The V1 stakers are `NFTStakerDepletion`: the emission rate is `budget / window`, so a staker pays
out a fixed budget however many NFTs are staked. With the hook at zero the budget stops growing,
but newly minted NFTs could still be staked and take a share of it. That is a tragedy of the
commons. When some V1 stakers exit to burn or lock, the remaining per-NFT rate rises, which invites
fresh mints to stake and capture those gains. Disabling V1 minting fixes the V1 supply, so the
stakers can only lose claimants. V2 tokens are different ERC-1155 ids, and each staker accepts only
its configured id, so V2 can never reach a V1 staking pool.

### 2.3 Why this is fair to existing stakers without being inflationary

- Every phUSD already accrued for V1 stakers (staker balance plus pending hook mint debt) is still
  paid. That supply was committed when those NFTs were minted. No new commitment is created.
- When V1 holders exit to Bonfire or the lock, the closed budget is shared among fewer NFTs. A rising
  V1 APY shows up as a higher secondary price for V1 NFTs, so the value stays with V1 holders.
- New users have no entitlement to staking, so they need no notice of it in the product. Social
  media covers the change for existing holders.

### 2.4 Why reopen the ratchet

V2 protocol tokens already close the leak. Ratchet V2 is an improvement, not a requirement. A V2
protocol token sends half its price to the nudge pot and half to buy and pool its own token. Ratchet V2
sends all of it to the pot. That doubles the phUSD buying and LSP discount capacity per dollar minted.
It also doubles the deflation per dollar while phUSD executes below `discountPercent / ratio`
(currently $1). phUSD trades at about $0.88 today.

## 3. Intended end state

### 3.1 V1 protocol tokens (indices 1, 2, 3)

- Minting is disabled on NFTMinterV2 (`setDispatcherDisabled(index, true)`). Existing NFTs stay
  valid, and `burn` does not check `disabled`.
- Staking, unstaking and claiming on the three `NFTStakerDepletion` stakers keep working. The
  stakers and their Uniboost mint-debt hooks stay wired so that pending mint debt can still be pulled.
- Bonfire burning and StepLockGate locking stay enabled.
- After a final `pool`, each V1 Uniboost dispatcher holds nothing and can never be minted through
  again. It is retired (section 5.2).

### 3.2 V2 protocol tokens (new indices)

- One new Uniboost dispatcher per token. A dispatcher address cannot be registered twice on
  NFTMinterV2, so the V1 dispatchers cannot be reused. New indices are appended after the highest
  existing index.
- Same economics as V1 apart from the hook: 50% `donationSplit` to the nudge pot through the
  NudgeStreamerV2 stream, and the other 50% bought and pooled into the token's UniV2 pair by
  MultiPoolerV2.
- **No mint-debt hook.** A new Uniboost starts with `DefaultDispatchHook`, which accrues nothing. It
  must stay that way. This is the whole point of V2 (section 5.1).
- Price: each V2 token starts at its V1 counterpart's live price at cutover. Growth: 2 bp per mint,
  as today.
- Accepted by StepLockGate (`setAcceptedIndex`). Bonfire needs no change, because `NFTBonfire.burn`
  accepts any token id.
- Not stakeable anywhere. No staker is deployed for V2.

### 3.3 Ratchet V2 (new index)

- Minted, burned on Bonfire and locked. No staker and no mint-debt hook.
- 100% of the mint price goes to the nudge pot, metered by NudgeStreamerV2 like every other donor.
  No share is pooled.
- Price: the lowest live protocol-token price at cutover. Growth: 1 bp per mint.
- Accepted by StepLockGate.
- Ratchet V1 (index 7) stays disabled as it is today. Its `RatchetNFTStaker` and holders are
  untouched.

### 3.4 UI

- **Stake visibility.** A wallet sees the stake option for a protocol token only if it holds V1 NFTs
  of that token or has V1 NFTs staked in that token's staker. A wallet with neither never sees a
  stake option, a warning or a notice.
- **Mint-time warning.** When a wallet that can see the stake option mints a V2 protocol token, it is
  warned that the newly minted NFT cannot be staked and can only be burned on Bonfire or used to lock.
  Wallets that cannot see the stake option get no warning.
- **Naming.** V1 and V2 share display names. The difference is invisible apart from the stake option
  that V1 holders see.

## 4. Decisions and assumptions to confirm during story planning

- **V2 starting prices.** This document assumes each V2 protocol token starts at its own V1
  counterpart's live price. The instruction fixed only the ratchet's price (the lowest
  protocol-token price).
- **Warning scope.** This document assumes the warning matches by family: a wallet that sees the EYE
  stake option is warned when minting EYE V2, and not when minting SCX V2. The simpler alternative
  is to warn on any V2 mint by any wallet that can see any stake option.
- **Ratchet V1 holders.** Ratchet V1 stakers can still see a stake option for ratchet V1. Decide
  whether minting Ratchet V2 should warn them the same way.
- **Ratchet V2 dispatcher.** The dispatcher must send 100% of the mint price into the nudge stream
  with a no-op hook. A Uniboost with `donationSplit = 100` (allowed: the setter bounds it at
  `<= 100`) may do this without new code. Otherwise a small dedicated dispatcher is needed. The
  existing `NudgeRatchet` / `NudgeRatchetDelayRelease` dispatchers carry the mint-debt-hook design
  and the old direct-to-batch-minter route, so they are not candidates as they stand.

## 5. Cross-cutting concerns

### 5.1 Inflation guards

- **V2 hooks must stay no-op.** The owner can call `setHook` on any dispatcher. The deploy and verify
  scripts should assert that each V2 Uniboost and the Ratchet V2 dispatcher hold the default no-op
  hook, so nobody can wire a staker in later by accident.
- **The LSP leg must stay at or below breakeven.** The pot is supply-neutral at $1 only while the
  index-4 hook ratio is at or below `discountPercent`. Raising the ratio above the discount makes
  every pot dollar inflationary at peg, whichever NFT funded it. Record this invariant where the
  index-4 settings are managed.
- **V1 minting must stay disabled.** Re-enabling any V1 index reopens both the leak and the commons
  problem. The verify script should assert `configs(i).disabled` for indices 1, 2, 3 and 7.

### 5.2 Retirement and the global Pauser (CLAUDE.md, required)

Each V1 Uniboost becomes empty and permanently unmintable once its retained USDC has been pooled.
It must be deregistered from the Pauser it is registered with, in the CLAUDE.md order:
`setPauser(OWNER)`, then `Pauser.unregister`, then pause only if wanted. Read `pauser()` live first.
The V1 stakers and V1 hooks stay live and registered, because holders still claim and exit through
them. The cutover script header must say so explicitly. New V2 Uniboosts and the Ratchet V2
dispatcher register with PauserV2, never V1 (pauser-v2-migration runbook).

### 5.3 StepLockGate pricing

The gate's price-spread guard runs only inside `enable()`. Once V1 prices freeze and V2 prices grow
(2 bp per protocol-token mint, 1 bp per ratchet mint), the spread among accepted indices drifts.
Lockers will choose the cheapest accepted NFT. Expect:

- existing V1 NFTs to be used first, because they cost the holder nothing new (but bring no pot inflow),
- Ratchet V2 to become the preferred fresh-mint lock NFT, because it starts at the lowest price and
  grows more slowly.

Ratchet V2 sends its whole price to the pot, so locks funded with it are largely self-funding, and
the pot fills faster per lock. Faster filling shortens lock lifetimes before lapse. Model this before
fixing prices. The step-lock cutover's price-equalisation guard assumed all accepted NFTs keep
minting. Revisit it now that V1 prices are frozen.

### 5.4 Bonfire

Bonfire burns any token id, so V2 and Ratchet V2 work without changes. The same is already true of
index 4 (LSP) and index 5 (WBTC). Confirm that this is intended, because it is broader than "protocol
tokens".

### 5.5 Nudge streamer and pooling wiring

Each new donor needs the documented ordering: whitelist the prime token on the lockable minter,
then `registerStream` on NudgeStreamerV2, then `setNudgeStreamer` on the dispatcher. Reversing the
first two reverts. MultiPoolerV2 must be authorised as the pooler on each V2 Uniboost. The V1 Uniboosts
need one final `pool` before retirement.

### 5.6 Configuration safety (CLAUDE.md)

Every price, growth rate, donation split, stream duration, hook address and accepted-index flag is
safety-relevant. The scripts should read live V1 prices at cutover, record where each value came
from, and refuse to broadcast on unset or default values.

### 5.7 Address book, hooks package, UI views and Sepolia parity

- New keys in `server/deployments/mainnet-addresses.ts` for each V2 Uniboost, the Ratchet V2
  dispatcher and the new indices. The V1 keys stay, because V1 staking stays live.
- Wagmi hooks package: ABIs only, so no change unless a new contract type is introduced.
- MintPageView and any UI view contract that enumerates indices must learn the new indices. A
  mainnet ratchet deploy has previously required a MintPageView redeploy.
- `DeployMocks.s.sol` (anvil) and the hand-maintained `DeployMocksSepolia.s.sol` must mirror the new
  layout, including disabled V1 minting.

### 5.8 Tax ledger and process

Every mainnet broadcast key ends with the ledger recorder (CLAUDE.md). Run the cutover script
through the script-audit pipeline before broadcast. Follow the established preview/broadcast split.

### 5.9 Communications

Existing V1 holders learn about the staking change through social media, not the product. The
announcement should cover the disable date, the fact that every accrued reward is honoured, and the
new uses (Bonfire and locking) for both V1 and V2 NFTs.
