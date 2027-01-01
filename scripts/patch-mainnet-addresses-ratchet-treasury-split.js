#!/usr/bin/env node
/**
 * patch-mainnet-addresses-ratchet-treasury-split.js  (phStaging2:157, epic ratchet-treasury-split; modelled on
 * patch-mainnet-addresses-protocol-nft-v2.js)
 *
 * UNUSED since phStaging2:161. The swap below was retired without ever being broadcast: the protocol-nft-v2 cutover now
 * registers the RatchetTreasurySplit at index 11 itself, and patch-mainnet-addresses-protocol-nft-v2.js fills its key.
 * Kept for the record (repo convention), with no npm key and no test. Everything below describes the retired swap.
 *
 * Post-broadcast patcher for the Ratchet V2 treasury-split swap (script/SwapRatchetV2TreasurySplitMainnet.s.sol).
 * CHAINED in `ratchet-treasury-split:broadcast` after the forge run, before `npm run ratchet-treasury-split:verify`.
 * Can be re-run by hand with the same gates.
 *
 * SOURCE OF THE ADDRESS
 *   The RatchetTreasurySplit CREATE in broadcast/SwapRatchetV2TreasurySplitMainnet.s.sol/1/run-latest.json, which must
 *   have a success receipt. A run that adopted an existing splitter (resume, or a later treasury-mode re-run) has no
 *   CREATE: pass the address with --address (it is then cross-checked against any CREATE the run does hold); with
 *   neither, an already-patched book key is re-checked behind the on-chain gate and left as is. A run holding more
 *   than one RatchetTreasurySplit CREATE is refused.
 *
 * WHAT IT TOUCHES (by NAME, never by line number)
 *   server/deployments/mainnet-addresses.ts (hand-maintained; NEVER regenerated): FILLS ONLY the zero placeholder
 *   `RatchetTreasurySplit` story 157 added. The SAME address already present is success (idempotent); ANY other
 *   non-zero value is a COLLIDE and NOTHING is written. `UniboostRatchetV2` (the retired stock Uniboost) must keep a
 *   non-zero value different from the splitter. Adds a dated header line. Backs the book up first
 *   (scripts/backup-mainnet-addresses.js). Re-checks the key-set against the ContractAddresses interface. Nothing else
 *   is written: no hooks publish (UI address swap is manual).
 *
 * ON-CHAIN GATE (skippable with --skip-chain-check on scratch copies only)
 *   The UI-facing book must not name the splitter before the swap finished: NFTMinterV2 configs(11).dispatcher ==
 *   the splitter and dispatcherToIndex(splitter) == 11; splitter owner OWNER, primeToken USDC, recipient the lockable
 *   minter, nudgeStreamer NudgeStreamerV2, treasury != OWNER.
 *
 * OPTIONS: --run-latest <path> --addresses <path> --address <0x..> --no-backup --skip-chain-check
 *
 * Exit codes:
 *   0 - Success (including the idempotent no-op)
 *   1 - mainnet-addresses.ts missing
 *   2 - run-latest missing / unparseable, failed CREATE, or no CREATE and no --address
 *   3 - post-patch key-set no longer equals the ContractAddresses interface
 *   4 - address malformed / zero, CREATE disagrees with --address, key absent, COLLIDE, UniboostRatchetV2 unexpected
 *   5 - on-chain gate failed, or RPC_MAINNET unset
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000';
const ROOT = path.join(__dirname, '..');
const DEFAULT_RUN_LATEST = path.join(ROOT, 'broadcast', 'SwapRatchetV2TreasurySplitMainnet.s.sol', '1', 'run-latest.json');
const DEFAULT_ADDRESSES_FILE = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const INTERFACE_FILE = path.join(ROOT, 'server', 'deployments', 'addresses.ts');

const KEY = 'RatchetTreasurySplit';
const CONTRACT_NAME = 'RatchetTreasurySplit';
const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
const NFT_MINTER = '0x39Af088408e815844c567037C157B31d48d2E10F';
const USDC = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const LOCKABLE_MINTER = '0x67Ea62610B035EdfA767a7d55a99432A48D6E50f';
const NUDGE_STREAMER_V2 = '0xF54fD70F4767d675FB7dBb932132465db23213bc';
const HEADER_MARKER = 'ratchet-treasury-split swap (story 157)';

function fail(code, msg) {
    console.error(`ERROR (${code}): ${msg}`);
    process.exit(code);
}

function parseArgs(argv) {
    const opts = {
        'run-latest': DEFAULT_RUN_LATEST,
        addresses: DEFAULT_ADDRESSES_FILE,
        address: null,
        backup: true,
        chainCheck: true,
    };
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (a === '--no-backup') opts.backup = false;
        else if (a === '--skip-chain-check') opts.chainCheck = false;
        else if (a === '--address' && argv[i + 1]) opts.address = argv[++i];
        else if (['--run-latest', '--addresses'].includes(a) && argv[i + 1]) opts[a.slice(2)] = path.resolve(argv[++i]);
        else fail(4, `Unknown or incomplete argument: ${a}`);
    }
    return opts;
}

function validAddress(a) {
    return typeof a === 'string' && /^0x[0-9a-fA-F]{40}$/.test(a) && a.toLowerCase() !== ZERO_ADDRESS;
}

function okStatus(s) {
    return s === '0x1' || s === 1 || s === '1' || s === true;
}

/** The splitter's CREATE in run-latest (null when the run holds none); refuses a failed or duplicated CREATE. */
function createFromRunLatest(file) {
    if (!fs.existsSync(file)) return { run: null, address: null };
    let run;
    try {
        run = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch (e) {
        fail(2, `run-latest unparseable: ${e.message}`);
    }
    const creates = (run.transactions || []).filter(
        (t) => t.transactionType === 'CREATE' && t.contractName === CONTRACT_NAME && t.contractAddress
    );
    if (creates.length === 0) return { run, address: null };
    if (creates.length > 1) fail(2, `run-latest holds ${creates.length} ${CONTRACT_NAME} CREATEs - investigate by hand`);
    const tx = creates[0];
    const receipt = (run.receipts || []).find((r) => r.transactionHash === tx.hash);
    if (!receipt) fail(2, `no receipt for the ${CONTRACT_NAME} CREATE ${tx.hash} - the broadcast did not land`);
    if (!okStatus(receipt.status)) fail(2, `${CONTRACT_NAME} CREATE ${tx.hash} receipt status ${receipt.status}, not success`);
    return { run, address: tx.contractAddress };
}

function resolveAddress(opts) {
    const { address: created } = createFromRunLatest(opts['run-latest']);
    if (opts.address !== null && !validAddress(opts.address)) fail(4, `--address ${opts.address} is malformed or zero`);
    if (created && opts.address && created.toLowerCase() !== opts.address.toLowerCase()) {
        fail(4, `--address ${opts.address} != the run's ${CONTRACT_NAME} CREATE ${created}`);
    }
    let a = opts.address || created;
    if (!a) {
        // An adopted run (a treasury-mode re-run, or a resume) after the book was already patched: re-check the booked
        // address behind the same gate; the book is then unchanged (SAME).
        const src = fs.existsSync(opts.addresses) ? fs.readFileSync(opts.addresses, 'utf8') : '';
        const m = src.match(keyRe(KEY));
        if (m && m[2].toLowerCase() !== ZERO_ADDRESS) {
            console.log(`  no ${CONTRACT_NAME} CREATE in the run: re-checking the booked ${m[2]}`);
            a = m[2];
        }
    }
    if (!a) fail(2, `no ${CONTRACT_NAME} CREATE in ${opts['run-latest']} and no --address (adopted run? pass --address)`);
    if (!validAddress(a)) fail(4, `${CONTRACT_NAME} address ${a} malformed or zero`);
    return a;
}

function checksum(addr) {
    return execFileSync('cast', ['to-check-sum-address', addr], { encoding: 'utf8' }).trim();
}

function requireOnChain(splitter) {
    const rpc = process.env.RPC_MAINNET || process.env.MAINNET_RPC_URL;
    if (!rpc) fail(5, 'RPC_MAINNET unset - cannot run the on-chain gate (use --skip-chain-check only on scratch copies)');
    const callLines = (to, sig, ...args) => {
        try {
            return execFileSync('cast', ['call', to, sig, ...args, '--rpc-url', rpc], {
                encoding: 'utf8',
                stdio: ['ignore', 'pipe', 'pipe'],
            })
                .trim()
                .split('\n')
                .map((l) => l.trim().split(/\s/)[0]);
        } catch (e) {
            return fail(5, `cast call ${sig} on ${to} failed (no code yet, or RPC error)`);
        }
    };
    const call = (to, sig, ...args) => callLines(to, sig, ...args)[0];
    const eq = (a, b) => typeof a === 'string' && a.toLowerCase() === b.toLowerCase();

    const cfg = callLines(NFT_MINTER, 'configs(uint256)(address,uint256,uint256,bool)', '11');
    if (!eq(cfg[0], splitter)) fail(5, `NFTMinterV2 configs(11).dispatcher is ${cfg[0]}, not ${splitter} - the swap did not reach step 5`);
    if (call(NFT_MINTER, 'dispatcherToIndex(address)(uint256)', splitter) !== '11') fail(5, 'splitter dispatcherToIndex != 11');
    if (!eq(call(splitter, 'owner()(address)'), OWNER)) fail(5, `splitter owner() is not the Ledger owner ${OWNER}`);
    if (!eq(call(splitter, 'primeToken()(address)'), USDC)) fail(5, 'splitter primeToken() is not USDC');
    if (!eq(call(splitter, 'recipient()(address)'), LOCKABLE_MINTER)) fail(5, 'splitter recipient() is not the lockable minter');
    if (!eq(call(splitter, 'nudgeStreamer()(address)'), NUDGE_STREAMER_V2)) fail(5, 'splitter nudgeStreamer() is not NudgeStreamerV2');
    if (eq(call(splitter, 'treasury()(address)'), OWNER)) fail(5, 'splitter treasury() is the Ledger owner - never');
    console.log('  on-chain: index 11 is the RatchetTreasurySplit, owned by the Ledger owner, wired to the lockable stream');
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

function patchBook(opts, splitter) {
    if (!fs.existsSync(opts.addresses)) fail(1, `Target file not found: ${opts.addresses}`);
    let source = fs.readFileSync(opts.addresses, 'utf8');
    const keysBefore = dataKeys(source);

    const old = source.match(keyRe('UniboostRatchetV2'));
    if (!old || old[2].toLowerCase() === ZERO_ADDRESS) {
        fail(4, 'UniboostRatchetV2 is missing or zero - run the protocol-nft-v2 patcher first (the swap needs its cutover)');
    }
    if (old[2].toLowerCase() === splitter.toLowerCase()) fail(4, 'UniboostRatchetV2 names the splitter - it must keep the retired stock Uniboost');

    const m = source.match(keyRe(KEY));
    if (!m) fail(4, `MISS-DST ${KEY} key not found in ${path.basename(opts.addresses)}`);
    const cur = m[2].toLowerCase();
    if (cur === splitter.toLowerCase()) {
        console.log(`  SAME     ${KEY} <- ${splitter} (no change)`);
        console.log('  book already patched; no change');
        return false;
    }
    if (cur !== ZERO_ADDRESS) fail(4, `COLLIDE ${KEY} already=${m[2]}, wanted=${splitter} (FILL only over the ZERO placeholder)`);

    if (opts.backup) execFileSync('node', [path.join(__dirname, 'backup-mainnet-addresses.js')], { stdio: 'inherit' });
    source = source.replace(keyRe(KEY), `$1"${splitter}"$3`);
    console.log(`  FILL     ${KEY} <- ${splitter}`);
    const today = new Date().toISOString().split('T')[0];
    if (!source.includes(HEADER_MARKER)) {
        source = source.replace(
            /(?=^import \{ ContractAddresses \})/m,
            `// Updated ${today}: ${HEADER_MARKER} — RatchetTreasurySplit FILLED (NFTMinterV2 index 11); ` +
                'UniboostRatchetV2 kept as the retired stock Uniboost.\n'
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
    console.log('  patch-mainnet-addresses-ratchet-treasury-split (story 157)');
    console.log('==========================================================');
    const splitter = checksum(resolveAddress(opts));
    if (opts.chainCheck) requireOnChain(splitter);
    else console.log('  on-chain gate SKIPPED (--skip-chain-check: scratch copies only)');
    patchBook(opts, splitter);
    console.log('  Reminder: the mainnet UI address swap (phlimbo-ui book copy) is MANUAL - see the runbook.');
    console.log('==========================================================');
}

if (require.main === module) run();

module.exports = { KEY, dataKeys, keyRe };
