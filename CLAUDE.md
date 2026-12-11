# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Purpose

The phStaging2 project provides **Phase 2 deployment staging infrastructure** for the Phoenix ecosystem. This is a sibling project to deployment-staging-RM (Phase 1) and serves as the orchestration layer for deploying Phase 2 contracts (phlimbo, phUSD minter) to multiple networks.

**Key Role**: This project:
- Deploys Phase 2 contracts to Anvil (local), Sepolia (testnet), and Mainnet
- Tracks deployment progress per network using `progress.<chainId>.json` files
- Generates contract addresses and ABIs for consumption by Phoenix UI and other applications
- Serves deployment data via REST API on port 3001
- Generates type-safe Wagmi hooks for React/TypeScript frontends
- Provides resilient deployment workflows that can resume from checkpoint on failure

**Sibling Relationship**:
- **deployment-staging-RM**: Phase 1 contracts (vault-RM, reflax-mint bonding, etc.)
- **phStaging2**: Phase 2 contracts (phlimbo, phUSD-stable-minter)
- Both projects share similar architecture patterns but manage different contract sets

## Architecture Overview

This project acts as a **deployment orchestration layer** that:
- Imports Phase 2 contract code via git submodules
- Deploys contracts to multiple networks with resilient checkpoint-based workflow
- Tracks deployment state per network in `progress.<chainId>.json` files
- Generates structured JSON containing contract addresses and ABIs
- Serves deployment data via local HTTP endpoint for UI integration
- Generates type-safe Wagmi hooks for React/TypeScript frontends
- Supports resuming failed deployments from last successful checkpoint

### Multi-Network Support

This project supports three deployment targets:

| Network | Chain ID | Use Case | RPC URL |
|---------|----------|----------|---------|
| Anvil | 31337 | Local development | http://localhost:8545 |
| Sepolia | 11155111 | Testnet deployment | https://sepolia.infura.io/v3/... |
| Mainnet | 1 | Production deployment | https://mainnet.infura.io/v3/... |

Each network maintains its own deployment state file: `progress.31337.json`, `progress.11155111.json`, `progress.1.json`

## Phase 2 Contracts

The following contracts are deployed as part of Phase 2:

### Phlimbo
**Location**: `lib/phlimbo/`
**Purpose**: Yield farm for staking phUSD and earning mixed yield in phUSD and a stablecoin such as USDC
**Git Submodule**: https://github.com/Behodler/phlimbo

### phUSD Stable Minter
**Location**: `lib/phUSD-stable-minter/`
**Purpose**: Minting mechanisms for phUSD stablecoin
**Git Submodule**: https://github.com/Behodler/phUSD-stable-minter

**CRITICAL TERMINOLOGY**: The token is **phUSD** (Phoenix USD), NOT pxUSD. pxUSD is a completely different token from another company that exists on mainnet. Always use phUSD in all code, documentation, and user-facing text.

## Project Structure

```
phStaging2/
├── lib/                          # Git submodules
│   ├── forge-std/               # Foundry standard library
│   ├── stable-yield-accumulator/ # Phase 2: (deprecated, kept for compatibility)
│   ├── phlimbo/                 # Phase 2: Yield farm for phUSD staking
│   ├── phUSD-stable-minter/     # Phase 2: phUSD minting
│   ├── mutable/                 # Mutable dependencies (interfaces only)
│   └── immutable/               # Immutable dependencies (full source)
├── script/
│   ├── DeployAnvil.s.sol        # Anvil deployment script
│   ├── DeployMocksSepolia.s.sol # Sepolia MOCK-stack deployment script (story 098)
│   ├── DeployMainnet.s.sol      # Mainnet deployment script
│   └── helpers/                 # Deployment helper contracts
├── src/
│   ├── mocks/                   # Mock contracts for testing
│   └── interfaces/              # Contract interfaces
├── test/                        # Test files (TDD required)
├── out/                         # Foundry build artifacts
├── server/                      # Node.js API server
│   ├── index.js                # Serves deployment data via GET endpoint
│   ├── deployments/            # Generated deployment JSON files
│   └── extract-addresses.js    # Extracts addresses from Foundry artifacts
├── hooks/                       # Generated Wagmi hooks
├── progress.31337.json          # Anvil deployment state
├── progress.11155111.json       # Sepolia deployment state
├── progress.1.json              # Mainnet deployment state
├── foundry.toml                # Foundry configuration with remappings
├── package.json                # Scripts for deployment workflow
├── wagmi.config.ts             # Wagmi hook generation config
├── .env                        # Environment variables (gitignored)
└── .env.example                # Example environment variables
```

## Git Submodules

### Initial Setup
```bash
# Initialize all submodules
git submodule update --init --recursive

# Update submodules to latest commits
git submodule update --remote
```

### Submodule Management
- **Never commit changes inside lib/ directories** - those are managed by their respective repos
- Update submodule references when new contract versions are needed
- Pin specific commits for reproducible deployments
- Exclude forge-std and openzeppelin from deployment (testing/dependency only)

### Current Submodules
```
lib/forge-std              - Foundry testing framework (excluded from deployment)
lib/stable-yield-accumulator - Phase 2: (deprecated, kept for compatibility)
lib/phlimbo               - Phase 2: Yield farm for phUSD staking
lib/phUSD-stable-minter   - Phase 2: phUSD minting contracts
```

### Foundry Remappings
The `foundry.toml` should include remappings for clean imports:
```toml
[profile.default]
src = "src"
out = "out"
libs = ["lib"]

remappings = [
    "@stable-yield-accumulator/=lib/stable-yield-accumulator/src/",
    "@phlimbo/=lib/phlimbo/src/",
    "@phUSD-stable-minter/=lib/phUSD-stable-minter/src/",
    "@openzeppelin/=lib/openzeppelin-contracts/contracts/",
    "@forge-std/=lib/forge-std/src/"
]
```

## Deployment Progress Tracking

### Progress File Format

Each network maintains a `progress.<chainId>.json` file that tracks deployment state:

```json
{
  "chainId": 31337,
  "networkName": "anvil",
  "lastUpdated": "2025-12-14T10:30:00Z",
  "deploymentStatus": "in_progress",
  "completedSteps": [
    {
      "step": "deploy_phlimbo",
      "contract": "Phlimbo",
      "address": "0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512",
      "timestamp": "2025-12-14T10:20:00Z",
      "txHash": "0x..."
    }
  ],
  "pendingSteps": [
    "deploy_phUSD_minter",
    "initialize_contracts",
    "verify_deployment"
  ],
  "failedSteps": [],
  "metadata": {
    "deployer": "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266",
    "gasUsed": "1234567",
    "estimatedCost": "0.123 ETH"
  }
}
```

### Resilient Deployment Pattern

Deployments can fail partway through due to:
- Network issues
- Gas price spikes
- Contract initialization errors
- Manual cancellation

The progress file enables **checkpoint-based recovery**:

1. **Before each step**: Check progress file for completion
2. **Skip completed steps**: Don't re-deploy already deployed contracts
3. **Resume from checkpoint**: Continue from the first pending step
4. **Update on success**: Mark step complete and update progress file
5. **Record failures**: Log failed steps with error details for debugging

### Progress File States

| Status | Description | Action |
|--------|-------------|--------|
| `not_started` | No deployment attempted | Begin from first step |
| `in_progress` | Deployment underway | Resume from first pending step |
| `completed` | All steps successful | Skip deployment, serve data |
| `failed` | Unrecoverable error | Review failed steps, manual intervention |

### Multi-Network Progress Isolation

Each network's progress is **completely independent**:
- Anvil deployment failure doesn't affect Sepolia
- Can deploy to multiple networks in parallel
- Each network has its own contract addresses
- Progress files prevent re-deployment to already-deployed networks

## Deployment Workflow

### Automated Development Flow

The `package.json` should provide scripts for each network:

#### Anvil (Local Development)
```json
{
  "scripts": {
    "start:anvil": "anvil --host 0.0.0.0 --port 8545 --chain-id 31337",
    "deploy:anvil": "forge script script/DeployAnvil.s.sol:DeployAnvil --rpc-url http://localhost:8545 --broadcast",
    "extract:anvil": "node server/extract-addresses.js 31337",
    "generate:hooks": "wagmi generate",
    "serve": "node server/index.js",
    "dev:anvil": "npm run start:anvil & sleep 2 && npm run deploy:anvil && npm run extract:anvil && npm run generate:hooks && npm run serve"
  }
}
```

#### Sepolia (Testnet)
```json
{
  "scripts": {
    "deploy:sepolia-preview": "forge script script/DeployMocksSepolia.s.sol:DeployMocksSepolia --rpc-url $RPC_SEPOLIA --private-key $DEPLOYER_SEPOLIA_pk -vvv",
    "deploy:sepolia": "rm -f server/deployments/progress.11155111.json && forge script script/DeployMocksSepolia.s.sol:DeployMocksSepolia --rpc-url $RPC_SEPOLIA --broadcast --skip-simulation --slow --private-key $DEPLOYER_SEPOLIA_pk && npm run uniswap-helper:sepolia",
    "deploy:sepolia:resume": "forge script script/DeployMocksSepolia.s.sol:DeployMocksSepolia --rpc-url $RPC_SEPOLIA --broadcast --skip-simulation --slow --resume --private-key $DEPLOYER_SEPOLIA_pk && npm run uniswap-helper:sepolia",
    "uniswap-helper:sepolia": "forge script script/DeployUniswapHelperSepolia.s.sol:DeployUniswapHelperSepolia --rpc-url $RPC_SEPOLIA --broadcast --skip-simulation --slow --private-key $DEPLOYER_SEPOLIA_pk && npm run extract:sepolia && npm run generate:ts-sepolia",
    "extract:sepolia": "node server/extract-addresses.js 11155111",
    "generate:ts-sepolia": "node server/generate-ts-addresses.js 11155111"
  }
}
```

#### Mainnet (Production)
```json
{
  "scripts": {
    "deploy:mainnet": "forge script script/DeployMainnet.s.sol:DeployMainnet --rpc-url $MAINNET_RPC_URL --broadcast --verify --slow",
    "extract:mainnet": "node server/extract-addresses.js 1",
    "dev:mainnet": "npm run deploy:mainnet && npm run extract:mainnet && npm run generate:hooks && npm run serve"
  }
}
```

### Deployment Script Structure

Each deployment script (DeployAnvil.s.sol, DeployMocksSepolia.s.sol, DeployMainnet.s.sol) should:
(DeployMocksSepolia is a one-shot fresh deploy: it writes `progress.11155111.json` at the end and recovers from a partial broadcast with forge's `--resume` via `npm run deploy:sepolia:resume`, not by skipping steps.)

1. **Load progress file**: Read `progress.<chainId>.json`
2. **Skip completed steps**: Check which contracts are already deployed
3. **Deploy missing contracts**: Only deploy what's needed
4. **Initialize contracts**: Configure deployed contracts
5. **Update progress**: Mark completed steps
6. **Log addresses**: Output for extraction
7. **Handle failures**: Record errors in progress file

**Before any broadcast, satisfy the [Configuration Safety](#configuration-safety-non-negotiable) gate below.** Every safety-critical parameter (slippage bounds, oracle staleness, access-control addresses, caps, reward durations) must be deliberately chosen — never left at zero or a default. If a value is unknown, stop and ask the user instead of guessing.

### Progress File Integration Example

```solidity
// DeployAnvil.s.sol
contract DeployAnvil is Script {
    string constant PROGRESS_FILE = "progress.31337.json";

    function run() external {
        // Load progress
        string memory progress = vm.readFile(PROGRESS_FILE);

        // Check if Phlimbo already deployed
        if (!isStepComplete(progress, "deploy_phlimbo")) {
            // Deploy contract
            PhlimboEA phlimbo = new PhlimboEA(phUSD, rewardToken, depletionDuration);

            // Update progress
            updateProgress("deploy_phlimbo", address(phlimbo));
        }

        // Continue with other steps...
    }
}
```

## Configuration Safety (NON-NEGOTIABLE)

**Lazy, rushed deployment scripts are the death of protocols.** A deployment script is not "done" when it compiles and the contracts land on-chain — it is done when every safety-relevant parameter has been *deliberately chosen and justified*. Treat this section as a hard gate, not a suggestion.

### The Cardinal Rule

**NEVER deploy a contract with a safety parameter left at zero, blank, or a language/compiler default unless that exact value has been explicitly confirmed as correct for this deployment.** Zero is not a neutral placeholder — for many parameters zero means "no protection," which is precisely the configuration an attacker wants. A default is an assumption, and assumptions about money get exploited.

When in doubt, **stop and ask the user.** It is always cheaper to interrupt a human for thirty seconds than to drain a protocol. Bothering the user is the correct, professional behavior — silently picking a value is not.

### Parameters That Require Explicit Justification

Before deploying, audit every constructor argument, initializer argument, and post-deploy setter for safety-critical configuration. This includes, but is **not** limited to:

- **Slippage tolerance / `minAmountOut` / `maxAmountIn`** — a zero slippage bound (`minOut = 0`) is an open invitation to sandwich and MEV attacks. There is *no* legitimate production reason for an unbounded swap.
- **Deadlines / TTLs** — `deadline = 0` or `type(uint256).max` disables transaction expiry protection.
- **Oracle / price-feed configuration** — staleness thresholds, heartbeat, max price deviation, fallback oracles. A missing staleness check means a stale or manipulated price is trusted blindly.
- **Fee parameters** — fee recipients, fee basis points. A zero address recipient can burn fees; an unbounded fee can rug users.
- **Access control** — owner, admin, guardian, pauser, minter/burner roles. Never leave these as the zero address, the deployer EOA "for now," or an unverified address. Confirm the intended controller (multisig, timelock, governance) explicitly.
- **Caps and limits** — supply caps, deposit/mint caps, rate limits, debt ceilings. An unset cap (zero or max) removes the circuit breaker.
- **Reward / emission rates and durations** — e.g. Phlimbo's depletion duration. A zero or wildly wrong duration can dump all rewards instantly or lock them forever.
- **Initial parameter values on Phase 2 contracts specifically** — phlimbo's `depletionDuration`, reward token wiring, and the phUSD minter's collateral/mint parameters. Verify each against the contract's own docs and constructor before broadcasting.

If you encounter a safety parameter not in this list, the list's incompleteness is not permission to guess — apply the cardinal rule.

### Required Behavior When Writing or Modifying Deployment Scripts

1. **Enumerate every parameter.** Read the actual contract constructor/initializer from the submodule source (`lib/phlimbo/`, `lib/phUSD-stable-minter/`). Do not infer arguments from memory or from an example in this file.
2. **Classify each parameter** as either cosmetic or safety-relevant. When unsure, treat it as safety-relevant.
3. **For every safety-relevant parameter, source its value explicitly** — from the user, from a committed config file, or from a documented protocol spec. Record *where the value came from* in a code comment.
4. **Add an in-script assertion (`require`/`revert`) that rejects unsafe defaults** for mainnet and Sepolia (e.g. `require(minAmountOut > 0, "slippage bound unset")`, `require(admin != address(0) && admin != deployer, "admin not configured")`). The script should refuse to broadcast rather than deploy something dangerous.
5. **Anvil may relax these checks** for local iteration, but the relaxation must be gated behind an explicit `block.chainid == 31337` branch and clearly commented — never share an unsafe default code path between local and real networks.
6. **If a required value is unknown, STOP.** Do not deploy with a placeholder. Surface the open question to the user with the specific parameter name, the contract it belongs to, and why it matters. Resume only once the value is confirmed.

### Why This Matters Here

This repo deploys to **Mainnet with real funds** (see the multi-network table above). The phUSD minter and Phlimbo handle user collateral and rewards. A single unbounded swap, missing oracle staleness check, or misassigned admin role is the difference between a working protocol and a post-mortem. Pedantry is the cheapest insurance available — pay it every time.

## YieldStrategy Cutovers With Curve AMM Routes (OPEN BUG — audit ryv18m5)

**Any cutover, migration or route change that calls `setRoute` on a `CurveAMMAdapter` must treat the route as unvalidated by the contract.** Audit finding `ryv18m5` (reflax-yield-vault run 18, M-05; full write-up at `/home/justin/code/audits/reflax-yield-vault/reports/18/submissions/M-05.md`) shows that legacy adapters still on mainnet accept malformed routes, and that legacy code carrying the same flaw is still percolating through the stack.

The bug works like this. Curve Router NG stops at the first empty pool slot and delivers whatever token sits at that point in the path. The story-052 validator in `reflax-yield-vault` source rejects such "gapped" routes, but the live adapter `0x2D024e0d03Fb6Ead4F8E7Ba1EBECF6db0E755D6f` was deployed before story-052. That adapter only checks that the last non-zero path entry equals `tokenOut`, so a payload like `[USDe, pool, crvUSD, 0, sUSDe, 0, …]` is stored. Every later deposit then succeeds and emits a normal event while the strategy actually receives crvUSD. The deposit floor is denominated in sUSDe shares, so crvUSD at ~1:1 clears it. The strategy also trusts the router's return value instead of measuring its balance, and it has no way to move the crvUSD out. The result is a silent, permanent loss shared by every client of the commingled position (e.g. YieldStrategyUSDe `0xaC2e…7f95`, which holds this adapter as an `immutable`).

**Preferred fix.** Cut over to a YieldStrategy bound to a new adapter built from the story-052 (or later) `reflax-yield-vault` source. Because `ammAdapter` is immutable on `ERC4626MarketYieldStrategy`, redeploying only the adapter does not protect an existing strategy. Before using any adapter, confirm from its deploy commit or bytecode that it contains the story-052 validator. Do not assume it does because the submodule source does.

**If the fixed adapter cannot be deployed, dry-run every route before the mainnet `setRoute`.** On a mainnet fork, the script must:

1. Call `setRoute` with the exact payload that will be broadcast, pranking the adapter owner.
2. Swap a realistic amount `tokenIn -> tokenOut` through the adapter, and assert the receiver's **`tokenOut` balance delta** is at least the expected minimum. Do not trust the swap's return value: a gapped route returns the intermediate token's amount.
3. Swap back in the reverse direction (`tokenOut -> tokenIn`) on its route and assert the same balance-delta check.
4. Abort the broadcast if either direction fails or delivers the wrong token.

Also check each payload off-chain against the story-052 rules: no non-zero entry after the executed prefix, no zero intermediate token, `path[2k] == tokenOut` where `k` is the executed hop count, and zeroed unexecuted rows and pools. Keep the dry run in the `:preview` script and the bidirectional assertions in the script body, so a broadcast cannot skip them.

## USDC YieldStrategy Destination: Move Off autoUSD At The Next Cutover

**The owner wants a safer destination for USDC than autoUSD.** The live USDC YieldStrategy (`YieldStrategyUSDC` in `server/deployments/mainnet-addresses.ts`) deposits into autoUSD, which carries too much trust risk for the protocol. StableStaker is the most exposed client, because its stakers' USDC sits in that position.

**Reference: audit finding `ryv18l31`** (reflax-yield-vault run 18, L-31; JSON at `/home/justin/code/audits/reflax-yield-vault/reports/18/findings/low/L-31-direct-strategy-no-exit-floor-v2-mints-shortfall.json`, write-up under `[L-31]` in `/home/justin/code/audits/reflax-yield-vault/reports/18/submissions/qa-report.md`). The live USDC strategy `0xaFDf8DeA…AB83` is a direct `ERC4626YieldStrategy` over autoUSD. Its `_disposeShares` redeems with no minimum-assets floor. autoUSD's redeem delivers a measured, static 1.38 bps below `convertToAssets`, and StableStakerV2 mints that shortfall as unbacked phUSD on every USDC `autoAnnihilate`. The proven loss is dust today, but the finding's escalation triggers note an unverified risk: an exit larger than autoUSD's idle balance might have its redeem output depressed by manipulation. Any replacement destination whose `previewRedeem`/`convertToAssets` gap exceeds about 10 bps would raise the finding to Medium, so measure that gap on a fork before choosing a new vault.

This is guidance for future cutovers, not a request to migrate now. Whenever the USDC YieldStrategy is upgraded, redeployed or otherwise cut over, do not simply redeploy against autoUSD. Seek a different, lower-trust destination and raise the choice with the user before writing the script. Treat the destination vault as a safety-critical parameter under [Configuration Safety](#configuration-safety-non-negotiable): record in a code comment where the choice came from and why it was judged safer.

## Cutovers: Deregister Retired Contracts From Their Global Pauser (REQUIRED)

**Every cutover that leaves the old contract empty or unusable MUST deregister that contract from the global
Pauser it is registered with.** This covers stakers, minters, YieldStrategies, poolers, NFT contracts and anything
else that called `Pauser.register`. A cutover script, or its runbook, is not complete until the retired contract
satisfies `pauser() != Pauser && !Pauser.isRegistered(old)`. Its Verify script must assert that state.

**Why.** The global `Pauser.pause()` loops over every registrant with no try/catch. A retired registrant that is
already paused reverts `EnforcedPause`, and one whose `pauser()` is no longer the Pauser rejects the call. Either
way the circuit breaker is bricked for every live contract. A dead contract left registered is a latent outage of
the protocol's emergency stop.

**Required order** (the established pattern in `script/archives/FreezeStableStakerV2ForCutover.s.sol` and the StableStaker V1 /
autoDOLA retirements in `script/archives/VerifyStableStakerV2Cutover.s.sol`):

1. `old.setPauser(OWNER)`. `Pauser.unregister` reverts while `old.pauser()` is still the Pauser.
2. `Pauser.unregister(old)` on the Pauser that `old` was registered with. Several Pausers may exist across the
   stack, so read `old.pauser()` live before step 1 and target that address. Do not assume it is the Phase 2 Pauser.
3. `old.pause()`, if the contract should also be frozen. Never pause before unregistering, for the reason above.

Keep the window between steps 1 and 2 to adjacent transactions in the same broadcast. Never use `Pauser.pause()`
itself in a cutover: it burns EYE and pauses every registrant. Each step should be skipped when already done, so
the script stays re-runnable. If a cutover genuinely leaves the old contract live and usable (a dormant yield
client, for example), say so explicitly in the script header and keep it registered.

## Contract Deployment Order

Critical deployment sequence (dependencies must be deployed first):

### Phase 2 Deployment Order
1. **Mock/Test Contracts** (Anvil only)
   - Mock DOLA stablecoin
   - Mock ERC4626 vaults
   - Test tokens

2. **Core Phase 2 Contracts**
   - Phlimbo (yield farm for phUSD staking)
   - phUSDStableMinter (minting logic)

3. **Initialization**
   - Grant roles and permissions
   - Configure parameters
   - Set up cross-contract references

**Note**: Exact deployment order depends on contract dependencies defined in each submodule. Review contract constructors and initialization requirements.

## API Endpoint Structure

The local server should expose deployment data at `http://localhost:3001/contracts`:

### Multi-Network Response Format
```json
{
  "networks": {
    "31337": {
      "networkId": 31337,
      "networkName": "anvil",
      "deployedAt": "2025-12-14T10:30:00Z",
      "contracts": {
        "phlimbo": {
          "address": "0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512",
          "abi": [...],
          "name": "Phlimbo"
        },
        "phUSDStableMinter": {
          "address": "0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0",
          "abi": [...],
          "name": "phUSD Stable Minter"
        }
      }
    },
    "11155111": {
      "networkId": 11155111,
      "networkName": "sepolia",
      "deployedAt": "2025-12-14T11:00:00Z",
      "contracts": {
        // Sepolia contract addresses...
      }
    },
    "1": {
      "networkId": 1,
      "networkName": "mainnet",
      "deployedAt": "2025-12-14T12:00:00Z",
      "contracts": {
        // Mainnet contract addresses...
      }
    }
  },
  "activeNetwork": 31337,
  "availableNetworks": [31337, 11155111, 1]
}
```

### Query Parameters
```
GET /contracts                    # All networks
GET /contracts?network=31337      # Specific network
GET /contracts?network=sepolia    # By network name
GET /contracts/anvil              # Network-specific endpoint
```

## Wagmi Hook Generation

Use Wagmi CLI with configuration in `wagmi.config.ts`:

```typescript
import { defineConfig } from '@wagmi/cli'
import { foundry } from '@wagmi/cli/plugins'
import { readFileSync } from 'fs'

// Load deployment data for active network
const deployments = JSON.parse(
  readFileSync('./server/deployments/anvil.json', 'utf-8')
)

export default defineConfig({
  out: 'hooks/generated.ts',
  plugins: [
    foundry({
      project: '.',
      deployments: {
        Phlimbo: deployments.contracts.phlimbo.address,
        PhUSDStableMinter: deployments.contracts.phUSDStableMinter.address
      }
    })
  ]
})
```

### Publishing Wagmi Hooks

Generated hooks are published as `@behodler/wagmi-hooks` package:

1. **Generate hooks**: `npm run generate:hooks`
2. **Verify output**: Check `hooks/generated.ts`
3. **Update package.json**: Version bump
4. **Publish**: `npm publish --access public`
5. **Consume in UI**: `npm install @behodler/wagmi-hooks@latest`

## Environment Configuration

### CRITICAL: Files That Must NEVER Be Committed

**The following files contain sensitive credentials and must NEVER be added to source control:**

- **`.envrc`** - Contains environment variables including private keys and API tokens
- **`.npmrc`** - Contains authentication tokens for package registries

These files are listed in `.gitignore` and must remain there. If you ever see these files tracked in git, immediately run:
```bash
git rm --cached .envrc .npmrc
```

**Use example files instead**: Create `.envrc.example` and `.npmrc.example` with placeholder values for documentation purposes.

### Required Variables in `.env`

```bash
# Network Configuration
ANVIL_PORT=8545
ANVIL_CHAIN_ID=31337

# Sepolia Configuration (names as used by the npm scripts; set in .envrc)
RPC_SEPOLIA=https://sepolia.infura.io/v3/YOUR_INFURA_KEY
SEPOLIA_WETH_SEED=  # optional, wei (default 0.1 ether; .envrc sets 0.4 ether): total ETH wrapped for the two WETH UniV2 pools, AND, separately, the UniswapHelper V3 mock router WETH reserve, AND, separately, the ETH side of SYAHarvester's V4 ETH/USDC pool

# Mainnet Configuration (PRODUCTION - USE WITH EXTREME CAUTION)
MAINNET_RPC_URL=https://mainnet.infura.io/v3/YOUR_INFURA_KEY
MAINNET_CHAIN_ID=1

# API Server
API_PORT=3001
API_HOST=localhost

# Deployment Keys (NEVER COMMIT REAL KEYS)
ANVIL_PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
DEPLOYER_SEPOLIA_pk=  # Sepolia deployer key (.envrc); never print it
MAINNET_PRIVATE_KEY=  # Load from hardware wallet or secure vault

# Etherscan API Keys (for verification)
ETHERSCAN_API_KEY=YOUR_ETHERSCAN_API_KEY
```

### .envrc for direnv (optional)
```bash
# Load environment variables
dotenv

# Export for Foundry
export FOUNDRY_OPTIMIZER=true
export FOUNDRY_OPTIMIZER_RUNS=200
```

### .npmrc Requirements (DO NOT COMMIT - use .npmrc.example)
```
@behodler:registry=https://npm.pkg.github.com
//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}
```

## Development Guidelines

### Test-Driven Development (TDD)

**ALL** features, bug fixes, and modifications MUST follow TDD principles:

1. **Red Phase**: Write failing tests that define expected behavior
2. **Green Phase**: Write minimal code to make tests pass
3. **Refactor Phase**: Improve code while keeping tests green

### Testing Commands

```bash
# Run all tests
forge test

# Run tests with verbose output
forge test -vvv

# Run specific contract tests
forge test --match-contract PhlimboTest

# Run specific test
forge test --match-test testDepositYield

# Check test coverage
forge coverage

# Generate coverage report
forge coverage --report lcov
```

### Pre-deployment Tests
Run Foundry tests before deploying to ANY network:
```bash
forge test
```

All tests must pass before deployment to Sepolia or Mainnet.

### Post-deployment Verification
Verify contracts deployed correctly:

```bash
# Check contract exists at address
cast code <address> --rpc-url $RPC_URL

# Verify contract state
cast call <address> "totalYield()" --rpc-url $RPC_URL

# Check deployment progress
cat progress.<chainId>.json
```

## Phoenix Terminology

### CRITICAL: phUSD vs pxUSD

**The token is called phUSD, NOT pxUSD**

- **phUSD** (Phoenix USD) - The correct token name for this project
- **pxUSD** - A completely different token that exists on mainnet, owned by another company
- **NEVER** use pxUSD in any Phoenix-related code, documentation, or UI
- If you encounter pxUSD in Phoenix code, it's a bug and must be replaced with phUSD

### Historical Context
- Original planning may reference "FlaxToken" - this is now phUSD
- Token symbol: "phUSD"
- Token name: "Phoenix USD"
- Contract may still use legacy names internally, but public-facing must be phUSD

## Vault-RM Naming Conventions (for dependencies)

### YieldStrategy vs Vault Distinction

When integrating with vault-RM or related contracts:

**YieldStrategy** (Our Adapter Pattern):
- Interface: `IYieldStrategy`
- Abstract base: `AYieldStrategy`
- Concrete implementation: `ERC4626YieldStrategy`
- Purpose: OUR adapter pattern for integrating external yield sources

**Vault** (External ERC4626 Vaults):
- Variable names: `autoDolaVault`, `vault`
- Purpose: External ERC4626 contracts we integrate with
- Example: Inverse Finance's autoDola vault

**Usage Rule**:
- Referring to our adapter → use YieldStrategy
- Referring to external ERC4626 → use Vault

```solidity
// Correct usage
IYieldStrategy public yieldStrategy;
address public autoDolaVault = 0x...;
ERC4626YieldStrategy strategy = new ERC4626YieldStrategy(owner, underlying, autoDolaVault);
```

## Integration with Phoenix UI

The Phoenix UI should:
1. Fetch contract data from `http://localhost:3001/contracts?network=31337`
2. Import generated Wagmi hooks: `import { usePhlimbo } from '@behodler/wagmi-hooks'`
3. Use Rainbow wallet (wagmi/viem) to interact with contracts
4. Support network switching (Anvil, Sepolia, Mainnet)

### Phoenix UI Integration Example
```typescript
// In Phoenix UI
const response = await fetch('http://localhost:3001/contracts?network=31337')
const { networks } = await response.json()
const anvilContracts = networks[31337].contracts

// Use generated hooks
import { usePhlimboStake } from '@behodler/wagmi-hooks'

const { write: stake } = usePhlimboStake()
```

## Server Infrastructure

### Express API on Port 3001

The server should:
- Serve on `http://localhost:3001`
- Support CORS for local development
- Expose `/contracts` endpoint
- Support network-specific queries
- Serve contract ABIs and addresses
- Include deployment metadata (timestamp, deployer, etc.)

### Server Implementation Pattern
```javascript
// server/index.js
const express = require('express')
const cors = require('cors')
const fs = require('fs')

const app = express()
app.use(cors())

app.get('/contracts', (req, res) => {
  const network = req.query.network || '31337'
  const deployments = loadDeployments(network)
  res.json(deployments)
})

app.listen(3001, () => {
  console.log('Deployment server running on http://localhost:3001')
})
```

## Multi-Network Deployment Resilience

### Handling Partial Failures

Deployments can fail partway through. The progress file system enables recovery:

**Scenario 1: Network Interruption**
```bash
# Deployment fails after deploying 2 of 5 contracts
npm run deploy:sepolia
# Error: Network timeout

# Resume deployment (forge --resume re-sends only the unconfirmed transactions)
npm run deploy:sepolia:resume
```

**Scenario 2: Gas Price Spike**
```bash
# Deployment fails due to insufficient funds
npm run deploy:mainnet
# Error: insufficient funds for gas

# Add funds, then resume
npm run deploy:mainnet
# Skips completed steps, continues deployment
```

**Scenario 3: Manual Inspection**
```bash
# Deploy first few contracts, then stop to verify
npm run deploy:sepolia
# Ctrl+C after 2 contracts

# Verify contracts on Etherscan
# Continue when satisfied (never re-run deploy:sepolia here: it starts a fresh deployment)
npm run deploy:sepolia:resume
```

### Progress File Best Practices

1. **Version control**: Commit progress files to track deployment history
2. **Backup**: Keep backups before mainnet deployments
3. **Reset**: Delete progress file to force fresh deployment
4. **Audit**: Review progress file before continuing failed deployment
5. **Network isolation**: Never copy progress files between networks

## The Temp Scratchpad Script

`script/interactions/Temp.s.sol` (contract `Temp`, run via `npm run Temp:preview` / `npm run Temp:broadcast`) is a **persistent placeholder for one-off, temporary blockchain actions**. It is reused over and over — its body is overwritten each time a new ad-hoc action is needed.

**When the user says "make the temp script do X" (or "write the temp script to ...", "have the temp script ..."), they mean: REPLACE the existing contents of `script/interactions/Temp.s.sol` with the new logic.** Do NOT create a new file (e.g. `TempDoX.s.sol`). Preserve the contract name `Temp` and the file path so the `Temp:preview` / `Temp:broadcast` npm scripts keep working. Keep the same hardened conventions the prior body used (live-quoted slippage floors never 0, preview/broadcast split, mainnet chainid guard, atomic amount-dependent chains).

## File Organization

- **script/**: Foundry deployment scripts (Solidity) - one per network
- **src/mocks/**: Mock contracts for Anvil testing
- **src/interfaces/**: Contract interfaces
- **server/**: Node.js API server and extraction utilities
- **hooks/**: Generated Wagmi hooks (auto-generated, don't edit manually)
- **lib/**: Git submodules (never commit changes here)
- **test/**: Test files (TDD required)
- **progress.*.json**: Deployment state files (version controlled)

## Common Commands

```bash
# Initialize project
forge install
git submodule update --init --recursive
npm install

# Run Anvil development workflow
npm run dev:anvil

# Deploy to Sepolia
npm run deploy:sepolia

# Deploy to Mainnet (PRODUCTION - USE WITH CAUTION)
npm run deploy:mainnet

# Rebuild contracts only
forge build

# Format Solidity code
forge fmt

# Generate gas snapshots
forge snapshot

# Extract addresses for specific network
npm run extract:anvil
npm run extract:sepolia
npm run extract:mainnet

# Restart API server
npm run serve

# Generate Wagmi hooks
npm run generate:hooks

# Run tests
forge test
forge test -vvv
```

## Development Workflow

### Anvil (Local Development)
1. **Setup**: Clone repo, initialize submodules, install dependencies
2. **Development**: Make changes to deployment scripts or contracts
3. **Testing**: Run `forge test` to verify deployment logic
4. **Deploy**: Run `npm run dev:anvil` to start Anvil and deploy
5. **Verify**: Check `http://localhost:3001/contracts?network=31337`
6. **Integrate**: Phoenix UI fetches contracts and uses generated hooks

### Sepolia (Testnet) — `script/DeployMocksSepolia.s.sol` (story 098)
A fresh, full-surface deployment of the current contract set onto Sepolia, backed entirely by
**mock** tokens (unrestricted `mint`). It is a standalone copy derived from `DeployMocks.s.sol`,
which stays the anvil script and is not shared with it — re-derive by hand when DeployMocks changes.
The script header lists exactly what was dropped (anvil gates, `vm.roll`, the 300-ETH WETH seed,
the StableStakerV1 -> V2 cutover rehearsal, the DOLA autoDOLA -> sDOLA repoint rehearsal, the
anvil seed stakers and the Kendu promo) and what was kept (the disabled index-6 placeholder, so
NudgeRatchet sits at dispatcher index / ERC-1155 id 7 as on mainnet). SYA, StableStaker and
SYAHarvester were re-synced with DeployMocks stories 115/116 and the claim unblock: USDe is
registered with SYA, StableStakerV2 claims are open, and SYAHarvester comes from an add-on, as do
the deepened phUSD/sUSDS pool, the Antimatter/sUSDS pool and the demo Antimatter (story 112/114/120). One
Sepolia-only addition: MockSUSDS is priced at 1.1 USDS, with the phUSD/sUSDS pair seeded at phUSD par.
Story 137 mirrors the post-NFT-overhaul mainnet: no old batch minting at all (`BatchNFTMinter` and
`RatchetBatchNFTMinter` are zero placeholders), `NudgeDiscountBatchMinter` wired with the mainnet params
in `NudgeDiscountMainnetBase.sol` (pinned by `test/DeployMocksSepoliaNudgeDiscountParams.t.sol`) but on
1-day streams with a pot seeded via `collectNudge`, and ratchet minting disabled after the deployer
mints and stakes 5 ratchets. The PSM USDS reserve check for `buyAndBurn` lives in the uniswap-helper add-on.

**Ownership exception.** Every contract is owned by the deployer EOA. Rules 4-5 under *Required
Behavior* gate relaxations on chainId 31337; this mock Sepolia stack is an explicit product-owner
exception, because every token is a mock and nothing of value is at stake. It does not extend to
any script that touches real assets.

1. **Configure**: `.envrc` provides `RPC_SEPOLIA`, `DEPLOYER_SEPOLIA_pk` and `ETHERSCAN_API_KEY`;
   optionally `SEPOLIA_WETH_SEED` (wei, default 0.1 ether total). Fund the deployer with the
   Sepolia ETH the story-098 completion notes measured.
2. **Test**: `forge build --sizes`, `forge fmt --check`, `forge test`
3. **Preview**: `npm run deploy:sepolia-preview` (simulation, no broadcast)
4. **Deploy**: `npm run deploy:sepolia` — broadcasts `--slow` (roughly an hour), then chains into
   `uniswap-helper:sepolia` (`script/DeployUniswapHelperSepolia.s.sol`: UniswapHelper + its venue
   mocks, appended to `progress.11155111.json`), which runs `extract:sepolia` and `generate:ts-sepolia`.
   Against an existing stack, run `npm run uniswap-helper:sepolia` standalone (`:sepolia-preview`
   simulates without touching the progress file); it is a no-op once UniswapHelper is recorded.
   `deploy:sepolia` then chains into `sya-harvester:sepolia` (`script/DeploySyaHarvesterSepolia.s.sol`:
   SYAHarvester + its Router NG / Curve / V4 PoolManager mocks, a faucet-sized ETH/USDC pool and a
   100k mock-USDC flash float in the PoolManager, no smoke harvest), which must run after the
   UniswapHelper add-on because the DOLA route uses its MockCurveDolaMetaPool. Same preview and
   idempotency rules.
   Last in the chain, `antimatter-pool:sepolia` (`script/DeployAntimatterPoolSepolia.s.sol`) mirrors
   DeployMocks Phases 11.9/11.10/11.14: deepens the phUSD/sUSDS pair (LP to UniPoolerV2), runs the
   Antimatter/sUSDS cutover through `AntimatterPoolSeeder`, and mints the deployer 10k demo AM.
5. **Resume**: after a partial broadcast, `npm run deploy:sepolia:resume` (forge `--resume`)
6. **Result**: `server/deployments/sepolia-addresses.ts` exports
   `sepoliaAddresses: ContractAddresses`. `generate:ts-sepolia` never rewrites `addresses.ts`;
   it fails loudly if the Sepolia key set differs from the interface. Commit the generated file.
7. **Verify** (optional): `forge verify-contract <address> <name> --chain sepolia`

### Mainnet (Production)
1. **Audit**: Ensure contracts are audited and reviewed
2. **Test**: Deploy to Sepolia first, verify functionality
3. **Backup**: Backup all progress files and configurations
4. **Secure Keys**: Use hardware wallet or secure vault for private keys
5. **Deploy**: Run `npm run deploy:mainnet` (with --slow flag for safety)
6. **Verify**: Verify contracts on Etherscan
7. **Monitor**: Watch deployment progress, be ready to pause if issues
8. **Finalize**: Update progress file, commit, and announce deployment

## Troubleshooting

### Submodules Not Initializing
```bash
git submodule update --init --recursive --remote
```

### Anvil Port Already in Use
```bash
pkill anvil
lsof -i :8545
npm run start:anvil
```

### Deployment Fails Partway
```bash
# Check progress file
cat progress.<chainId>.json

# Review failed steps
# Fix issue (add gas, fix network, etc.)

# Resume deployment
npm run deploy:<network>
```

### Progress File Corruption
```bash
# Backup corrupted file
cp progress.31337.json progress.31337.json.bak

# Manually edit or delete to reset
rm progress.31337.json

# Redeploy from scratch
npm run deploy:anvil
```

### Contract Verification Fails
```bash
# Verify manually with source code
forge verify-contract <address> <contract-name> --chain sepolia --etherscan-api-key $ETHERSCAN_API_KEY

# Or use Etherscan UI verification
```

### API Server Not Responding
```bash
# Verify deployment completed
ls server/deployments/

# Check server logs
npm run serve

# Verify port not in use
lsof -i :3001

# Kill existing server
pkill -f "node server/index.js"
```

### Forge Build Errors
```bash
# Clean build cache
forge clean

# Rebuild
forge build

# Check remappings
forge remappings
```

## Security Notes

### Private Key Management

**CRITICAL SECURITY RULES**:
- **Anvil keys**: Default Anvil private key is publicly known - NEVER use on real networks
- **Sepolia keys**: Use dedicated testnet wallet, minimal ETH
- **Mainnet keys**: Use hardware wallet (Ledger, Trezor) or secure vault (AWS KMS, etc.)
- **Never commit**: Private keys must NEVER be committed to git
- **.env file**: Must be in .gitignore
- **CI/CD**: Use secret management (GitHub Secrets, etc.)

### Deployment Security Checklist

Before deploying to Mainnet:
- [ ] Contracts audited by professional security firm
- [ ] All tests passing with 100% coverage on critical paths
- [ ] Deployed to Sepolia and tested thoroughly
- [ ] Multi-sig or governance controls in place
- [ ] Emergency pause mechanisms verified
- [ ] Upgrade paths considered (proxy patterns if needed)
- [ ] Deployment script reviewed by multiple team members
- [ ] Private keys secured with hardware wallet or vault
- [ ] Gas price and limits configured appropriately
- [ ] Backup plan in place if deployment fails
- [ ] **Every safety parameter explicitly justified** (slippage/`minAmountOut`, deadlines, oracle staleness, fees, access-control addresses, caps, reward durations) — none left at zero or a default; see [Configuration Safety](#configuration-safety-non-negotiable)
- [ ] **Cutovers deregister every empty or unusable old contract from its global Pauser** (see [Cutovers: Deregister Retired Contracts](#cutovers-deregister-retired-contracts-from-their-global-pauser-required))
- [ ] **In-script `require` guards reject unsafe defaults** on real networks (script refuses to broadcast rather than deploy something dangerous)

### Local Development Only

This infrastructure includes features designed for **local testing only**:
- Mock contracts with unlimited minting
- Default Anvil private keys
- Unrestricted permissions
- Simplified initialization

**NEVER** deploy these configurations to Sepolia or Mainnet.

## Reference Projects

### Canonical Sibling Project
**deployment-staging-RM**: Located at `/home/justin/code/reflax-mint/deployment-staging/`

This sibling project demonstrates the same architecture patterns for Phase 1 contracts:
- Git submodule management
- Deployment orchestration
- Wagmi hook generation
- API server structure
- TDD testing approach

**Key Differences from Sibling**:
- phStaging2 deploys Phase 2 contracts (phlimbo, phUSD-stable-minter)
- deployment-staging-RM deploys Phase 1 contracts (vault-RM, behodler3-tokenlaunch, flax-token)
- phStaging2 uses `progress.<chainId>.json` for multi-network resilience
- Both share similar npm scripts and server infrastructure patterns

## Important Constraints

- This repo contains **no production contract code** - only deployment orchestration
- All contract logic lives in submodule repos (phlimbo, phUSD-stable-minter)
- Changes to contract code must be made in respective repos and pulled via submodule updates
- This is a **multi-network deployment tool** - supports Anvil, Sepolia, and Mainnet
- Follow Solidity best practices and naming conventions
- Use Foundry testing tools exclusively (no Hardhat or Truffle)
- Always use phUSD (NOT pxUSD) for Phoenix token references

## Repository Management

When working with this repo:
- Keep deployment scripts simple and focused
- Document any contract initialization requirements
- Update this CLAUDE.md when adding new contracts or changing architecture
- Test full deployment workflow after changes
- Maintain progress files in version control for deployment history
- Use network-specific scripts for different deployment targets
- Verify contracts on Etherscan after Sepolia/Mainnet deployments
- Follow TDD principles for all changes

### package.json Script Ordering

When adding a new entry to the `scripts` block in `package.json`, **append it at the end of the list** rather than inserting it alphabetically or grouping it with related scripts. This makes the most recently added scripts visible at a glance and preserves a rough chronological history of script additions. Do not reorder existing scripts when adding a new one.

### Tax Ledger: Every Mainnet Broadcast Key Records Its Transactions (REQUIRED)

Every transaction this repo sends to **mainnet** must be recorded, with its Rand (ZAR) value at the
time, in the append-only tax ledger at `ledger/transactions.csv` (columns documented in
`ledger/README.md`). This applies to every new or modified npm key that broadcasts to mainnet. It is
additive: existing keys are not retrofitted, and Sepolia/anvil keys need nothing.

- **Final step**: end the broadcasting key with `&& node scripts/ledger-record.js <Script.s.sol> 1`,
  where `<Script.s.sol>` is the forge script file whose `broadcast/<Script.s.sol>/1/run-latest.json`
  holds the receipts. Place it after any post-broadcast patch/verify steps (the recorder never exits
  non-zero, so it cannot abort them, but keep it last so it records the confirmed run). A key that
  broadcasts several forge scripts records each one.
- **What is captured automatically**: tx hash, block timestamp, SA tax year, gas fee in ETH and ZAR,
  native ETH value in ZAR, net ERC-20 flows into/out of the sending wallet with ZAR unit prices,
  and the calling npm key (`npm_lifecycle_event`). Prices come from CoinGecko at block time,
  except phUSD, which is inferred from the phUSD/sUSDS Uniswap V2 pair's reserve ratio (read once
  per run, at the block before its first transaction) times sUSDS/ZAR.
- **Optional note**: callers add clarity with `LEDGER_NOTE="..." npm run <key>`. Mention
  `LEDGER_NOTE` in the key's `//` comment when the transactions need explaining (e.g. what a token
  flow represents for tax).
- **Transactions sent outside forge** (cast, UI, Etherscan, Temp scratchpad runs not wired to the
  recorder): `npm run ledger:record -- --tx 0x... --note "..."`.
- **Never edit or delete ledger rows.** Rows that could not be priced (`price_status=missing`) are
  fixed by `npm run ledger:reprice`, which appends a superseding `repriced` row. Commit
  `ledger/transactions.csv` along with the broadcast that produced it.
- **Do not add the recorder to `:preview` keys.** Previews do not broadcast.
