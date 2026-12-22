// Story 157 - off-chain tests of scripts/patch-mainnet-addresses-ratchet-treasury-split.js.
// Run: node --test test/js/ratchet-treasury-split-patcher.test.js   (npm run test:ratchet-treasury-split-offchain)
//
// No RPC: the RPC env is stripped. Chain reads go to a STUB `cast` on PATH. The real book is only read, never written;
// every patch runs on a scratch copy with --no-backup.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const ROOT = path.join(__dirname, '..', '..');
const PATCH = path.join(ROOT, 'scripts', 'patch-mainnet-addresses-ratchet-treasury-split.js');
const BOOK = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const { KEY, dataKeys, keyRe } = require(PATCH);

const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
const USDC = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const LOCKABLE = '0x67Ea62610B035EdfA767a7d55a99432A48D6E50f';
const STREAMER = '0xF54fD70F4767d675FB7dBb932132465db23213bc';
const ZERO = '0x0000000000000000000000000000000000000000';
const SPLITTER = '0x1111111111111111111111111111111111111157';
const OLD_RATCHET = '0x4444444444444444444444444444444444444156';
const TREASURY = '0x7777777777777777777777777777777777777157';

function scratchDir() {
    return fs.mkdtempSync(path.join(os.tmpdir(), 'story157-'));
}

/** A stub `cast`: the happy post-swap state unless STUB_AT11 / STUB_OWNER / STUB_TREASURY override it. */
function castStub() {
    const dir = scratchDir();
    fs.writeFileSync(
        path.join(dir, 'cast'),
        `#!/bin/sh
case "$1" in
  to-check-sum-address) echo "$2"; exit 0 ;;
  call)
    sig="$3"
    case "$sig" in
      "configs(uint256)(address,uint256,uint256,bool)")
        printf '%s\\n%s\\n%s\\n%s\\n' "\${STUB_AT11:-${SPLITTER}}" 11027061 1 false ;;
      "dispatcherToIndex(address)(uint256)") echo 11 ;;
      "owner()(address)") echo "\${STUB_OWNER:-${OWNER}}" ;;
      "primeToken()(address)") echo "${USDC}" ;;
      "recipient()(address)") echo "${LOCKABLE}" ;;
      "nudgeStreamer()(address)") echo "${STREAMER}" ;;
      "treasury()(address)") echo "\${STUB_TREASURY:-${TREASURY}}" ;;
      *) echo "unexpected $sig" >&2; exit 1 ;;
    esac
    exit 0 ;;
esac
echo "unexpected cast $*" >&2
exit 1
`,
        { mode: 0o755 }
    );
    return dir;
}

function env(extra = {}) {
    const e = { ...process.env };
    delete e.RPC_MAINNET;
    delete e.MAINNET_RPC_URL;
    e.PATH = `${castStub()}:${e.PATH}`;
    return { ...e, ...extra };
}

function runPatch(args, extra = {}) {
    return spawnSync('node', [PATCH, ...args], { encoding: 'utf8', env: env(extra) });
}

/** The book after the protocol-nft-v2 patcher ran (UniboostRatchetV2 filled), RatchetTreasurySplit still zero. */
function scratchBook(oldRatchet = OLD_RATCHET, split = ZERO) {
    const book = path.join(scratchDir(), 'mainnet-addresses.ts');
    let src = fs.readFileSync(BOOK, 'utf8');
    src = src.replace(keyRe('UniboostRatchetV2'), `$1"${oldRatchet}"$3`);
    src = src.replace(keyRe(KEY), `$1"${split}"$3`);
    fs.writeFileSync(book, src);
    return book;
}

function runLatest(creates, statusOf = () => '0x1') {
    const file = path.join(scratchDir(), 'run-latest.json');
    const txs = creates.map((a, i) => ({
        hash: `0xc${i}`,
        transactionType: 'CREATE',
        contractName: 'RatchetTreasurySplit',
        contractAddress: a,
    }));
    txs.push({ hash: '0xd0', transactionType: 'CALL', function: 'replaceDispatcher(uint256,address)' });
    const receipts = txs.map((t) => ({ transactionHash: t.hash, status: statusOf(t) }));
    fs.writeFileSync(file, JSON.stringify({ chain: 1, transactions: txs, receipts }));
    return file;
}

function value(book, key) {
    return fs.readFileSync(book, 'utf8').match(keyRe(key))[2];
}

/** Every splitter a real 157 broadcast created (a later adopting run has no CREATE, so all recorded runs are read). */
function broadcastSplitters() {
    const dir = path.join(ROOT, 'broadcast', 'SwapRatchetV2TreasurySplitMainnet.s.sol', '1');
    if (!fs.existsSync(dir)) return [];
    return fs
        .readdirSync(dir)
        .filter((f) => /^run-.*\.json$/.test(f))
        .flatMap((f) => JSON.parse(fs.readFileSync(path.join(dir, f), 'utf8')).transactions)
        .filter((t) => t.transactionType === 'CREATE' && t.contractName === KEY)
        .map((t) => t.contractAddress.toLowerCase());
}

test('the real book carries the RatchetTreasurySplit key (zero, or the broadcast splitter) and keeps UniboostRatchetV2', () => {
    const src = fs.readFileSync(BOOK, 'utf8');
    assert.ok(dataKeys(src).includes(KEY));
    const booked = src.match(keyRe(KEY))[2].toLowerCase();
    if (booked !== ZERO) assert.ok(broadcastSplitters().includes(booked), 'a filled key is a broadcast splitter');
    assert.ok(dataKeys(src).includes('UniboostRatchetV2'));
});

test('FILL from the run CREATE, behind the on-chain gate (stub cast)', () => {
    const book = scratchBook();
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup'], {
        RPC_MAINNET: 'stub',
    });
    assert.equal(r.status, 0, r.stderr + r.stdout);
    assert.equal(value(book, KEY), SPLITTER);
    assert.equal(value(book, 'UniboostRatchetV2'), OLD_RATCHET, 'the retired stock Uniboost keeps its key');
    assert.match(fs.readFileSync(book, 'utf8'), /ratchet-treasury-split swap \(story 157\)/);
});

test('idempotent: the same address already present is success and writes nothing', () => {
    const book = scratchBook(OLD_RATCHET, SPLITTER);
    const before = fs.readFileSync(book, 'utf8');
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(fs.readFileSync(book, 'utf8'), before);
});

test('COLLIDE: a different non-zero value is refused and nothing is written', () => {
    const other = '0x2222222222222222222222222222222222222157';
    const book = scratchBook(OLD_RATCHET, other);
    const before = fs.readFileSync(book, 'utf8');
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 4);
    assert.match(r.stderr, /COLLIDE/);
    assert.equal(fs.readFileSync(book, 'utf8'), before);
});

test('refuses while UniboostRatchetV2 is still zero (protocol-nft-v2 not patched)', () => {
    const book = scratchBook(ZERO);
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 4);
    assert.match(r.stderr, /UniboostRatchetV2 is missing or zero/);
});

test('a failed CREATE receipt is refused', () => {
    const book = scratchBook();
    const r = runPatch(
        ['--run-latest', runLatest([SPLITTER], () => '0x0'), '--addresses', book, '--no-backup', '--skip-chain-check']
    );
    assert.equal(r.status, 2);
    assert.match(r.stderr, /not success/);
    assert.equal(value(book, KEY), ZERO);
});

test('two CREATEs in one run are refused', () => {
    const book = scratchBook();
    const r = runPatch(
        ['--run-latest', runLatest([SPLITTER, '0x3333333333333333333333333333333333333157']), '--addresses', book,
            '--no-backup', '--skip-chain-check']
    );
    assert.equal(r.status, 2);
});

test('an adopted run (no CREATE) needs --address; with it, it fills', () => {
    const book = scratchBook();
    const noCreate = runLatest([]);
    let r = runPatch(['--run-latest', noCreate, '--addresses', book, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 2);
    r = runPatch(['--run-latest', noCreate, '--addresses', book, '--no-backup', '--address', SPLITTER], {
        RPC_MAINNET: 'stub',
    });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(value(book, KEY), SPLITTER);
});

test('--address disagreeing with the run CREATE is refused', () => {
    const book = scratchBook();
    const r = runPatch(
        ['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup', '--skip-chain-check', '--address',
            '0x3333333333333333333333333333333333333157']
    );
    assert.equal(r.status, 4);
});

test('on-chain gate: index 11 not yet the splitter -> refused, nothing written', () => {
    const book = scratchBook();
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup'], {
        RPC_MAINNET: 'stub',
        STUB_AT11: OLD_RATCHET,
    });
    assert.equal(r.status, 5);
    assert.equal(value(book, KEY), ZERO);
});

test('on-chain gate: a treasury equal to the Ledger owner is refused', () => {
    const book = scratchBook();
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup'], {
        RPC_MAINNET: 'stub',
        STUB_TREASURY: OWNER,
    });
    assert.equal(r.status, 5);
    assert.match(r.stderr, /treasury\(\) is the Ledger owner/);
});

test('on-chain gate needs RPC_MAINNET', () => {
    const book = scratchBook();
    const r = runPatch(['--run-latest', runLatest([SPLITTER]), '--addresses', book, '--no-backup']);
    assert.equal(r.status, 5);
});

test('an adopted run after the book was patched re-checks the booked address and writes nothing', () => {
    const book = scratchBook(OLD_RATCHET, SPLITTER);
    const before = fs.readFileSync(book, 'utf8');
    const r = runPatch(['--run-latest', runLatest([]), '--addresses', book, '--no-backup'], { RPC_MAINNET: 'stub' });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(fs.readFileSync(book, 'utf8'), before);
});
