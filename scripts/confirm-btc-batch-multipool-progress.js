#!/usr/bin/env node
/**
 * confirm-btc-batch-multipool-progress.js  (phStaging2:151, epic btc-batch-multipool; modelled on
 * confirm-step-lock-progress.js)
 *
 * Flips server/deployments/progress.btc-batch-multipool.1.json from `pending` to `completed`, on evidence the forge
 * script cannot see itself. DeployMainnetBtcBatchMultipool writes the file in forge's LOCAL pass, before anything is
 * signed. This runs after forge exits, chained in `btc-batch-multipool:broadcast`, and requires for each recorded
 * contract (MultiPoolerV2, WbtcBatchNFTMinter):
 *   1. if broadcast/DeployMainnetBtcBatchMultipool.s.sol/1/run-latest.json holds its CREATE: a success receipt, at the
 *      progress file's address;
 *   2. live code at that address (`cast code` against $RPC_MAINNET; the URL is never echoed).
 * Every CALL in run-latest must also have a success receipt (a failed auth swap must not be confirmed).
 *
 * A resume run that deployed nothing is confirmed from live code alone. Re-running on a `completed` file is a no-op
 * rewrite.
 *
 * OPTIONS (for tests on scratch copies; production runs with none)
 *   --run-latest <path>   --progress <path>
 *   --code-stub <0|1>     do not call `cast code`; treat every address as having (1) or lacking (0) code
 *
 * Exit codes:
 *   0 - completed (or already completed)
 *   2 - a CREATE / CALL receipt is missing or unsuccessful
 *   4 - progress missing, unparseable, wrong chain, or disagrees with the receipts
 *   5 - no code at an address yet (still pending?) or RPC_MAINNET unset
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
// progress key -> forge contractName of its CREATE
const CONTRACTS = {
    MultiPoolerV2: 'MultiPoolerV2',
    WbtcBatchNFTMinter: 'BatchNFTMinter',
};

function fail(code, msg) {
    console.error(`ERROR (${code}): ${msg}`);
    process.exit(code);
}

function parseArgs(argv) {
    const opts = {
        runLatest: path.join(ROOT, 'broadcast', 'DeployMainnetBtcBatchMultipool.s.sol', '1', 'run-latest.json'),
        progress: path.join(ROOT, 'server', 'deployments', 'progress.btc-batch-multipool.1.json'),
        codeStub: null,
    };
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (a === '--run-latest' && argv[i + 1]) opts.runLatest = path.resolve(argv[++i]);
        else if (a === '--progress' && argv[i + 1]) opts.progress = path.resolve(argv[++i]);
        else if (a === '--code-stub' && (argv[i + 1] === '0' || argv[i + 1] === '1')) opts.codeStub = argv[++i] === '1';
        else fail(4, `Unknown or incomplete argument: ${a}`);
    }
    return opts;
}

function okStatus(s) {
    return s === '0x1' || s === 1 || s === '1';
}

/** Parse run-latest.json (or null when absent). */
function loadRunLatest(file) {
    if (!fs.existsSync(file)) return null;
    let run;
    try {
        run = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch (e) {
        fail(4, `run-latest.json unparseable: ${e.message}`);
    }
    if (run.chain !== undefined && Number(run.chain) !== 1) fail(4, `run-latest.json chain is ${run.chain}, expected 1`);
    return run;
}

/** The CREATE address of `contractName` in a run (null when absent); refuses a failed or duplicated CREATE. */
function createFromRun(run, contractName) {
    if (!run) return null;
    const creates = (run.transactions || []).filter(
        (t) => t.transactionType === 'CREATE' && t.contractName === contractName && t.contractAddress
    );
    if (creates.length === 0) return null;
    if (creates.length !== 1) fail(2, `expected at most one ${contractName} CREATE in run-latest.json, found ${creates.length}`);
    const tx = creates[0];
    const receipt = (run.receipts || []).find((r) => r.transactionHash === tx.hash);
    if (!receipt) fail(2, `no receipt for the ${contractName} CREATE ${tx.hash} - the broadcast did not land`);
    if (!okStatus(receipt.status)) fail(2, `${contractName} CREATE ${tx.hash} receipt status ${receipt.status}, not success`);
    return tx.contractAddress;
}

/** Every CALL in the run has a success receipt. */
function requireCallsSucceeded(run) {
    if (!run) return 0;
    const calls = (run.transactions || []).filter((t) => t.transactionType === 'CALL');
    for (const t of calls) {
        const receipt = (run.receipts || []).find((r) => r.transactionHash === t.hash);
        if (!receipt) fail(2, `no receipt for CALL ${t.function || ''} ${t.hash} - the broadcast did not land`);
        if (!okStatus(receipt.status)) fail(2, `CALL ${t.function || ''} ${t.hash} receipt status ${receipt.status}, not success`);
    }
    return calls.length;
}

function liveCode(addr, opts) {
    if (opts.codeStub !== null) return opts.codeStub;
    const rpc = process.env.RPC_MAINNET;
    if (!rpc) fail(5, 'RPC_MAINNET unset - cannot confirm live code');
    let code;
    try {
        code = execFileSync('cast', ['code', addr, '--rpc-url', rpc], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
    } catch (e) {
        fail(5, `cast code ${addr} failed (RPC error) - re-run this script`);
    }
    return code && code !== '0x';
}

function main() {
    const opts = parseArgs(process.argv.slice(2));
    if (!fs.existsSync(opts.progress)) fail(4, `no progress file at ${opts.progress}`);
    let p;
    try {
        p = JSON.parse(fs.readFileSync(opts.progress, 'utf8'));
    } catch (e) {
        fail(4, `progress unparseable: ${e.message}`);
    }
    if (p.chainId !== 1) fail(4, `progress chainId is ${p.chainId}, expected 1`);
    const run = loadRunLatest(opts.runLatest);

    const recorded = Object.keys(CONTRACTS).filter((k) => p.contracts && p.contracts[k] && p.contracts[k].address);
    if (recorded.length === 0) fail(4, 'progress records no btc-batch-multipool contract');
    for (const key of recorded) {
        const entry = p.contracts[key];
        const fromRun = createFromRun(run, CONTRACTS[key]);
        if (fromRun && fromRun.toLowerCase() !== entry.address.toLowerCase()) {
            fail(4, `progress ${key} (${entry.address}) != run-latest CREATE (${fromRun}) - investigate`);
        }
        if (!liveCode(entry.address, opts)) fail(5, `no code at ${key} ${entry.address} yet - re-run this script later`);
        entry.deployed = true;
        console.log(`${key} ${entry.address}: ${fromRun ? 'success receipt + ' : ''}live code confirmed`);
    }
    const n = requireCallsSucceeded(run);
    if (run) console.log(`${n} CALL receipt(s) in run-latest: all success`);

    p.deploymentStatus = 'completed';
    fs.writeFileSync(opts.progress, JSON.stringify(p, null, 2) + '\n', 'utf8');
    console.log(`progress marked completed (stage: ${p.stage})`);
}

if (require.main === module) main();

module.exports = { createFromRun, loadRunLatest, requireCallsSucceeded, CONTRACTS };
