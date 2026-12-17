#!/usr/bin/env node
/**
 * patch-mainnet-addresses-btc-batch-multipool.js  (phStaging2:151, epic btc-batch-multipool; modelled on
 * patch-mainnet-addresses-step-lock.js)
 *
 * Post-broadcast patcher for the mainnet btc-batch-multipool cutover (script/DeployMainnetBtcBatchMultipool.s.sol).
 * CHAINED in `btc-batch-multipool:broadcast` after the forge run and scripts/confirm-btc-batch-multipool-progress.js,
 * before `npm run btc-batch-multipool:verify`. Can be re-run by hand with the same gates.
 *
 * SOURCE OF THE ADDRESSES
 *   server/deployments/progress.btc-batch-multipool.1.json, which must be `completed` (the confirm step),
 *   cross-checked against the CREATE receipts in broadcast/DeployMainnetBtcBatchMultipool.s.sol/1/run-latest.json
 *   when that file holds them (same address = fine; any other = refuse). A resume-only run-latest is accepted.
 *
 * WHAT IT TOUCHES (by NAME, never by line number)
 *   server/deployments/mainnet-addresses.ts (hand-maintained; NEVER regenerated): FILLS ONLY the two zero placeholders
 *   story 150 added, `MultiPoolerV2` and `WbtcBatchNFTMinter`. The SAME address already present is success
 *   (idempotent); ANY other non-zero value is a COLLIDE and NOTHING is written. `MultiPooler` (the old, retired one)
 *   keeps its key and is left byte-for-byte unchanged; the patcher refuses if it is not the expected address. Adds a
 *   dated header line. Backs the book up first (scripts/backup-mainnet-addresses.js). Re-checks the key-set against
 *   the ContractAddresses interface. Nothing else is written: no PauserV2Registry change (neither contract is on
 *   PauserV2, by the human's decision), no hooks publish.
 *
 * ON-CHAIN GATE (skippable with --skip-chain-check on scratch copies only)
 *   The UI-facing book must not name the contracts before the cutover finished: MultiPoolerV2 owner() == pooler() ==
 *   OWNER and authorised on all three Uniboosts and as an accumulator buyer; the old MultiPooler's pooler() == 0;
 *   WbtcBatchNFTMinter owner() == OWNER, tokenMinter() == NFTMinterV2, dispatcherIndex() == 5, nudgeSize() == 0,
 *   pauser() == 0 and not registered with PauserV2.
 *
 * OPTIONS: --run-latest <path> --progress <path> --addresses <path> --no-backup --skip-chain-check
 *
 * Exit codes:
 *   0 - Success (including the idempotent no-op)
 *   1 - mainnet-addresses.ts missing
 *   2 - progress missing / unparseable / wrong chain / not completed; run-latest failed CREATE
 *   3 - post-patch key-set no longer equals the ContractAddresses interface
 *   4 - address missing/zero/malformed, receipts disagree, key absent, COLLIDE, unexpected MultiPooler value
 *   5 - on-chain gate failed, or RPC_MAINNET unset
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { createFromRun, loadRunLatest, CONTRACTS } = require('./confirm-btc-batch-multipool-progress.js');

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000';
const ROOT = path.join(__dirname, '..');
const DEFAULT_RUN_LATEST = path.join(ROOT, 'broadcast', 'DeployMainnetBtcBatchMultipool.s.sol', '1', 'run-latest.json');
const DEFAULT_PROGRESS_FILE = path.join(ROOT, 'server', 'deployments', 'progress.btc-batch-multipool.1.json');
const DEFAULT_ADDRESSES_FILE = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const INTERFACE_FILE = path.join(ROOT, 'server', 'deployments', 'addresses.ts');

const KEYS = Object.keys(CONTRACTS); // MultiPoolerV2, WbtcBatchNFTMinter
const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
const OLD_MULTI_POOLER = '0xd1E5774159381915f5579dFd68507E2614f67b51';
const UNIBOOSTS = {
    UniboostEYE: '0x9cd4E3EB3B519C925a0000239990E27F9019f3B3',
    UniboostSCX: '0x665919d494b4294C643e4f3FA96EaC729b943585',
    UniboostFLX: '0xBda3314052Ae46b912F22B6202F2c66641eEd183',
};
const ACCUMULATOR = '0xFD40Bf58C125078062d8C16dbe078cddBcDE8cf6';
const NFT_MINTER = '0x39Af088408e815844c567037C157B31d48d2E10F';
const PAUSER_V2 = '0x669Ebfa5309db66683c199Cfe22516DECBe1a154';
const WBTC_INDEX = '5';
const HEADER_MARKER = 'btc-batch-multipool cutover (story 151)';

function fail(code, msg) {
    console.error(`ERROR (${code}): ${msg}`);
    process.exit(code);
}

function parseArgs(argv) {
    const opts = {
        'run-latest': DEFAULT_RUN_LATEST,
        progress: DEFAULT_PROGRESS_FILE,
        addresses: DEFAULT_ADDRESSES_FILE,
        backup: true,
        chainCheck: true,
    };
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (a === '--no-backup') opts.backup = false;
        else if (a === '--skip-chain-check') opts.chainCheck = false;
        else if (['--run-latest', '--progress', '--addresses'].includes(a) && argv[i + 1]) {
            opts[a.slice(2)] = path.resolve(argv[++i]);
        } else fail(4, `Unknown or incomplete argument: ${a}`);
    }
    return opts;
}

function validAddress(a) {
    return typeof a === 'string' && /^0x[0-9a-fA-F]{40}$/.test(a) && a.toLowerCase() !== ZERO_ADDRESS;
}

function checksum(addr) {
    return execFileSync('cast', ['to-check-sum-address', addr], { encoding: 'utf8' }).trim();
}

function loadProgress(file) {
    if (!fs.existsSync(file)) fail(2, `Progress file not found: ${file}`);
    let p;
    try {
        p = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch (e) {
        fail(2, `Progress unparseable: ${e.message}`);
    }
    if (p.chainId !== 1) fail(2, `Progress chainId is ${p.chainId}, expected 1 (mainnet)`);
    if (p.deploymentStatus !== 'completed') {
        fail(2, `deploymentStatus is "${p.deploymentStatus}", expected "completed" (run scripts/confirm-btc-batch-multipool-progress.js)`);
    }
    const out = {};
    for (const k of KEYS) {
        const a = p.contracts && p.contracts[k] && p.contracts[k].address;
        if (!validAddress(a)) fail(4, `progress contracts.${k}.address missing, malformed or zero`);
        out[k] = a;
    }
    return out;
}

function requireOnChain(addrs) {
    const rpc = process.env.RPC_MAINNET || process.env.MAINNET_RPC_URL;
    if (!rpc) fail(5, 'RPC_MAINNET unset - cannot run the on-chain gate (use --skip-chain-check only on scratch copies)');
    const call = (to, sig, ...args) => {
        try {
            return execFileSync('cast', ['call', to, sig, ...args, '--rpc-url', rpc], {
                encoding: 'utf8',
                stdio: ['ignore', 'pipe', 'pipe'],
            })
                .trim()
                .split(/\s/)[0];
        } catch (e) {
            return fail(5, `cast call ${sig} on ${to} failed (no code yet, or RPC error)`);
        }
    };
    const eqAddr = (a, b) => typeof a === 'string' && a.toLowerCase() === b.toLowerCase();
    const v2 = addrs.MultiPoolerV2;
    const bm = addrs.WbtcBatchNFTMinter;

    if (!eqAddr(call(v2, 'owner()(address)'), OWNER)) fail(5, `MultiPoolerV2 owner() is not the Ledger owner ${OWNER}`);
    if (!eqAddr(call(v2, 'pooler()(address)'), OWNER)) fail(5, 'MultiPoolerV2 pooler() is not OWNER - the cutover did not reach step 1');
    for (const [name, ub] of Object.entries(UNIBOOSTS)) {
        const av = call(ub, 'authVersion()(uint256)');
        if (call(ub, 'poolerAuthVersion(address)(uint256)', v2) !== av) fail(5, `${name} does not authorise MultiPoolerV2`);
        if (call(ub, 'poolerAuthVersion(address)(uint256)', OLD_MULTI_POOLER) !== '0') {
            fail(5, `${name} still authorises the old MultiPooler - the cutover did not finish step 2`);
        }
    }
    const accAv = call(ACCUMULATOR, 'authVersion()(uint256)');
    if (call(ACCUMULATOR, 'buyerAuthVersion(address)(uint256)', v2) !== accAv) fail(5, 'accumulator does not authorise MultiPoolerV2');
    if (!eqAddr(call(OLD_MULTI_POOLER, 'pooler()(address)'), ZERO_ADDRESS)) fail(5, 'old MultiPooler pooler() is not 0 - step 4 not done');
    if (!eqAddr(call(bm, 'owner()(address)'), OWNER)) fail(5, `WbtcBatchNFTMinter owner() is not the Ledger owner ${OWNER}`);
    if (!eqAddr(call(bm, 'tokenMinter()(address)'), NFT_MINTER)) fail(5, 'WbtcBatchNFTMinter tokenMinter() is not NFTMinterV2');
    if (call(bm, 'dispatcherIndex()(uint256)') !== WBTC_INDEX) fail(5, 'WbtcBatchNFTMinter dispatcherIndex() is not 5');
    if (call(bm, 'nudgeSize()(uint256)') !== '0') fail(5, 'WbtcBatchNFTMinter nudgeSize() is not 0 (nudge must stay OFF)');
    if (!eqAddr(call(bm, 'pauser()(address)'), ZERO_ADDRESS)) fail(5, 'WbtcBatchNFTMinter pauser() is not 0');
    if (call(PAUSER_V2, 'isRegistered(address)(bool)', bm) !== 'false') fail(5, 'WbtcBatchNFTMinter is registered with PauserV2');
    console.log('  on-chain: MultiPoolerV2 wired (pooler OWNER, 3 Uniboosts, accumulator buyer); old MultiPooler retired');
    console.log('  on-chain: WbtcBatchNFTMinter index 5, nudge off, not on PauserV2, owned by the Ledger owner');
}

// ---------------- address book ----------------

function interfaceKeys() {
    if (!fs.existsSync(INTERFACE_FILE)) fail(3, `Interface file not found: ${INTERFACE_FILE}`);
    const src = fs.readFileSync(INTERFACE_FILE, 'utf8');
    const body = src.slice(src.indexOf('{'), src.lastIndexOf('}'));
    return [...body.matchAll(/^\s*([A-Za-z0-9_]+)\s*:\s*string\s*;/gm)].map((m) => m[1]);
}

function dataKeys(source) {
    const body = source.slice(source.indexOf('mainnetAddresses: ContractAddresses = {'));
    const noBlock = body.replace(/\/\*[\s\S]*?\*\//g, '');
    const noLine = noBlock.replace(/^\s*\/\/.*$/gm, '');
    return [...noLine.matchAll(/^\s*([A-Za-z0-9_]+)\s*:\s*"0x[0-9a-fA-F]{40}"/gm)].map((m) => m[1]);
}

function keyRe(key) {
    return new RegExp(`^(\\s*${key}:\\s*)"(0x[0-9a-fA-F]{40})"(.*)$`, 'm');
}

function patchBook(opts, addrs) {
    if (!fs.existsSync(opts.addresses)) fail(1, `Target file not found: ${opts.addresses}`);
    let source = fs.readFileSync(opts.addresses, 'utf8');
    const keysBefore = dataKeys(source);

    // The old MultiPooler keeps its key and value (retired, not removed).
    const old = source.match(keyRe('MultiPooler'));
    if (!old || old[2].toLowerCase() !== OLD_MULTI_POOLER.toLowerCase()) {
        fail(4, `MultiPooler is not the old MultiPooler ${OLD_MULTI_POOLER} (it must keep it)`);
    }

    // Check every key first: a COLLIDE on one writes nothing at all.
    const plan = [];
    for (const k of KEYS) {
        const m = source.match(keyRe(k));
        if (!m) fail(4, `MISS-DST ${k} key not found in ${path.basename(opts.addresses)}`);
        const cur = m[2].toLowerCase();
        if (cur === addrs[k].toLowerCase()) {
            console.log(`  SAME     ${k} <- ${addrs[k]} (no change)`);
            continue;
        }
        if (cur !== ZERO_ADDRESS) fail(4, `COLLIDE ${k} already=${m[2]}, wanted=${addrs[k]} (FILL only over the ZERO placeholder)`);
        plan.push(k);
    }
    if (plan.length === 0) {
        console.log('  book already patched; no change');
        return false;
    }
    if (opts.backup) execFileSync('node', [path.join(__dirname, 'backup-mainnet-addresses.js')], { stdio: 'inherit' });
    for (const k of plan) {
        source = source.replace(keyRe(k), `$1"${addrs[k]}"$3`);
        console.log(`  FILL     ${k} <- ${addrs[k]}`);
    }
    const today = new Date().toISOString().split('T')[0];
    if (!source.includes(HEADER_MARKER)) {
        source = source.replace(
            /(?=^import \{ ContractAddresses \})/m,
            `// Updated ${today}: ${HEADER_MARKER} — MultiPoolerV2 and WbtcBatchNFTMinter FILLED from ` +
                'progress.btc-batch-multipool.1.json; MultiPooler (old, retired: pooler 0, revoked on every Uniboost) kept.\n'
        );
    }
    const iface = interfaceKeys();
    const data = dataKeys(source);
    if (data.length !== keysBefore.length) fail(3, `key count changed ${keysBefore.length} -> ${data.length}`);
    const missing = iface.filter((k) => !data.includes(k));
    const extra = data.filter((k) => !iface.includes(k));
    console.log(`  key-set: interface=${iface.length}  data=${data.length}`);
    if (missing.length || extra.length) {
        if (missing.length) console.error(`  missing from mainnet-addresses.ts: ${missing.join(', ')}`);
        if (extra.length) console.error(`  not in ContractAddresses:           ${extra.join(', ')}`);
        fail(3, 'key-set drift — mainnet-addresses.ts no longer matches the ContractAddresses interface');
    }
    fs.writeFileSync(opts.addresses, source, 'utf8');
    console.log(`  (written: ${opts.addresses})`);
    return true;
}

function run() {
    const opts = parseArgs(process.argv.slice(2));
    console.log('==========================================================');
    console.log('  patch-mainnet-addresses-btc-batch-multipool (story 151)');
    console.log('==========================================================');
    const raw = loadProgress(opts.progress);
    const addrs = {};
    for (const k of KEYS) addrs[k] = checksum(raw[k]);
    const runLatest = loadRunLatest(opts['run-latest']);
    for (const k of KEYS) {
        const fromRun = createFromRun(runLatest, CONTRACTS[k]);
        if (fromRun && fromRun.toLowerCase() !== addrs[k].toLowerCase()) {
            fail(4, `progress ${k} (${addrs[k]}) != run-latest CREATE (${fromRun}) - investigate before patching`);
        }
    }
    if (opts.chainCheck) requireOnChain(addrs);
    else console.log('  on-chain gate SKIPPED (--skip-chain-check: scratch copies only)');
    patchBook(opts, addrs);
    console.log('  Reminder: the mainnet UI address swap (phlimbo-ui book copy) is MANUAL - see the runbook.');
    console.log('==========================================================');
}

if (require.main === module) run();

module.exports = { KEYS, dataKeys, keyRe };
