// Generated from mainnet.json on 2026-01-29
// Updated 2026-03-20 for NFT infrastructure redeployment (WBTC address fix)
// Chain ID: 1 (mainnet)
// Updated 2026-03-20: NFT addresses patched from progress.1.json after broadcast
// Updated 2026-04-20: NFT V2 addresses patched from broadcast
// Updated 2026-06-09: Flattened NFT V2 addresses to top-level; removed V1 and NFTMigrator (story 059)
// Updated 2026-05-02: BalancerPool repointed to phUSD/sUSDS 50/50 pool
// Updated 2026-05-01: NFT staking addresses patched from broadcast
// Updated 2026-05-13: nudge-pooler addresses patched from broadcast
// Updated 2026-05-22: dispatcher-replace cutover patched (story 048 - index 4 restored)
// Updated 2026-05-22: PhlimboV2 + MigratorV1V2 deployed (story 049 - V1 stakers migrated)
// Updated 2026-05-22: DepositView redeployed against PhlimboV2 (story 049 follow-up - rewire-sya-to-phlimbo-v2)
// Updated 2026-06-04: index-4 dispatcher cut over to Sky-PSM BalancerPoolerV2 + new MintDebtHook (story 056)
// Updated 2026-06-16: saga 2 migration (2.1) — YieldStrategyDola/USDC + PhusdStableMinter (V2) patched
// Updated 2026-06-20: NudgeRatchet infrastructure deployed to mainnet (story 069); ratchet addresses + MintPageView patched from broadcast
// Updated 2026-07-08: Uniboost dispatchers cut over at indices 1/2/3 + index-7 ratchet swapped to NudgeRatchetDelayRelease (story 071, RESUMED); addresses patched from progress file
// Updated 2026-07-29: zero-address placeholders added for Kendu + NudgeStreamer so the hand-
// maintained key-set still matches the regenerated ContractAddresses interface (story 073)
// Updated 2026-09-10: the PhlimboEA key was DELETED. DeployMocks now deploys PhlimboV3 as the
// only phlimbo generation -- the V1->V2 and V2->V3 cutover rehearsals were retired once both had
// executed on mainnet -- so the key left the generated interface this file must satisfy.
// Updated 2026-08-04: the DepositView, DepositPageView and MintPageView keys were DELETED
// (story 078). ViewRouter is now the SOLE view-resolution path: consumers call
// `ViewRouter.pages(keccak256("<page>"))` rather than reading a hand-maintained address. The
// two competing paths are exactly how the deposit page went unnoticed for months pointing at a
// PhlimboEA (V1) view while the keyed DepositView pointed at V2. The replacement
// DepositPageViewV3 (promotion-ready Phase 4f) is INTENTIONALLY KEYLESS for the same reason —
// its address is published on-chain by the router and recorded in progress.1.json. Do not add
// a key for it. This is a deliberate, owner-sanctioned break for downstream UI consumers that
// copied the ContractAddresses interface.
// Updated 2026-09-23: StableStaker V1 -> V2 cutover (story 082) — StableStakerV2 + Antimatter FILLED from
// progress.stable-staker-v2-cutover.1.json; V1 users migrated via a transient CrossVersionMigrator.
// Story 092: YieldStrategyDola -> the sDOLA strategy; YieldStrategyDolaLegacy -> retired 0x1760 autoDOLA strategy.
// Updated 2026-10-23: UniPoolerV2 index-4 cutover (story 103) — UniPooler + PhusdSusdsPair FILLED from progress.unipooler-cutover.1.json.
// Updated 2026-10-23: UniswapHelper deployed (story 111) — UniswapHelper FILLED from progress.uniswap-helper.1.json.
// Updated 2026-10-24: Balancer wind-down confirmed (story 107) — BalancerPooler, BalancerPool, BalancerVault and
// BalancerRouter REMOVED from ContractAddresses and from this file. BalancerPoolerMintDebtHook stays (live hook).
// Last values: BalancerPool 0x642BB6860b4776CC10b26B8f361Fd139E7f0db04, BalancerVault
// 0xbA1333333333a1BA1108E8412f11850A5C319bA9, BalancerRouter 0x5C6fb490BDFD3246EB0bB062c168DeCAF4bD9FDd,
// BalancerPooler (retired BalancerPoolerV2, drained and paused) 0x7f6874332c4629429d70D15f685A8230323F11F1.
// Updated 2026-10-27: AntimatterPoolSeeder + AntimatterSusdsPair added as ZERO placeholders (story 114) so the
// key-set matches ContractAddresses; fill them after the mainnet Antimatter/sUSDS cutover.
// Updated 2026-10-27: SYAHarvester added as a ZERO placeholder (story 116) so the key-set matches
// ContractAddresses; the human deploys the mainnet harvester, then fill it by hand.
// Updated 2026-10-29: BalancerLPMigrator added as a ZERO placeholder (story 121) so the key-set matches
// ContractAddresses; script/DeployBalancerLPMigratorMainnet.s.sol deploys it and the patcher fills it.
// Updated 2026-10-30: BalancerLPMigrator deployed (story 121) — BalancerLPMigrator FILLED from progress.balancer-lp-migrator.1.json.
// Updated 2026-10-31: Antimatter/sUSDS cutover (story 122) — AntimatterPoolSeeder + AntimatterSusdsPair FILLED from progress.antimatter-pool.1.json.
// Updated 2026-10-31: SYAHarvester deployed (story 122) — SYAHarvester FILLED from progress.sya-harvester.1.json; StableStakerV2 claims enabled.
// Updated 2026-10-31: UniswapHelper REPOINTED (story 122) — UniswapHelper REPOINTED from 0x564810D5d9D31754C8dbdb8F62Bb429D50Dfa5b3 via progress.uniswap-helper-am.1.json.
// Updated 2026-11-02: NFTBonfire added as a ZERO placeholder (story 125) so the key-set matches
// ContractAddresses; deployed on anvil only, a later cutover story deploys it to mainnet and fills it.
// Updated 2026-11-05: Pauser REPOINTED to PauserV2 (story 128) — was the V1 Pauser 0x7c5A8EeF1d836450C019FB036453ac6eC97885a3.
// Updated 2026-11-09: NFTBonfire deployed (story 129) — NFTBonfire FILLED from progress.nft-bonfire.1.json.
// Updated 2026-11-09: gate-free SYA + SYAHarvester (story 131) — StableYieldAccumulator REPOINTED from 0x0cD353bfda674D04823B2826ffafB83B560D21B6 and SYAHarvester
// REPOINTED from 0xeE426A950Cb17D559F6391ef0D140715CD46703B, both from progress.sya-gate-off.1.json (NFT claim gate off, 1% discount).
// Updated 2026-11-12: NudgeDiscountBatchMinter added as a ZERO placeholder (story 118) so the key-set matches
// ContractAddresses; the phStaging2:119 cutover deploys BatchNFTMinterNudgeDiscount and its patcher fills it.
// Updated 2026-11-18: nudge-discount minter cutover (story 119) — NudgeDiscountBatchMinter FILLED from progress.nudge-discount.1.json; BatchNFTMinter (old, paused) kept.
// Updated 2026-11-21: AntimatterBooster added as a ZERO placeholder (story 138) so the key-set matches
// ContractAddresses; fill it by hand after the human's mainnet AntimatterBooster broadcast.
// Updated 2026-11-23: AntimatterBooster deployed (story 139) — AntimatterBooster FILLED from progress.antimatter-booster.1.json; OWNER phUSD mint revoked.
// Updated 2026-11-28: NudgeStreamerV2, NudgeDiscountLockableBatchMinter, StepLockGate and UsdcToWbtcAccumulator added
// as ZERO placeholders (story 141, step-lock) so the key-set matches ContractAddresses; the phStaging2:142 cutover
// deploys them and its patcher fills them. NudgeDiscountBatchMinter keeps the old (frozen) minter; GatherWBTC kept.
// Updated 2026-12-04: step-lock cutover (story 142) — NudgeStreamerV2 (minRestart(USDC)=1000000), NudgeDiscountLockableBatchMinter, StepLockGate, UsdcToWbtcAccumulator FILLED from progress.step-lock.1.json; NudgeDiscountBatchMinter (old, frozen + retired) and GatherWBTC (retired) kept.
// Updated 2026-12-17: MultiPoolerV2 and WbtcBatchNFTMinter added as ZERO placeholders (story 150, btc-batch-multipool)
// so the key-set matches ContractAddresses; the phStaging2:151 cutover deploys them and its patcher fills them.
// UniswapV3QuoterV2 added with the real Uniswap V3 QuoterV2 (0x61fF...B21e, same as WbtcAccumulatorBuy.s.sol).
// Updated 2026-12-17: btc-batch-multipool cutover (story 151) — MultiPoolerV2 and WbtcBatchNFTMinter FILLED from progress.btc-batch-multipool.1.json; MultiPooler (old, retired: pooler 0, revoked on every Uniboost) kept.
// Updated 2026-12-19: UniboostEYEV2, UniboostSCXV2, UniboostFLXV2, UniboostRatchetV2 and RatchetV2BatchNFTMinter added as ZERO
// placeholders by hand (story 154, protocol-nft-v2) so the key-set matches ContractAddresses; the phStaging2:156 cutover
// deploys them (NFTMinterV2 indices 8/9/10/11) and its patcher fills them. The V1 Uniboost keys stay (V1 staking stays live).
// Updated 2026-12-21: RatchetTreasurySplit added as a ZERO placeholder by hand (story 157, ratchet-treasury-split) so the
// key-set matches ContractAddresses; the human's ratchet-treasury-split:broadcast (replaceDispatcher(11, ...)) deploys it
// and scripts/patch-mainnet-addresses-ratchet-treasury-split.js fills it. UniboostRatchetV2 keeps the retired stock Uniboost.
// Updated 2027-01-01 (comments only, story 161): that swap is retired, never broadcast. The protocol-nft-v2 cutover registers
// the RatchetTreasurySplit at index 11 itself and its patcher fills that key. UniboostRatchetV2 stays zero on mainnet.
import { ContractAddresses } from './addresses';


/*
  Old YieldStrategyDola: 0x5cBAd8c3a18F37BC829e319533927a57d2BC99a4
  New YieldStrategyDola: 0xE7aEC21BF6420FF483107adCB9360C4b31d69D78
  New YieldStrategyUSD: 0x8b4A75290A1C4935eC1dfd990374AC4BD4D33952
  Old YieldStrategyUSD: 0xf5F91E8240a0320CAC40b799B25F944a61090E5B

  note as of 30/03/2026, old is still mapped.
*/
export const mainnetAddresses: ContractAddresses = {
  //Phase 1 protocol contracts
  PhUSD: "0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605",

  // Deployed Phase 2 contracts
  // Story 128: PauserV2 (tolerant global pause). The V1 Pauser 0x7c5A8EeF1d836450C019FB036453ac6eC97885a3 is RETIRED and
  // bricked by the migration; only the 9 retired registrants remain on it. Never re-register anything with V1.
  Pauser: "0x669ebfa5309db66683c199cfe22516decbe1a154",
  PhusdStableMinter: "0x94855ACA13952D81507C92D3CdBb2e25D3bbE60C",
  // The `PhlimboEA` key is RETIRED. It named PhlimboV2 (0x6084a02c2ac0127ddf1e617de257c61480a2aee0,
  // deployed by story 049), which still exists on mainnet wound down, mint-revoked and NOT paused
  // so a late staker can still exit -- but it is no longer UI surface, and DeployMocks stopped
  // deploying a V2 locally once its V3 cutover had executed, so the key left the generated
  // ContractAddresses interface. Same reasoning story 080 used when it dropped the live
  // StableStakerV1 address: a registry key is a resolution path, and keeping one pointed at a
  // superseded generation is how a UI silently keeps reading the wrong contract. Anything that
  // still needs V2's address hardcodes it.
  PhlimboV3: "0x8D3A8E3ba43DEb8C7e2110DF437a92243523b6ca",
  StableYieldAccumulator: "0x9d69c68F354575B95c1ebf7E87DB85BF3BFF2cE8",
  // Story 055 migration (executed 2026-06-10: MigrateStableStakerMainnet run txs 1-20 +
  // ResumeStableStakerMigration run, all receipts 0x1). DOLA/USDC are plain
  // ERC4626YieldStrategy; USDe is ERC4626MarketYieldStrategy @ 30 bps (sUSDe cooldown
  // blocks plain redeem). Old strategies (0xE7aE…, 0x8b4A…, 0xFc62…) drained + retired.
  // Story 092: YieldStrategyDola is the sDOLA ERC4626YieldStrategy deployed by the StableStaker V2 cutover
  // (Phase 3b) - V2's DOLA pool, the PhusdStableMinter's DOLA collateral and SYA all use it.
  YieldStrategyDola: "0x981c7BE1460c7C8Cb40B8EB5908B29510Ae0B7EE",
  // Story 092: the autoDOLA strategy, RETIRED by the cutover (no clients, SYA removed, pauser OWNER,
  // unregistered from the Pauser, paused). Kept for history; nothing should route through it.
  YieldStrategyDolaLegacy: "0x1760E05356Ec1FBBA159C730781dCfB9920524e2",
  YieldStrategyUSDe: "0xaC2e5936Eca286eC364d4D5Bcca33145fBe57f95",
  YieldStrategyUSDC: "0xaFDf8DeA96a0F37Aae4869f813901bf73a3eAB83",
  // USDe<->sUSDe CurveAMMAdapter (Router NG, via crvUSD) backing YieldStrategyUSDe.
  USDeAMMAdapter: "0x2D024e0d03Fb6Ead4F8E7Ba1EBECF6db0E755D6f",

  // External protocol contracts
  // Sky USDS PSM wrapper (USDS<->USDC). Real mainnet address — NOT the local mock (0xc351…1181).
  SkyPSM: "0xA188EEC8F81263234dA3622A406892F3D630f98c",
  USDC: "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48",
  Dola: "0x865377367054516e17014CcdED1e7d814EDC9ce4",
  AutoDOLA: "0x79eB84B5E30Ef2481c8f00fD0Aa7aAd6Ac0AA54d",
  // Inverse sDOLA (ERC4626 over DOLA). Real external address, safe to set now: asset() ==
  // 0x865377367054516e17014CcdED1e7d814EDC9ce4 (DOLA) verified on mainnet in story 089.
  SDOLA: "0xb45ad160634c528Cc3D2926d9807104FA3157305",
  AutoUSDC: "0xa7569A44f348d3D70d8ad5889e50F78E33d80D35",

  // External tokens
  USDS: "0xdC035D45d973E3EC169d2276DDab16f1e407384F",
  SCX: "0x1B8568FbB47708E9E9D31Ff303254f748805bF21",
  Kendu: "0xaa95f26e30001251fb905d264Aa7b00eE9dF6C18",
  Flax: "0x0cf758D4303295C43CD95e1232f0101ADb3DA9E8",
  WBTC: "0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599",
  EYE: "0x155ff1A85F440EE0A382eA949f24CE4E0b751c65",
  USDe: "0x4c9EDD5852cd905f086C759E8383e09bff1E68B3",
  SUSDe: "0x9D39A5DE30e57443BfF2A8307A4256c8797A3497",
  SUSDS: "0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD",

  // NFT infrastructure — common
  BurnRecorder: "0x2A2c4186C906d3b347c86882ad4Bd1f2bE05579F",

  // NFT V2 contracts (flattened)
  NFTMinter: "0x39af088408e815844c567037c157b31d48d2e10f",
  // Story 070 (2026-06-27): the three BurnerEYE/SCX/Flax dispatchers (indices 1/2/3) were
  // replaced by Uniboost dispatchers in the local mock deploy, so the BurnerEYE/SCX/Flax keys
  // were dropped from the ContractAddresses interface. Their place is taken by the Uniboost
  // stack (dispatchers + hooks + stakers) below. These are NOT yet deployed on mainnet —
  // zero-address placeholders keep this hand-maintained file's key-set equal to the regenerated
  // interface (tsc drift guard). Patch by hand when they ship.
  // (The raw UniV2 stack that backs Uniboost — WETH9/factory/pools — is intentionally NOT
  //  surfaced here and is filtered out of extraction in extract-addresses.js. Story 102
  //  (Balancexit Stage 1c) is the exception: the canonical Router02 IS surfaced, as key
  //  `UniswapV2Router` (live mainnet UniV2 router, set below), together with the phUSD/sUSDS
  //  V2 pair `PhusdSusdsPair` and the new index-4 dispatcher `UniPooler`, because the UI's
  //  pool action, price and "buy phUSD" widgets read them after the Balancer wind-down.)
  /*
  BurnerEYE: "0x13fb51bcb3c5ae9e7115730bc1a58ec676ceeef2",
  BurnerSCX: "0xa833603fd82674aec51f8a57c6a27b91bc1725b2",
  BurnerFlax: "0xb63b57025e9bee5bbb66e4a5297ed0ca044d5ff7",
  */
  UniboostEYE: "0x9cd4E3EB3B519C925a0000239990E27F9019f3B3",
  UniboostSCX: "0x665919d494b4294C643e4f3FA96EaC729b943585",
  UniboostFLX: "0xBda3314052Ae46b912F22B6202F2c66641eEd183",
  UniboostHookEYE: "0x0F05c34d458dd8953864a56857a2bb67ecb22683",
  UniboostHookSCX: "0xfe4Ed16a8450c76768e1EB5FF8292806E2204a2A",
  UniboostHookFLX: "0x8F48E5431814FfaC9c35cf934Aa2556A946Fb33C",
  UniboostStakerEYE: "0xE9067f37f6D0bb116233194690fb600Add8fD052",
  UniboostStakerSCX: "0x541b912B5451FfE2c04D5Ea8D317081718683242",
  UniboostStakerFLX: "0x17E25Cca844bC71c1E663E089fF11aFD266B5795",
  // Dedicated BatchNFTMinter per Uniboost NFT (EYE/SCX/FLX, dispatcher indices 1/2/3) so the UI
  // can batch-mint each in one tx. Nudge feature disabled (pure loopers). NOT yet deployed on
  // mainnet — the underlying Uniboost stack above is itself undeployed on mainnet. Left empty
  // (per request); patch by hand when they ship.
  EyeBatchNFTMinter: "0xbbe6c8d4b31e1507376b7c34b4a82c48158f2811",
  ScxBatchNFTMinter: "0x2a1a8fd7ba06a6d1b91385a3c56d2f2cd261e4d4",
  FlxBatchNFTMinter: "0x4695fd1067fb402dcd4551d5c87b84021bed0629",
  // Story 150: nudgeless BatchNFTMinter for Bitcoin Buildup (NFTMinter index 5, UsdcToWbtcAccumulator; paid in
  // USDC, named after the NFT's WBTC prefix for UI symmetry). ZERO placeholder until phStaging2:151's patcher.
  WbtcBatchNFTMinter: "0xcDdE25828028D0DDa1af7Ab2A9b29f9c5379C8C0",
  // Story 103 (Balancexit Stage 2): the UniPoolerV2 index-4 cutover. `UniPooler` is the live
  // index-4 dispatcher and `PhusdSusdsPair` the phUSD/sUSDS UniV2 pair it zaps into, both
  // patched from progress.unipooler-cutover.1.json by patch-mainnet-addresses-unipooler-cutover.js.
  // The retired Balancer pooler's `BalancerPooler` key was removed by story 107 (see header).
  // `UniswapV2Router` is the canonical live UniswapV2 Router02.
  UniPooler: "0x56997ea45091CBc01DB8a09E60DEDB8b3706a3D2",
  PhusdSusdsPair: "0x0b96b8ab66d40ba3C7501aa8C28Cdc37688F6F7f",
  UniswapV2Router: "0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D",
  // Story 111/120/122: one-tx phUSD + Antimatter swaps and phUSD/sUSDS + AM/sUSDS liquidity periphery
  // (UniswapHelper, 15-arg story-120 build), redeployed after the AM/sUSDS cutover by DeployUniswapHelperMainnet
  // and REPOINTED from 0x564810D5d9D31754C8dbdb8F62Bb429D50Dfa5b3 via progress.uniswap-helper-am.1.json.
  UniswapHelper: "0x86CcCD22849e48C197048bE96a3D6049fC8d7078",
  // Story 114/122: the Antimatter/sUSDS cutover. `AntimatterPoolSeeder` converted 10% of the
  // protocol-owned phUSD/sUSDS LP into Antimatter/sUSDS LP, and `AntimatterSusdsPair` is the UniV2 pair
  // its seed created. Patched from progress.antimatter-pool.1.json (CutoverAntimatterPoolMainnet).
  AntimatterPoolSeeder: "0x7643046Eb5AeC0162bff96663000797CCc0B2E23",
  AntimatterSusdsPair: "0xb6da5138C761Eb7a3Ef7030212bfc9e2EAB8a4DA",
  // Story 116/122: SYAHarvester (lib/sya-harvester) claims SYA yield with flash-borrowed USDC, sells it
  // through Curve Router NG and pays the profit in ETH. Deployed by DeploySyaHarvesterMainnet (story 122,
  // which also opened StableStakerV2.claim) and patched from progress.sya-harvester.1.json.
  SYAHarvester: "0xbB0D5e0C7bb621df8Db65133D3DF625D04F0F7E3",
  // Story 121: user-facing Balancer V3 phUSD/sUSDS BPT -> UniV2 phUSD/sUSDS migrator (BalancerLPMigrator),
  // deployed by DeployBalancerLPMigratorMainnet and patched from progress.balancer-lp-migrator.1.json.
  // The BPT has no key: read it from BalancerLPMigrator.pool().
  BalancerLPMigrator: "0x94f69b2eB445A8a74400FF3282d861CA0341cBd0",
  // Story 125/129: NFTBonfire (lib/yield-claim-nft) burns one claim NFT for the accrued antimatter pot
  // (20 AM/day since 2027-01-02, was 10; capped at 100 AM). Deployed + wired by DeployNFTBonfireMainnet (story 129), registered
  // with PauserV2, and patched from progress.nft-bonfire.1.json.
  NFTBonfire: "0xE5983721f009AB57d464e611C9A06B148cEC3Acc",
  GatherWBTC: "0xfd3775f2ccfb94b532b34b2b683e210ba4449880",
  MultiPooler: "0xd1E5774159381915f5579dFd68507E2614f67b51",
  // Story 150 (btc-batch-multipool): MultiPoolerV2 pools the three Uniboosts AND runs the Bitcoin Buildup
  // accumulator's USDC -> WBTC buy in one tx. ZERO placeholder until the human broadcasts phStaging2:151,
  // whose patcher fills it (and retires MultiPooler above, which keeps its key). uniboost:multipool:*
  // refuses to run while this is zero.
  MultiPoolerV2: "0x6a9E95F8ceA268584a3571BAA98241323DE38fbE",
  // View contracts
  // Story 078: ViewRouter is now the ONLY view-related key. Every page is resolved with
  // `ViewRouter.pages(keccak256("<page>"))` — "deposit", "mint", … — not from this file.
  ViewRouter: "0xC17Ce1cE5ebB43fc0cfda9Fe8BbC849c0894631a",
  // NFT staking
  BalancerPoolerMintDebtHook: "0x4A26ad83306a2F17155799fDD9449f77eb3F8bD7",
  NFTStaker: "0xc8514f821a3d801fa8a8c435840a992a4365a13b",
  WaUSDC: "0xd4fa2d31b7968e448877f69a96de69f5de8cd23e",
  NudgeStreamer: "0xF7e26179D6971985107AF66b078932D6484eBEAA",
  BatchNFTMinter: "0x068395556b8c43eDf257DC54D109EA5910aE15c7",
  // Story 118/119: BatchNFTMinterNudgeDiscount (nft-staking:033-035), the index-4 nudge sink. Deployed
  // by DeployMainnetNudgeDiscount (story 119), registered with PauserV2, patched from progress.nudge-discount.1.json.
  // BatchNFTMinter above is the OLD minter: frozen by that cutover, revived 2026-11-19 (nudge off, no whale discount); LIVE on PauserV2, serving UI batch mints (story 140).
  NudgeDiscountBatchMinter: "0xD41235bC400BAEDD23aA416Db1F62c944981C42a",
  // Stable Staking. Story 080 RETIRED the `StableStaker` key and replaced it with
  // `StableStakerV2`, deliberately dropping the live V1 address
  // (0xbce8ABC09BaEDCabE93419bF875f6186e182079A, deployed 2026-06-10 by
  // ResumeStableStakerMigration, story 055) out of the registry entirely, so the UI keeps no
  // straggling V1 reference through the cutover. This is safe because the tooling that still
  // needs V1's address hardcodes it rather than looking it up here
  // (scripts/gather-migration-inputs.js, and the archived migration scripts).
  //
  // Story 082: StableStakerV2 and Antimatter deployed by the V1 -> V2 cutover and patched
  // from progress.stable-staker-v2-cutover.1.json. V1 is drained (every pool Migrating,
  // phUSD mint revoked) and retired: paused, and unregistered from the Pauser (story 083);
  // the transient CrossVersionMigrator deliberately has no key.
  StableStakerV2: "0xA6d3fc83C91B8319D219cEB12B46e3dfF064B58F",
  // The Antimatter reward token StableStakerV2 pays instead of phUSD.
  Antimatter: "0x9CA92B527012DfC6Fdca7B7493C722D5901FF151",
  // Story 138/139: AntimatterBooster (antimatter:005) - phUSD bonus (15%) on annihilations of
  // under-represented stables. Deployed + wired by DeployAntimatterBoosterMainnet (story 139),
  // registered with PauserV2, and patched from progress.antimatter-booster.1.json.
  AntimatterBooster: "0xbb8bF9C05160bB45A2ef920AfD09Bc4ab0258a2C",
  // Story 141 (step-lock): zero placeholders until the phStaging2:142 mainnet cutover. The lockable
  // successor minter, its StepLockGate, the metered NudgeStreamerV2 it streams from, and the USDC
  // index-5 dispatcher. NudgeDiscountBatchMinter above stays the OLD minter (drained by buy-and-burn).
  NudgeStreamerV2: "0xF54fD70F4767d675FB7dBb932132465db23213bc",
  NudgeDiscountLockableBatchMinter: "0x67Ea62610B035EdfA767a7d55a99432A48D6E50f",
  StepLockGate: "0x469D20a316bE3Ff01EE01b590211392B07fd98fB",
  UsdcToWbtcAccumulator: "0xFD40Bf58C125078062d8C16dbe078cddBcDE8cf6",
  // Story 150: Uniswap's own V3 QuoterV2 (not ours; never deployed by this repo). Booked so phlimbo-ui can preview
  // the Bitcoin Buildup buy without hardcoding it, and read by uniboost:multipool for the BTC row's floor.
  UniswapV3QuoterV2: "0x61fFE014bA17989E743c5F6cB21bF9697530B21e",
  // NudgeRatchet dispatcher + its mint-debt hook — not yet deployed on mainnet (story 068).
  // Zero placeholders so this file still satisfies the ContractAddresses interface once the
  // local deploy added these fields. Patch by hand when they ship to mainnet.
  NudgeRatchet: "0x7E3fB41FD3E99312FBa8bfc71E79e635d526AA40",
  NudgeRatchetMintDebtHook: "0x09AceB96337df1316e0D2d7EEEa44d754D1f8d05",
  // Dedicated NFTStaker for the NudgeRatchet NFT — not yet deployed on mainnet (story 068).
  RatchetNFTStaker: "0x299b0071def42d35eaf5ea24cc0a71cf10655a64",
  // Dedicated BatchNFTMinter for the NudgeRatchet NFT (UI batch-mint entrypoint; pays USDC,
  // rewards USDS) — not yet deployed on mainnet (story 068). Patch by hand when it ships.
  RatchetBatchNFTMinter: "0x81896f48a95abea255cd38a3010e985b6051a1c7",
  // Story 154 (protocol-nft-v2): ZERO placeholders until the human broadcasts phStaging2:156, whose patcher fills
  // them. V2 protocol NFTs EYE/SCX/FLX at NFTMinterV2 indices 8/9/10 (Uniboosts with NO mint-debt hook, never
  // stakeable) and Ratchet V2 at index 11 (the RatchetTreasurySplit below), plus Ratchet V2's nudgeless batch
  // minter. EyeBatchNFTMinter / ScxBatchNFTMinter / FlxBatchNFTMinter keep their addresses (repointed to 8/9/10).
  UniboostEYEV2: "0x0000000000000000000000000000000000000000",
  UniboostSCXV2: "0x0000000000000000000000000000000000000000",
  UniboostFLXV2: "0x0000000000000000000000000000000000000000",
  // UniboostRatchetV2 (a stock Uniboost, local and Sepolia only) was never deployed on mainnet: it stays zero.
  UniboostRatchetV2: "0x0000000000000000000000000000000000000000",
  RatchetV2BatchNFTMinter: "0x0000000000000000000000000000000000000000",
  // Story 161: Ratchet V2's dispatcher at NFTMinterV2 index 11, 60% of each mint to the nudge pot and 40% to the treasury
  // Safe. ZERO placeholder until the human's protocol-nft-v2:broadcast, whose patcher fills it.
  RatchetTreasurySplit: "0x0000000000000000000000000000000000000000",
};

export type MainnetContractName = keyof ContractAddresses;
