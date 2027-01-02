#!/usr/bin/env node
/**
 * confirm-protocol-nft-v2-progress.js  (phStaging2:156, epic protocol-nft-v2; modelled on
 * confirm-btc-batch-multipool-progress.js)
 *
 * Flips server/deployments/progress.protocol-nft-v2.1.json from `pending` to `completed`, on evidence the forge
 * script cannot see itself. DeployMainnetProtocolNftV2 writes the file in forge's LOCAL pass, before anything is
 * signed. This runs after forge exits, chained in `protocol-nft-v2:broadcast`, and requires:
 *   1. every CREATE in broadcast/DeployMainnetProtocolNftV2.s.sol/1/run-latest.json is a contract the progress file
 *      records (same address AND same contractName; three CREATEs share the name `Uniboost`, so they are matched by
 *      address, never by name alone), with a success receipt. An unrecorded CREATE is refused;
 *   2. live code at every recorded address (`cast code` against $RPC_MAINNET; the URL is never echoed);
 *   3. every CALL in run-latest has a success receipt (a failed registration or disable must not be confirmed).
 * A receipt missing from run-latest.json is looked up on chain by hash (scripts/receipt-lookup.js, story 162): forge can
 * stop before it saves the last one. ledger-record.js reads only the file, so for each receipt found that way this prints
 * the command that records the transaction by hand.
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
 *   2 - a CREATE / CALL is unsuccessful, or has no receipt in run-latest.json nor on chain (never sent, not mined yet, or
 *       replaced by another transaction: see the runbook)
 *   4 - progress missing, unparseable, wrong chain, or disagrees with the receipts
 *   5 - no code at an address yet (still pending?) or RPC_MAINNET unset
 *   6 - a receipt is missing from run-latest.json and could not be looked up (RPC_MAINNET unset, unreachable, or an
 *       unusable answer). This says nothing about whether the transaction landed: fix the RPC and re-run
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { findReceipt } = require('./receipt-lookup.js');

const ROOT = path.join(__dirname, '..');
const RUNBOOK = 'docs/runbooks/protocol-nft-v2-cutover.md';
// progress key -> forge contractName of its CREATE
const CONTRACTS = {
    UniboostEYEV2: 'Uniboost',
    UniboostSCXV2: 'Uniboost',
    UniboostFLXV2: 'Uniboost',
    RatchetTreasurySplit: 'RatchetTreasurySplit', // Ratchet V2's dispatcher at index 11 (story 161)
    RatchetV2BatchNFTMinter: 'BatchNFTMinter',
    MintPageView: 'MintPageView', // progress-only: the view has no book key (ViewRouter resolves it)
};

function fail(code, msg) {
    console.error(`ERROR (${code}): ${msg}`);
    process.exit(code);
}

function parseArgs(argv) {
    const opts = {
        runLatest: path.join(ROOT, 'broadcast', 'DeployMainnetProtocolNftV2.s.sol', '1', 'run-latest.json'),
        progress: path.join(ROOT, 'server', 'deployments', 'progress.protocol-nft-v2.1.json'),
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

function creates(run) {
    if (!run) return [];
    return (run.transactions || []).filter((t) => t.transactionType === 'CREATE' && t.contractAddress);
}

/**
 * The success receipt of `tx`, from the run or from the chain, or an exit: 2 (reverted, or no such receipt), 6 (could not
 * ask). `lookup` is { rpcUrl, onFetched }: onFetched(hash) is called for a receipt accepted from the chain.
 */
function successReceipt(run, tx, label, lookup) {
    const found = findReceipt(run, tx.hash, lookup.rpcUrl);
    if (found.source === 'error') {
        fail(6, `no receipt for ${label} ${tx.hash} in run-latest.json, and it could not be looked up: ${found.reason}. Fix the RPC and re-run.`);
    }
    if (found.source === 'none') {
        fail(2, `no receipt for ${label} ${tx.hash} - the broadcast did not land: ${found.reason}. See ${RUNBOOK}, "A receipt that will never exist".`);
    }
    if (!okStatus(found.receipt.status)) {
        fail(2, `${label} ${tx.hash} receipt status ${found.receipt.status}, not success`);
    }
    return found;
}

function acceptFetched(found, tx, label, lookup) {
    if (found.source !== 'chain') return;
    console.log(`${label} ${tx.hash}: receipt missing from run-latest.json, read from the chain: success`);
    if (lookup.onFetched) lookup.onFetched(tx.hash);
}

/** The CREATE of `address` in a run (null when absent); refuses a failed CREATE or a contractName mismatch. */
function createFromRun(run, contractName, address, lookup) {
    const hits = creates(run).filter((t) => t.contractAddress.toLowerCase() === String(address).toLowerCase());
    if (hits.length === 0) return null;
    if (hits.length !== 1) fail(2, `expected at most one CREATE at ${address} in run-latest.json, found ${hits.length}`);
    const tx = hits[0];
    if (tx.contractName !== contractName) {
        fail(4, `run-latest CREATE at ${address} is a ${tx.contractName}, progress says ${contractName}`);
    }
    const label = `${contractName} CREATE`;
    const found = successReceipt(run, tx, label, lookup);
    if (found.source === 'chain' && String(found.receipt.contractAddress).toLowerCase() !== String(address).toLowerCase()) {
        fail(4, `${label} ${tx.hash} created ${found.receipt.contractAddress} on chain, progress says ${address}`);
    }
    acceptFetched(found, tx, label, lookup);
    return tx.contractAddress;
}

/** Every CREATE in the run must be one the progress file records. */
function requireCreatesRecorded(run, progress) {
    const recorded = Object.keys(CONTRACTS)
        .filter((k) => progress.contracts && progress.contracts[k] && progress.contracts[k].address)
        .map((k) => progress.contracts[k].address.toLowerCase());
    for (const t of creates(run)) {
        if (!recorded.includes(t.contractAddress.toLowerCase())) {
            fail(4, `run-latest CREATE ${t.contractName} at ${t.contractAddress} is not in the progress file - investigate`);
        }
    }
}

/** Every CALL in the run has a success receipt. */
function requireCallsSucceeded(run, lookup) {
    if (!run) return 0;
    const calls = (run.transactions || []).filter((t) => t.transactionType === 'CALL');
    for (const t of calls) {
        const label = `CALL ${t.function || ''}`.trim();
        acceptFetched(successReceipt(run, t, label, lookup), t, label, lookup);
    }
    return calls.length;
}

/** ledger-record.js reads receipts only from run-latest.json, so a transaction whose receipt is not there needs this. */
function printLedgerCommand(hash) {
    console.log('  The tax-ledger recorder will not see it. Record it by hand:');
    console.log(`  npm run ledger:record -- --tx ${hash} --note "protocol-nft-v2 cutover, receipt missing from run-latest.json"`);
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
    const lookup = { rpcUrl: process.env.RPC_MAINNET, onFetched: printLedgerCommand };

    const recorded = Object.keys(CONTRACTS).filter((k) => p.contracts && p.contracts[k] && p.contracts[k].address);
    if (recorded.length === 0) fail(4, 'progress records no protocol-nft-v2 contract');
    requireCreatesRecorded(run, p);
    for (const key of recorded) {
        const entry = p.contracts[key];
        const fromRun = createFromRun(run, CONTRACTS[key], entry.address, lookup);
        if (!liveCode(entry.address, opts)) fail(5, `no code at ${key} ${entry.address} yet - re-run this script later`);
        entry.deployed = true;
        console.log(`${key} ${entry.address}: ${fromRun ? 'success receipt + ' : ''}live code confirmed`);
    }
    const n = requireCallsSucceeded(run, lookup);
    if (run) console.log(`${n} CALL(s) in run-latest: all success`);

    p.deploymentStatus = 'completed';
    fs.writeFileSync(opts.progress, JSON.stringify(p, null, 2) + '\n', 'utf8');
    console.log(`progress marked completed (stage: ${p.stage})`);
}

if (require.main === module) main();

module.exports = { createFromRun, loadRunLatest, requireCallsSucceeded, requireCreatesRecorded, CONTRACTS };
