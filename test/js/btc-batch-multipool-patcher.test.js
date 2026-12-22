// Story 151 - off-chain tests of scripts/confirm-btc-batch-multipool-progress.js and
// scripts/patch-mainnet-addresses-btc-batch-multipool.js.
// Run: node --test test/js/btc-batch-multipool-patcher.test.js   (npm run test:btc-batch-multipool-offchain)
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
const CONFIRM = path.join(ROOT, 'scripts', 'confirm-btc-batch-multipool-progress.js');
const PATCH = path.join(ROOT, 'scripts', 'patch-mainnet-addresses-btc-batch-multipool.js');
const BOOK = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const PROGRESS = path.join(ROOT, 'server', 'deployments', 'progress.btc-batch-multipool.1.json');
const { dataKeys, keyRe } = require(PATCH);
const { dropPatcherHeader, forceBookKeys } = require('./pre-broadcast');

const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
const OLD_MP = '0xd1E5774159381915f5579dFd68507E2614f67b51';
const NFT_MINTER = '0x39Af088408e815844c567037C157B31d48d2E10F';
const ZERO = '0x0000000000000000000000000000000000000000';
const V2 = '0x1111111111111111111111111111111111111151';
const BM = '0x2222222222222222222222222222222222222151';

function scratchDir() {
    return fs.mkdtempSync(path.join(os.tmpdir(), 'story151-'));
}

/**
 * A stub `cast`: `to-check-sum-address` echoes its argument; `code` answers STUB_CODE (default 0x60);
 * `call` answers from the happy end state unless overridden: STUB_V2_POOLER, STUB_OLD_POOLER, STUB_OLD_AUTH,
 * STUB_BM_INDEX, STUB_BM_REGISTERED.
 */
function castStub() {
    const dir = scratchDir();
    fs.writeFileSync(
        path.join(dir, 'cast'),
        `#!/bin/sh
case "$1" in
  to-check-sum-address) echo "$2"; exit 0 ;;
  code) echo "\${STUB_CODE:-0x60}"; exit 0 ;;
  call)
    to="$2"; sig="$3"; arg="$4"
    case "$sig" in
      "owner()(address)") echo "${OWNER}" ;;
      "pooler()(address)")
        if [ "$to" = "${OLD_MP}" ]; then echo "\${STUB_OLD_POOLER:-${ZERO}}"; else echo "\${STUB_V2_POOLER:-${OWNER}}"; fi ;;
      "authVersion()(uint256)") echo 1 ;;
      "poolerAuthVersion(address)(uint256)")
        if [ "$arg" = "${OLD_MP}" ]; then echo "\${STUB_OLD_AUTH:-0}"; else echo 1; fi ;;
      "buyerAuthVersion(address)(uint256)") echo 1 ;;
      "tokenMinter()(address)") echo "${NFT_MINTER}" ;;
      "dispatcherIndex()(uint256)") echo "\${STUB_BM_INDEX:-5}" ;;
      "nudgeSize()(uint256)") echo 0 ;;
      "pauser()(address)") echo "${ZERO}" ;;
      "isRegistered(address)(bool)") echo "\${STUB_BM_REGISTERED:-false}" ;;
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

function env(extra = {}, withStub = true) {
    const e = { ...process.env };
    delete e.RPC_MAINNET;
    delete e.MAINNET_RPC_URL;
    if (withStub) e.PATH = `${castStub()}:${e.PATH}`;
    return { ...e, ...extra };
}

function runNode(script, args, extra = {}) {
    return spawnSync('node', [script, ...args], { encoding: 'utf8', env: env(extra) });
}

function scratchBook() {
    const dir = scratchDir();
    const book = path.join(dir, 'mainnet-addresses.ts');
    // Every patch test starts from the pre-broadcast state (both keys as zero placeholders, no patcher header yet).
    const src = dropPatcherHeader(fs.readFileSync(BOOK, 'utf8'), 'btc-batch-multipool cutover (story 151)');
    fs.writeFileSync(book, forceBookKeys(src, ['MultiPoolerV2', 'WbtcBatchNFTMinter']));
    return book;
}

function writeProgress(status = 'completed', contracts = { MultiPoolerV2: V2, WbtcBatchNFTMinter: BM }) {
    const dir = scratchDir();
    const file = path.join(dir, 'progress.json');
    const c = {};
    for (const [k, a] of Object.entries(contracts)) c[k] = { address: a, createNonce: 7, deployed: false };
    fs.writeFileSync(file, JSON.stringify({ chainId: 1, deploymentStatus: status, stage: 'complete', contracts: c }));
    return file;
}

function writeRunLatest(txs, receipts) {
    const dir = scratchDir();
    const file = path.join(dir, 'run-latest.json');
    fs.writeFileSync(file, JSON.stringify({ chain: 1, transactions: txs, receipts }));
    return file;
}

const NO_RUN = path.join(os.tmpdir(), 'story151-no-run-latest.json');

function bookValue(book, key) {
    const m = fs.readFileSync(book, 'utf8').match(keyRe(key));
    return m && m[2];
}

// ---------------- the real book ----------------

test('real book: both keys are the contracts the completed 151 broadcast recorded and MultiPooler is the old one', () => {
    const progress = JSON.parse(fs.readFileSync(PROGRESS, 'utf8'));
    assert.equal(progress.deploymentStatus, 'completed');
    for (const key of ['MultiPoolerV2', 'WbtcBatchNFTMinter']) {
        const { address, deployed } = progress.contracts[key];
        assert.equal(deployed, true, key);
        assert.notEqual(address, ZERO, key);
        assert.equal(bookValue(BOOK, key).toLowerCase(), address.toLowerCase(), key);
    }
    assert.equal(bookValue(BOOK, 'MultiPooler').toLowerCase(), OLD_MP.toLowerCase());
});

// ---------------- confirmer ----------------

test('confirm: flips pending -> completed on live code and matching CREATE receipts', () => {
    const progress = writeProgress('pending');
    const runLatest = writeRunLatest(
        [
            { hash: '0xa', transactionType: 'CREATE', contractName: 'MultiPoolerV2', contractAddress: V2 },
            { hash: '0xb', transactionType: 'CALL', function: 'setPooler(address)', contractAddress: V2 },
            { hash: '0xc', transactionType: 'CREATE', contractName: 'BatchNFTMinter', contractAddress: BM },
        ],
        [
            { transactionHash: '0xa', status: '0x1' },
            { transactionHash: '0xb', status: '0x1' },
            { transactionHash: '0xc', status: '0x1' },
        ]
    );
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', runLatest, '--code-stub', '1']);
    assert.equal(r.status, 0, r.stderr);
    const p = JSON.parse(fs.readFileSync(progress, 'utf8'));
    assert.equal(p.deploymentStatus, 'completed');
    assert.equal(p.contracts.MultiPoolerV2.deployed, true);
    assert.equal(p.contracts.WbtcBatchNFTMinter.deployed, true);
});

test('confirm: a failed CALL receipt refuses (exit 2)', () => {
    const progress = writeProgress('pending');
    const runLatest = writeRunLatest(
        [
            { hash: '0xa', transactionType: 'CREATE', contractName: 'MultiPoolerV2', contractAddress: V2 },
            { hash: '0xb', transactionType: 'CALL', function: 'setAuthorizedPooler(address,bool)', contractAddress: V2 },
        ],
        [
            { transactionHash: '0xa', status: '0x1' },
            { transactionHash: '0xb', status: '0x0' },
        ]
    );
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', runLatest, '--code-stub', '1']);
    assert.equal(r.status, 2);
    assert.equal(JSON.parse(fs.readFileSync(progress, 'utf8')).deploymentStatus, 'pending');
});

test('confirm: CREATE address disagreeing with progress refuses (exit 4)', () => {
    const progress = writeProgress('pending');
    const runLatest = writeRunLatest(
        [{ hash: '0xa', transactionType: 'CREATE', contractName: 'MultiPoolerV2', contractAddress: BM }],
        [{ transactionHash: '0xa', status: '0x1' }]
    );
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', runLatest, '--code-stub', '1']);
    assert.equal(r.status, 4);
});

test('confirm: no code yet refuses (exit 5)', () => {
    const progress = writeProgress('pending');
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', NO_RUN, '--code-stub', '0']);
    assert.equal(r.status, 5);
});

// ---------------- patcher ----------------

test('patch: fills both zero placeholders, keeps MultiPooler and the key set, adds the header', () => {
    const book = scratchBook();
    const before = fs.readFileSync(book, 'utf8');
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(bookValue(book, 'MultiPoolerV2'), V2);
    assert.equal(bookValue(book, 'WbtcBatchNFTMinter'), BM);
    assert.equal(bookValue(book, 'MultiPooler').toLowerCase(), OLD_MP.toLowerCase());
    const after = fs.readFileSync(book, 'utf8');
    assert.deepEqual(dataKeys(after), dataKeys(before));
    assert.match(after, /btc-batch-multipool cutover \(story 151\)/);
});

test('patch: idempotent - a second run changes nothing', () => {
    const book = scratchBook();
    const progress = writeProgress();
    const args = ['--addresses', book, '--progress', progress, '--run-latest', NO_RUN, '--no-backup', '--skip-chain-check'];
    assert.equal(runNode(PATCH, args).status, 0);
    const once = fs.readFileSync(book, 'utf8');
    const r = runNode(PATCH, args);
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /already patched/);
    assert.equal(fs.readFileSync(book, 'utf8'), once);
});

test('patch: COLLIDE on a non-zero different value writes nothing (exit 4)', () => {
    const book = scratchBook();
    const src = fs.readFileSync(book, 'utf8').replace(keyRe('WbtcBatchNFTMinter'), `$1"0x3333333333333333333333333333333333333333"$3`);
    fs.writeFileSync(book, src);
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 4);
    assert.match(r.stderr, /COLLIDE WbtcBatchNFTMinter/);
    assert.equal(fs.readFileSync(book, 'utf8'), src, 'nothing written, not even MultiPoolerV2');
});

test('patch: refuses a progress file that is not completed (exit 2)', () => {
    const book = scratchBook();
    const before = fs.readFileSync(book, 'utf8');
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress('pending'), '--run-latest', NO_RUN, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 2);
    assert.equal(fs.readFileSync(book, 'utf8'), before);
});

test('patch: refuses when MultiPooler is not the old MultiPooler (exit 4)', () => {
    const book = scratchBook();
    fs.writeFileSync(book, fs.readFileSync(book, 'utf8').replace(keyRe('MultiPooler'), `$1"${V2}"$3`));
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 4);
});

test('patch: refuses when run-latest CREATE disagrees with progress (exit 4)', () => {
    const book = scratchBook();
    const runLatest = writeRunLatest(
        [{ hash: '0xa', transactionType: 'CREATE', contractName: 'BatchNFTMinter', contractAddress: V2 }],
        [{ transactionHash: '0xa', status: '0x1' }]
    );
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', runLatest, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 4);
});

test('patch: on-chain gate passes on the cutover end state (stub cast)', () => {
    const book = scratchBook();
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup'], {
        RPC_MAINNET: 'http://stub.invalid',
    });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(bookValue(book, 'MultiPoolerV2'), V2);
});

for (const [name, extra, re] of [
    ['old MultiPooler still pooler', { STUB_OLD_POOLER: OWNER }, /old MultiPooler pooler\(\) is not 0/],
    ['old still authorised on a Uniboost', { STUB_OLD_AUTH: '1' }, /still authorises the old MultiPooler/],
    ['V2 pooler unset', { STUB_V2_POOLER: ZERO }, /pooler\(\) is not OWNER/],
    ['batch minter wrong index', { STUB_BM_INDEX: '4' }, /dispatcherIndex\(\) is not 5/],
    ['batch minter on PauserV2', { STUB_BM_REGISTERED: 'true' }, /registered with PauserV2/],
]) {
    test(`patch: on-chain gate refuses - ${name} (exit 5, nothing written)`, () => {
        const book = scratchBook();
        const before = fs.readFileSync(book, 'utf8');
        const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup'], {
            RPC_MAINNET: 'http://stub.invalid',
            ...extra,
        });
        assert.equal(r.status, 5);
        assert.match(r.stderr, re);
        assert.equal(fs.readFileSync(book, 'utf8'), before);
    });
}

test('patch: on-chain gate refuses without RPC_MAINNET (exit 5)', () => {
    const book = scratchBook();
    const r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup']);
    assert.equal(r.status, 5);
});
