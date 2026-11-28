#!/usr/bin/env node
/**
 * confirm-step-lock-progress.js  (phStaging2:142, sprint step-lock; modelled on confirm-nudge-discount-progress.js)
 *
 * Flips server/deployments/progress.step-lock.1.json from `pending` to `completed`, on evidence the forge script
 * cannot see itself. DeployMainnetStepLock writes the file in forge's LOCAL pass, before anything is signed. This runs
 * after forge exits, chained in `step-lock:broadcast`, and requires for each recorded contract
 * (NudgeStreamerV2, NudgeDiscountLockableBatchMinter, StepLockGate, UsdcToWbtcAccumulator):
 *   1. if broadcast/DeployMainnetStepLock.s.sol/1/run-latest.json holds its CREATE: a success receipt, at the
 *      progress file's address;
 *   2. live code at that address (`cast code` against $RPC_MAINNET; the URL is never echoed).
 * It also records the CUTOVER BLOCK for `step-lock:verify`: the block of the successful `enable()` call on the
 * recorded StepLockGate, from the same run-latest (`cutover.enableBlock`, `cutover.enableTx`). A later resume run
 * (whose run-latest no longer holds the enable() tx) keeps the value already recorded; the forge script carries it.
 *
 * A resume run that deployed nothing is confirmed from live code alone. Re-running on a `completed` file is a no-op.
 *
 * OPTIONS (for tests on scratch copies; production runs with none)
 *   --run-latest <path>   --progress <path>
 *   --code-stub <0|1>     do not call `cast code`; treat every address as having (1) or lacking (0) code
 *   --enable-block <n>    record this cutover block by hand (only if the enable() receipt is lost; read it from
 *                         Etherscan). Refused if a different block is already recorded.
 *
 * Exit codes:
 *   0 - completed (or already completed)
 *   2 - a CREATE / enable() receipt is missing or unsuccessful
 *   4 - progress missing, unparseable, wrong chain, or disagrees with the receipts
 *   5 - no code at an address yet (still pending?) or RPC_MAINNET unset
 *   6 - the gate is recorded but no cutover block is known (re-run with --enable-block)
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const CONTRACTS = {
    NudgeStreamerV2: 'NudgeStreamerV2',
    NudgeDiscountLockableBatchMinter: 'BatchNFTMinterNudgeDiscountLockable',
    StepLockGate: 'StepLockGate',
    UsdcToWbtcAccumulator: 'UsdcToWbtcAccumulator',
};

function fail(code, msg) {
    console.error(`ERROR (${code}): ${msg}`);
    process.exit(code);
}

function parseArgs(argv) {
    const opts = {
        runLatest: path.join(ROOT, 'broadcast', 'DeployMainnetStepLock.s.sol', '1', 'run-latest.json'),
        progress: path.join(ROOT, 'server', 'deployments', 'progress.step-lock.1.json'),
        codeStub: null,
        enableBlock: null,
    };
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (a === '--run-latest' && argv[i + 1]) opts.runLatest = path.resolve(argv[++i]);
        else if (a === '--progress' && argv[i + 1]) opts.progress = path.resolve(argv[++i]);
        else if (a === '--code-stub' && (argv[i + 1] === '0' || argv[i + 1] === '1')) opts.codeStub = argv[++i] === '1';
        else if (a === '--enable-block' && /^[0-9]+$/.test(argv[i + 1] || '')) opts.enableBlock = Number(argv[++i]);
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

/** `{block, hash}` of the successful `enable()` call to `gate` in a run, or null. */
function enableFromRun(run, gate) {
    if (!run) return null;
    const calls = (run.transactions || []).filter(
        (t) =>
            t.transactionType === 'CALL' &&
            typeof t.function === 'string' &&
            t.function.startsWith('enable(') &&
            t.contractAddress &&
            t.contractAddress.toLowerCase() === gate.toLowerCase()
    );
    if (calls.length === 0) return null;
    if (calls.length !== 1) fail(2, `expected at most one gate enable() in run-latest.json, found ${calls.length}`);
    const receipt = (run.receipts || []).find((r) => r.transactionHash === calls[0].hash);
    if (!receipt) fail(2, `no receipt for gate enable() ${calls[0].hash}`);
    if (!okStatus(receipt.status)) fail(2, `gate enable() ${calls[0].hash} receipt status ${receipt.status}, not success`);
    const block = typeof receipt.blockNumber === 'string' ? parseInt(receipt.blockNumber, 16) : Number(receipt.blockNumber);
    if (!Number.isInteger(block) || block <= 0) fail(2, `gate enable() receipt has no usable blockNumber`);
    return { block, hash: calls[0].hash };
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
    if (recorded.length === 0) fail(4, 'progress records no step-lock contract');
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

    p.cutover = p.cutover || {};
    const gate = p.contracts.StepLockGate && p.contracts.StepLockGate.address;
    if (gate) {
        const en = enableFromRun(run, gate);
        const have = Number(p.cutover.enableBlock || 0);
        let block = en ? en.block : null;
        let hash = en ? en.hash : null;
        if (block === null && opts.enableBlock !== null) {
            block = opts.enableBlock;
            hash = 'manual (--enable-block)';
        }
        if (block !== null) {
            if (have !== 0 && have !== block) fail(4, `cutover.enableBlock already ${have}, refusing to overwrite with ${block}`);
            p.cutover.enableBlock = block;
            p.cutover.enableTx = hash;
            console.log(`cutover block (gate enable()): ${block}`);
        } else if (have === 0 && p.stage !== 'in_progress') {
            fail(6, 'the gate is enabled per progress but no enable() receipt is in run-latest and none is recorded - re-run with --enable-block <n>');
        }
    }

    p.deploymentStatus = 'completed';
    fs.writeFileSync(opts.progress, JSON.stringify(p, null, 2) + '\n', 'utf8');
    console.log(`progress marked completed (stage: ${p.stage})`);
}

if (require.main === module) main();

module.exports = { createFromRun, enableFromRun, loadRunLatest, CONTRACTS };
