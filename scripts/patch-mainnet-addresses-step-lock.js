#!/usr/bin/env node
/**
 * patch-mainnet-addresses-step-lock.js  (phStaging2:142, sprint step-lock; modelled on
 * patch-mainnet-addresses-nudge-discount.js)
 *
 * Post-broadcast patcher for the mainnet step-lock cutover (script/DeployMainnetStepLock.s.sol). CHAINED in
 * `step-lock:broadcast` after the forge run and scripts/confirm-step-lock-progress.js, before
 * `npm run pauser-v2-verify` and `npm run step-lock:verify`. Can be re-run by hand with the same gates.
 *
 * SOURCE OF THE ADDRESSES
 *   server/deployments/progress.step-lock.1.json, which must be `completed` (the confirm step), cross-checked against
 *   the CREATE receipts in broadcast/DeployMainnetStepLock.s.sol/1/run-latest.json when that file holds them (same
 *   address = fine; any other = refuse). A resume-only run-latest (no CREATE) is accepted.
 *
 * WHAT IT TOUCHES (by NAME, never by line number)
 *   (a) server/deployments/mainnet-addresses.ts (hand-maintained; never regenerated): FILL ONLY the zero placeholders
 *       phStaging2:141 added for NudgeStreamerV2, NudgeDiscountLockableBatchMinter, StepLockGate and
 *       UsdcToWbtcAccumulator. The SAME address already present is success (idempotent); ANY other non-zero value is
 *       a COLLIDE and NOTHING is written. `NudgeDiscountBatchMinter` (the old minter 0xD412, still drained through
 *       nudge-discount:buy-and-burn) and `GatherWBTC` (retired, D5) are left byte-for-byte unchanged, and the patcher
 *       refuses if they are not the expected addresses. Adds a dated header line (with minRestart). Backs the book up
 *       first. Re-checks the key-set against the ContractAddresses interface.
 *   (b) script/helpers/PauserV2Registry.sol (append only, idempotent):
 *         - StepLockGate and the lockable minter to `postMigrationAdditions()`,
 *         - the old minter 0xD412 to `postMigrationRemovals()`;
 *       `postMigrationReadditions()` (0x0683, story 140) is left byte-for-byte as it is (asserted).
 *
 * ON-CHAIN GATE (skippable with --skip-chain-check on scratch copies only)
 *   The UI-facing book must not name the contracts before the cutover switched the lock on: `gate.enabled() == true`,
 *   the lockable and the gate registered with PauserV2, and NudgeStreamerV2 / the lockable / the gate / the
 *   accumulator all owned by the Ledger owner. `NudgeStreamerV2.minRestart(USDC)` is read and recorded (must be 1e6).
 *
 * OPTIONS: --run-latest <path> --progress <path> --addresses <path> --registry <path> --no-backup --skip-chain-check
 *
 * Exit codes:
 *   0 - Success (including the idempotent no-op)
 *   1 - mainnet-addresses.ts or PauserV2Registry.sol missing
 *   2 - progress missing / unparseable / wrong chain / not completed; run-latest failed CREATE
 *   3 - post-patch key-set no longer equals the ContractAddresses interface
 *   4 - address missing/zero/malformed, receipts disagree, key absent, COLLIDE, unexpected old/GatherWBTC value,
 *       or a registry function could not be parsed
 *   5 - on-chain gate failed, or RPC_MAINNET unset
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { createFromRun, loadRunLatest, CONTRACTS } = require('./confirm-step-lock-progress.js');

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000';
const ROOT = path.join(__dirname, '..');
const DEFAULT_RUN_LATEST = path.join(ROOT, 'broadcast', 'DeployMainnetStepLock.s.sol', '1', 'run-latest.json');
const DEFAULT_PROGRESS_FILE = path.join(ROOT, 'server', 'deployments', 'progress.step-lock.1.json');
const DEFAULT_ADDRESSES_FILE = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const DEFAULT_REGISTRY_FILE = path.join(ROOT, 'script', 'helpers', 'PauserV2Registry.sol');
const INTERFACE_FILE = path.join(ROOT, 'server', 'deployments', 'addresses.ts');

const KEYS = Object.keys(CONTRACTS); // NudgeStreamerV2, NudgeDiscountLockableBatchMinter, StepLockGate, UsdcToWbtcAccumulator
const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
const OLD_ND_MINTER = '0xD41235bC400BAEDD23aA416Db1F62c944981C42a';
const GATHER_WBTC = '0xfd3775f2ccfb94b532b34b2b683e210ba4449880';
const PAUSER_V2 = '0x669Ebfa5309db66683c199Cfe22516DECBe1a154';
const USDC = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const MIN_RESTART_USDC = '1000000';
const HEADER_MARKER = 'step-lock cutover (story 142)';

function fail(code, msg) {
    console.error(`ERROR (${code}): ${msg}`);
    process.exit(code);
}

function parseArgs(argv) {
    const opts = {
        'run-latest': DEFAULT_RUN_LATEST,
        progress: DEFAULT_PROGRESS_FILE,
        addresses: DEFAULT_ADDRESSES_FILE,
        registry: DEFAULT_REGISTRY_FILE,
        backup: true,
        chainCheck: true,
    };
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (a === '--no-backup') opts.backup = false;
        else if (a === '--skip-chain-check') opts.chainCheck = false;
        else if (['--run-latest', '--progress', '--addresses', '--registry'].includes(a) && argv[i + 1]) {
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
        fail(2, `deploymentStatus is "${p.deploymentStatus}", expected "completed" (run scripts/confirm-step-lock-progress.js)`);
    }
    const out = {};
    for (const k of KEYS) {
        const a = p.contracts && p.contracts[k] && p.contracts[k].address;
        if (!validAddress(a)) fail(4, `progress contracts.${k}.address missing, malformed or zero`);
        out[k] = a;
    }
    return { addrs: out, progress: p };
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
    if (call(addrs.StepLockGate, 'enabled()(bool)') !== 'true') {
        fail(5, `StepLockGate ${addrs.StepLockGate} is not enabled - the cutover has not reached step 10 (re-run the broadcast)`);
    }
    for (const k of ['NudgeDiscountLockableBatchMinter', 'StepLockGate']) {
        if (call(PAUSER_V2, 'isRegistered(address)(bool)', addrs[k]) !== 'true') fail(5, `${k} is not registered with PauserV2`);
    }
    for (const k of KEYS) {
        const o = call(addrs[k], 'owner()(address)');
        if (o.toLowerCase() !== OWNER.toLowerCase()) fail(5, `${k} owner() is ${o}, expected the Ledger owner ${OWNER}`);
    }
    const mr = call(addrs.NudgeStreamerV2, 'minRestart(address)(uint256)', USDC);
    if (mr !== MIN_RESTART_USDC) fail(5, `NudgeStreamerV2.minRestart(USDC) is ${mr}, expected ${MIN_RESTART_USDC}`);
    console.log('  on-chain: gate enabled; lockable + gate on PauserV2; all four owned by the Ledger owner');
    console.log(`  on-chain: NudgeStreamerV2.minRestart(USDC) = ${mr}`);
    return mr;
}

// ---------------- (a) address book ----------------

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

function patchBook(opts, addrs, minRestart) {
    if (!fs.existsSync(opts.addresses)) fail(1, `Target file not found: ${opts.addresses}`);
    let source = fs.readFileSync(opts.addresses, 'utf8');
    const keysBefore = dataKeys(source);

    // The keys that must NOT change (D5).
    const old = source.match(keyRe('NudgeDiscountBatchMinter'));
    if (!old || old[2].toLowerCase() !== OLD_ND_MINTER.toLowerCase()) {
        fail(4, `NudgeDiscountBatchMinter is not the old minter ${OLD_ND_MINTER} (D5: it must keep it)`);
    }
    const gw = source.match(keyRe('GatherWBTC'));
    if (!gw || gw[2].toLowerCase() !== GATHER_WBTC) fail(4, `GatherWBTC is not ${GATHER_WBTC} (D5: key kept, unchanged)`);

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
        return;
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
            `// Updated ${today}: ${HEADER_MARKER} — NudgeStreamerV2 (minRestart(USDC)=${minRestart}), ` +
                'NudgeDiscountLockableBatchMinter, StepLockGate, UsdcToWbtcAccumulator FILLED from progress.step-lock.1.json; ' +
                'NudgeDiscountBatchMinter (old, frozen + retired) and GatherWBTC (retired) kept.\n'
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
}

// ---------------- (b) PauserV2Registry ----------------

function fnRegex(name) {
    return new RegExp(
        `(function ${name}\\(\\) public view virtual returns \\(address\\[\\] memory a\\) \\{\\n)([\\s\\S]*?)(\\n[ \\t]*\\})`
    );
}

function appendToRegistryFn(source, name, addr, comment) {
    const re = fnRegex(name);
    const m = source.match(re);
    if (!m) fail(4, `could not find ${name}() in the registry`);
    const body = m[2];
    const sizeMatch = body.match(/a = new address\[\]\((\d+)\);/);
    if (!sizeMatch) fail(4, `${name}(): no \`a = new address[](N);\` line`);
    const entryLines = body.split('\n').filter((l) => /^\s*a\[\d+\] = 0x[0-9a-fA-F]{40};/.test(l));
    const entries = entryLines.map((l) => l.match(/a\[(\d+)\] = (0x[0-9a-fA-F]{40});/));
    if (Number(sizeMatch[1]) !== entries.length) fail(4, `${name}(): declared size ${sizeMatch[1]} != ${entries.length} entries`);
    entries.forEach((e, i) => {
        if (Number(e[1]) !== i) fail(4, `${name}(): entry indices are not 0..${entries.length - 1}`);
    });
    if (entries.some((e) => e[2].toLowerCase() === addr.toLowerCase())) {
        console.log(`  SAME     PauserV2Registry.${name}() already lists ${addr}`);
        return source;
    }
    const indent = (body.match(/^([ \t]*)a = new address/m) || [null, '        '])[1];
    const n = entries.length;
    const newBody = [`${indent}a = new address[](${n + 1});`, ...entryLines, `${indent}a[${n}] = ${checksum(addr)}; // ${comment}`].join('\n');
    console.log(`  APPEND   PauserV2Registry.${name}()[${n}] <- ${addr}`);
    return source.replace(re, `$1${newBody}$3`);
}

function patchRegistry(opts, addrs) {
    if (!fs.existsSync(opts.registry)) fail(1, `Registry not found: ${opts.registry}`);
    const before = fs.readFileSync(opts.registry, 'utf8');
    const readdBefore = (before.match(fnRegex('postMigrationReadditions')) || [])[0];
    if (!readdBefore) fail(4, 'could not find postMigrationReadditions() in the registry');
    let out = appendToRegistryFn(before, 'postMigrationAdditions', addrs.StepLockGate, 'StepLockGate (story 142)');
    out = appendToRegistryFn(
        out,
        'postMigrationAdditions',
        addrs.NudgeDiscountLockableBatchMinter,
        'BatchNFTMinterNudgeDiscountLockable (story 142)'
    );
    out = appendToRegistryFn(out, 'postMigrationRemovals', OLD_ND_MINTER, 'BatchNFTMinterNudgeDiscount, retired (story 142)');
    const readdAfter = (out.match(fnRegex('postMigrationReadditions')) || [])[0];
    if (readdAfter !== readdBefore) fail(4, 'postMigrationReadditions() changed - refusing (it must stay byte-for-byte)');
    if (out !== before) {
        fs.writeFileSync(opts.registry, out, 'utf8');
        console.log(`  (written: ${opts.registry})`);
    }
}

function run() {
    const opts = parseArgs(process.argv.slice(2));
    console.log('==========================================================');
    console.log('  patch-mainnet-addresses-step-lock (story 142)');
    console.log('==========================================================');
    const { addrs: raw } = loadProgress(opts.progress);
    const addrs = {};
    for (const k of KEYS) addrs[k] = checksum(raw[k]);
    const runLatest = loadRunLatest(opts['run-latest']);
    for (const k of KEYS) {
        const fromRun = createFromRun(runLatest, CONTRACTS[k]);
        if (fromRun && fromRun.toLowerCase() !== addrs[k].toLowerCase()) {
            fail(4, `progress ${k} (${addrs[k]}) != run-latest CREATE (${fromRun}) - investigate before patching`);
        }
    }
    const minRestart = opts.chainCheck ? requireOnChain(addrs) : `${MIN_RESTART_USDC} (not read: --skip-chain-check)`;
    patchBook(opts, addrs, opts.chainCheck ? minRestart : MIN_RESTART_USDC);
    patchRegistry(opts, addrs);
    console.log(`  summary: minRestart(USDC) = ${minRestart}`);
    console.log('==========================================================');
}

if (require.main === module) run();

module.exports = { KEYS };
