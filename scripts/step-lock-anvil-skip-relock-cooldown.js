#!/usr/bin/env node
// Story 148 - ANVIL ONLY: skip a running StepLockGate relock cooldown (nft-staking:046) so UI beta testers
// can relock straight after a claim / lapse instead of waiting relockCooldownHours (1 h at deploy).
//
//   npm run step-lock:anvil:skip-relock-cooldown
//
// Refuses unless `cast chain-id` is 31337. Reads the gate from server/deployments/progress.31337.json
// (.contracts.StepLockGate.address) and its relockAllowedAt(). With no cooldown running (0, or not after the
// latest block's timestamp) it prints "no cooldown running" and exits 0. Otherwise it sets the next block's
// timestamp to exactly relockAllowedAt (evm_setNextBlockTimestamp: deterministic under anvil --block-time 5,
// unlike an evm_increaseTime delta) and mines it (evm_mine). Prints before/after timestamps.
//
// Env: ANVIL_RPC_URL (default http://localhost:8545); STEP_LOCK_ANVIL_PROGRESS overrides the progress file
// (tests only). Needs `cast` on PATH. Never signs anything: two anvil-only RPC methods, no transaction.

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const RPC = process.env.ANVIL_RPC_URL || 'http://localhost:8545';
const PROGRESS =
    process.env.STEP_LOCK_ANVIL_PROGRESS || path.join(__dirname, '..', 'server', 'deployments', 'progress.31337.json');

function die(msg) {
    console.error(`step-lock:anvil:skip-relock-cooldown: ${msg}`);
    process.exit(1);
}

function cast(args) {
    const r = spawnSync('cast', [...args, '--rpc-url', RPC], { encoding: 'utf8' });
    if (r.error) die(`cannot run cast: ${r.error.message}`);
    if (r.status !== 0) die(`cast ${args.join(' ')} failed: ${(r.stderr || r.stdout || '').trim()}`);
    return r.stdout.trim();
}

// `cast call` prints e.g. "1733222400 [1.733e9]"; `cast block --field` may print decimal or hex.
function num(out, what) {
    const tok = String(out).trim().split(/\s+/)[0];
    try {
        return BigInt(tok);
    } catch {
        die(`could not parse ${what} from "${out}"`);
    }
}

const chainId = num(cast(['chain-id']), 'chain id');
if (chainId !== 31337n) die(`refusing: chain id ${chainId} is not anvil (31337). This key is Anvil-only.`);

if (!fs.existsSync(PROGRESS)) die(`missing ${PROGRESS} (run npm run dev first)`);
let gate;
try {
    gate = JSON.parse(fs.readFileSync(PROGRESS, 'utf8')).contracts.StepLockGate.address;
} catch (e) {
    die(`no .contracts.StepLockGate.address in ${PROGRESS}: ${e.message}`);
}
if (!/^0x[0-9a-fA-F]{40}$/.test(gate || '') || /^0x0{40}$/.test(gate)) die(`bad StepLockGate address "${gate}"`);

const allowedAt = num(cast(['call', gate, 'relockAllowedAt()(uint256)']), 'relockAllowedAt()');
const before = num(cast(['block', 'latest', '--field', 'timestamp']), 'latest block timestamp');
console.log(`StepLockGate:            ${gate}`);
console.log(`relockAllowedAt():       ${allowedAt}`);
console.log(`latest block timestamp:  ${before}`);

if (allowedAt === 0n || allowedAt <= before) {
    console.log('no cooldown running - nothing to skip');
    process.exit(0);
}

cast(['rpc', 'evm_setNextBlockTimestamp', allowedAt.toString()]);
cast(['rpc', 'evm_mine']);
const after = num(cast(['block', 'latest', '--field', 'timestamp']), 'latest block timestamp');
if (after < allowedAt) die(`time did not advance far enough: block ${after} < relockAllowedAt ${allowedAt}`);
console.log(`skipped ${allowedAt - before}s: latest block timestamp ${before} -> ${after} (>= relockAllowedAt ${allowedAt})`);
console.log('a new lock is allowed now');
