#!/usr/bin/env node
/**
 * patch-mainnet-addresses-protocol-nft-v2.js  (phStaging2:156, epic protocol-nft-v2; modelled on
 * patch-mainnet-addresses-btc-batch-multipool.js)
 *
 * Post-broadcast patcher for the mainnet protocol-nft-v2 cutover (script/DeployMainnetProtocolNftV2.s.sol).
 * CHAINED in `protocol-nft-v2:broadcast` after the forge run and scripts/confirm-protocol-nft-v2-progress.js, before
 * `npm run protocol-nft-v2:verify`. Can be re-run by hand with the same gates.
 *
 * SOURCE OF THE ADDRESSES
 *   server/deployments/progress.protocol-nft-v2.1.json, which must be `completed` (the confirm step), cross-checked
 *   against the CREATE receipts in broadcast/DeployMainnetProtocolNftV2.s.sol/1/run-latest.json when that file holds
 *   them (same address and contractName = fine; anything else = refuse). A resume-only run-latest is accepted. A CREATE
 *   whose receipt is missing from that file is looked up on chain, as in the confirmer (scripts/receipt-lookup.js).
 *
 * WHAT IT TOUCHES (by NAME, never by line number)
 *   server/deployments/mainnet-addresses.ts (hand-maintained; NEVER regenerated): FILLS ONLY the five zero
 *   placeholders UniboostEYEV2, UniboostSCXV2, UniboostFLXV2, RatchetTreasurySplit (Ratchet V2's dispatcher at index
 *   11, story 161) and RatchetV2BatchNFTMinter. UniboostRatchetV2 STAYS ZERO: that stock Uniboost is never deployed on
 *   mainnet, and the patcher refuses if the key holds anything else. The SAME address already present is success (idempotent); ANY other non-zero value is a
 *   COLLIDE and NOTHING is written. The V1 keys (UniboostEYE/SCX/FLX, NudgeRatchet, RatchetBatchNFTMinter) and the
 *   repointed Eye/Scx/FlxBatchNFTMinter keep their values byte-for-byte; the patcher refuses if any is not the
 *   expected address. The new MintPageView has no book key (ViewRouter resolves it) and is not written. Adds a dated
 *   header line. Backs the book up first (scripts/backup-mainnet-addresses.js). Re-checks the key-set against the
 *   ContractAddresses interface. Nothing else is written: no PauserV2Registry change, no hooks publish.
 *
 * ON-CHAIN GATE (skippable with --skip-chain-check on scratch copies only)
 *   The UI-facing book must not name the contracts before the cutover finished: each V2 Uniboost owned by OWNER,
 *   recipient the lockable minter, streamer NudgeStreamerV2, donationSplit 50, MultiPoolerV2 authorised, registered at
 *   8/9/10 on NFTMinterV2; the RatchetTreasurySplit owned by OWNER, same recipient and streamer, primeToken USDC,
 *   nudgeSplit 60, treasury the Phoenix Treasury Safe, registered at 11; StepLockGate accepts 8..11;
 *   RatchetV2BatchNFTMinter owner OWNER, tokenMinter NFTMinterV2, index 11, nudge 0, pauser 0, not on PauserV2;
 *   V1 indices 1/2/3 disabled (the last step ran).
 *
 * OPTIONS: --run-latest <path> --progress <path> --addresses <path> --no-backup --skip-chain-check
 *
 * Exit codes:
 *   0 - Success (including the idempotent no-op)
 *   1 - mainnet-addresses.ts missing
 *   2 - progress missing / unparseable / wrong chain / not completed; run-latest CREATE failed, or has no receipt in the
 *       file nor on chain
 *   3 - post-patch key-set no longer equals the ContractAddresses interface
 *   4 - address missing/zero/malformed, receipts disagree, key absent, COLLIDE, unexpected V1 key value
 *   5 - on-chain gate failed, or RPC_MAINNET unset
 *   6 - a CREATE receipt is missing from run-latest.json and could not be looked up (RPC unset, unreachable, or an unusable
 *       answer)
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { createFromRun, loadRunLatest, CONTRACTS } = require('./confirm-protocol-nft-v2-progress.js');

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000';
const ROOT = path.join(__dirname, '..');
const DEFAULT_RUN_LATEST = path.join(ROOT, 'broadcast', 'DeployMainnetProtocolNftV2.s.sol', '1', 'run-latest.json');
const DEFAULT_PROGRESS_FILE = path.join(ROOT, 'server', 'deployments', 'progress.protocol-nft-v2.1.json');
const DEFAULT_ADDRESSES_FILE = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const INTERFACE_FILE = path.join(ROOT, 'server', 'deployments', 'addresses.ts');

/** The book keys this patcher fills (the MintPageView progress entry has no book key). */
const KEYS = ['UniboostEYEV2', 'UniboostSCXV2', 'UniboostFLXV2', 'RatchetTreasurySplit', 'RatchetV2BatchNFTMinter'];
const UNIBOOST_INDEX = { UniboostEYEV2: '8', UniboostSCXV2: '9', UniboostFLXV2: '10' };
const UNIBOOST_SPLIT = '50';
const SPLITTER = 'RatchetTreasurySplit';
const SPLITTER_INDEX = '11';
/** Percent of each Ratchet V2 mint to the nudge pot; must equal RATCHET_V2_NUDGE_SPLIT in the cutover script. */
const NUDGE_SPLIT = '60';

const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
/** The Phoenix Treasury Safe; must equal TREASURY_SAFE in the cutover script. */
const TREASURY_SAFE = '0xB6B021c0df82Fb07E33bc58E2f844B04D1cB478D';
const USDC = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const NFT_MINTER = '0x39Af088408e815844c567037C157B31d48d2E10F';
const LOCKABLE_MINTER = '0x67Ea62610B035EdfA767a7d55a99432A48D6E50f';
const NUDGE_STREAMER_V2 = '0xF54fD70F4767d675FB7dBb932132465db23213bc';
const MULTI_POOLER_V2 = '0x6a9E95F8ceA268584a3571BAA98241323DE38fbE';
const STEP_LOCK_GATE = '0x469D20a316bE3Ff01EE01b590211392B07fd98fB';
const PAUSER_V2 = '0x669Ebfa5309db66683c199Cfe22516DECBe1a154';
/** Keys that must keep these values byte-for-byte (case-insensitive compare). */
const KEPT = {
    UniboostEYE: '0x9cd4E3EB3B519C925a0000239990E27F9019f3B3',
    UniboostSCX: '0x665919d494b4294C643e4f3FA96EaC729b943585',
    UniboostFLX: '0xBda3314052Ae46b912F22B6202F2c66641eEd183',
    NudgeRatchet: '0x7E3fB41FD3E99312FBa8bfc71E79e635d526AA40',
    RatchetBatchNFTMinter: '0x81896f48a95abea255cd38a3010e985b6051a1c7',
    EyeBatchNFTMinter: '0xbbe6c8d4b31e1507376b7c34b4a82c48158f2811',
    ScxBatchNFTMinter: '0x2a1a8fd7ba06a6d1b91385a3c56d2f2cd261e4d4',
    FlxBatchNFTMinter: '0x4695fd1067fb402dcd4551d5c87b84021bed0629',
    UniboostRatchetV2: ZERO_ADDRESS, // never deployed on mainnet (local and Sepolia only)
};
const HEADER_MARKER = 'protocol-nft-v2 cutover (story 156)';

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
        fail(2, `deploymentStatus is "${p.deploymentStatus}", expected "completed" (run scripts/confirm-protocol-nft-v2-progress.js)`);
    }
    const out = {};
    for (const k of KEYS) {
        const a = p.contracts && p.contracts[k] && p.contracts[k].address;
        if (!validAddress(a)) fail(4, `progress contracts.${k}.address missing, malformed or zero`);
        out[k] = a;
    }
    const lower = KEYS.map((k) => out[k].toLowerCase());
    if (new Set(lower).size !== lower.length) fail(4, 'progress records the same address under two keys');
    return out;
}

function rpcUrl() {
    return process.env.RPC_MAINNET || process.env.MAINNET_RPC_URL;
}

function requireOnChain(addrs) {
    const rpc = rpcUrl();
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
    const callLine = (to, sig, line, ...args) => {
        try {
            const out = execFileSync('cast', ['call', to, sig, ...args, '--rpc-url', rpc], {
                encoding: 'utf8',
                stdio: ['ignore', 'pipe', 'pipe'],
            })
                .trim()
                .split('\n');
            return (out[line] || '').trim().split(/\s/)[0];
        } catch (e) {
            return fail(5, `cast call ${sig} on ${to} failed (no code yet, or RPC error)`);
        }
    };
    const eqAddr = (a, b) => typeof a === 'string' && a.toLowerCase() === b.toLowerCase();

    // What every dispatcher of this cutover shares.
    const requireDispatcher = (k, index) => {
        const u = addrs[k];
        if (!eqAddr(call(u, 'owner()(address)'), OWNER)) fail(5, `${k} owner() is not the Ledger owner ${OWNER}`);
        if (!eqAddr(call(u, 'recipient()(address)'), LOCKABLE_MINTER)) fail(5, `${k} recipient() is not the lockable minter`);
        if (!eqAddr(call(u, 'nudgeStreamer()(address)'), NUDGE_STREAMER_V2)) fail(5, `${k} nudgeStreamer() is not NudgeStreamerV2`);
        if (call(NFT_MINTER, 'dispatcherToIndex(address)(uint256)', u) !== index) {
            fail(5, `${k} is not registered at NFTMinterV2 index ${index} - the cutover did not reach step 4`);
        }
        if (call(STEP_LOCK_GATE, 'acceptedIndex(uint256)(bool)', index) !== 'true') {
            fail(5, `StepLockGate does not accept index ${index} - the cutover did not reach step 5`);
        }
    };
    for (const [k, index] of Object.entries(UNIBOOST_INDEX)) {
        const u = addrs[k];
        requireDispatcher(k, index);
        if (call(u, 'donationSplit()(uint256)') !== UNIBOOST_SPLIT) fail(5, `${k} donationSplit() is not ${UNIBOOST_SPLIT}`);
        const av = call(u, 'authVersion()(uint256)');
        if (call(u, 'poolerAuthVersion(address)(uint256)', MULTI_POOLER_V2) !== av) fail(5, `${k} does not authorise MultiPoolerV2`);
    }
    // The splitter is not a Uniboost: donationSplit / authVersion / poolerAuthVersion would revert on it.
    const splitter = addrs[SPLITTER];
    requireDispatcher(SPLITTER, SPLITTER_INDEX);
    if (!eqAddr(call(splitter, 'primeToken()(address)'), USDC)) fail(5, `${SPLITTER} primeToken() is not USDC`);
    if (!eqAddr(call(splitter, 'treasury()(address)'), TREASURY_SAFE)) fail(5, `${SPLITTER} treasury() is not the Safe ${TREASURY_SAFE}`);
    if (call(splitter, 'nudgeSplit()(uint256)') !== NUDGE_SPLIT) fail(5, `${SPLITTER} nudgeSplit() is not ${NUDGE_SPLIT}`);
    const bm = addrs.RatchetV2BatchNFTMinter;
    if (!eqAddr(call(bm, 'owner()(address)'), OWNER)) fail(5, `RatchetV2BatchNFTMinter owner() is not the Ledger owner ${OWNER}`);
    if (!eqAddr(call(bm, 'tokenMinter()(address)'), NFT_MINTER)) fail(5, 'RatchetV2BatchNFTMinter tokenMinter() is not NFTMinterV2');
    if (call(bm, 'dispatcherIndex()(uint256)') !== '11') fail(5, 'RatchetV2BatchNFTMinter dispatcherIndex() is not 11');
    if (call(bm, 'nudgeSize()(uint256)') !== '0') fail(5, 'RatchetV2BatchNFTMinter nudgeSize() is not 0 (nudge must stay OFF)');
    if (!eqAddr(call(bm, 'pauser()(address)'), ZERO_ADDRESS)) fail(5, 'RatchetV2BatchNFTMinter pauser() is not 0');
    if (call(PAUSER_V2, 'isRegistered(address)(bool)', bm) !== 'false') fail(5, 'RatchetV2BatchNFTMinter is registered with PauserV2');
    for (const i of ['1', '2', '3']) {
        // configs() returns (dispatcher, price, growth, disabled); the stub/real cast prints one value per line.
        if (callLine(NFT_MINTER, 'configs(uint256)(address,uint256,uint256,bool)', 3, i) !== 'true') {
            fail(5, `V1 index ${i} is still mintable - the cutover did not reach step 8`);
        }
    }
    console.log('  on-chain: V2 Uniboosts 8/9/10 + RatchetTreasurySplit 11 (60% pot / 40% treasury Safe) wired, registered and accepted; V1 1/2/3 disabled');
    console.log('  on-chain: RatchetV2BatchNFTMinter index 11, nudge off, not on PauserV2, owned by the Ledger owner');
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

    // V1 keys and the repointed batch minters keep their values.
    for (const [k, want] of Object.entries(KEPT)) {
        const m = source.match(keyRe(k));
        if (!m || m[2].toLowerCase() !== want.toLowerCase()) fail(4, `${k} is not ${want} (it must keep its value)`);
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
            `// Updated ${today}: ${HEADER_MARKER} — UniboostEYEV2, UniboostSCXV2, UniboostFLXV2, RatchetTreasurySplit and ` +
                'RatchetV2BatchNFTMinter FILLED from progress.protocol-nft-v2.1.json; V1 Uniboost keys kept (V1 minting disabled, staking live).\n'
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
    console.log('  patch-mainnet-addresses-protocol-nft-v2 (story 156)');
    console.log('==========================================================');
    const raw = loadProgress(opts.progress);
    const addrs = {};
    for (const k of KEYS) addrs[k] = checksum(raw[k]);
    const runLatest = loadRunLatest(opts['run-latest']);
    const lookup = { rpcUrl: rpcUrl() };
    for (const k of KEYS) createFromRun(runLatest, CONTRACTS[k], addrs[k], lookup); // refuses a failed / mismatched CREATE
    if (opts.chainCheck) requireOnChain(addrs);
    else console.log('  on-chain gate SKIPPED (--skip-chain-check: scratch copies only)');
    patchBook(opts, addrs);
    console.log('  Reminder: the mainnet UI address swap (phlimbo-ui book copy) is MANUAL - see the runbook.');
    console.log('==========================================================');
}

if (require.main === module) run();

module.exports = { KEYS, KEPT, dataKeys, keyRe };
