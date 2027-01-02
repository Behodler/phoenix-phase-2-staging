// Story 156 - off-chain tests of scripts/confirm-protocol-nft-v2-progress.js and
// scripts/patch-mainnet-addresses-protocol-nft-v2.js.
// Run: node --test test/js/protocol-nft-v2-patcher.test.js   (npm run test:protocol-nft-v2-offchain)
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
const CONFIRM = path.join(ROOT, 'scripts', 'confirm-protocol-nft-v2-progress.js');
const PATCH = path.join(ROOT, 'scripts', 'patch-mainnet-addresses-protocol-nft-v2.js');
const BOOK = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const { KEYS, KEPT, dataKeys, keyRe } = require(PATCH);

const OWNER = '0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6';
const NFT_MINTER = '0x39Af088408e815844c567037C157B31d48d2E10F';
const LOCKABLE = '0x67Ea62610B035EdfA767a7d55a99432A48D6E50f';
const STREAMER = '0xF54fD70F4767d675FB7dBb932132465db23213bc';
const USDC = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const TREASURY_SAFE = '0xB6B021c0df82Fb07E33bc58E2f844B04D1cB478D';
const ZERO = '0x0000000000000000000000000000000000000000';

const ADDR = {
    UniboostEYEV2: '0x1111111111111111111111111111111111111156',
    UniboostSCXV2: '0x2222222222222222222222222222222222222156',
    UniboostFLXV2: '0x3333333333333333333333333333333333333156',
    RatchetTreasurySplit: '0x4444444444444444444444444444444444444156',
    RatchetV2BatchNFTMinter: '0x5555555555555555555555555555555555555156',
    MintPageView: '0x6666666666666666666666666666666666666156',
};
const NAME = {
    UniboostEYEV2: 'Uniboost',
    UniboostSCXV2: 'Uniboost',
    UniboostFLXV2: 'Uniboost',
    RatchetTreasurySplit: 'RatchetTreasurySplit',
    RatchetV2BatchNFTMinter: 'BatchNFTMinter',
    MintPageView: 'MintPageView',
};

function scratchDir() {
    return fs.mkdtempSync(path.join(os.tmpdir(), 'story156-'));
}

/**
 * A stub `cast`: `to-check-sum-address` echoes its argument; `code` answers STUB_CODE (default 0x60); `call` answers
 * from the happy end state unless overridden: STUB_NUDGE_SPLIT, STUB_TREASURY, STUB_PRIME (the RatchetTreasurySplit),
 * STUB_V1_DISABLED (configs(1/2/3).disabled), STUB_SCX_INDEX (dispatcherToIndex(SCX V2)), STUB_BM_REGISTERED.
 * `rpc eth_getTransactionReceipt` prints STUB_RECEIPT (default `null`, as the real one does for an unknown hash), or fails
 * and prints the URL with STUB_RPC_DOWN; it appends its arguments to STUB_LOG.
 * A Uniboost-only view on the splitter FAILS, as it would on chain: the patcher must never make that call.
 */
function castStub() {
    const dir = scratchDir();
    fs.writeFileSync(
        path.join(dir, 'cast'),
        `#!/bin/sh
case "$1" in
  to-check-sum-address) echo "$2"; exit 0 ;;
  code) echo "\${STUB_CODE:-0x60}"; exit 0 ;;
  rpc)
    [ -n "$STUB_LOG" ] && echo "$*" >> "$STUB_LOG"
    if [ "$2" != "eth_getTransactionReceipt" ]; then echo "unexpected cast $*" >&2; exit 1; fi
    if [ -z "$ETH_RPC_URL" ]; then echo "no ETH_RPC_URL" >&2; exit 1; fi
    if [ -n "$STUB_RPC_DOWN" ]; then echo "error sending request for url ($ETH_RPC_URL)" >&2; exit 1; fi
    echo "\${STUB_RECEIPT:-null}"; exit 0 ;;
  call)
    to="$2"; sig="$3"; arg="$4"
    case "$sig" in
      "owner()(address)") echo "${OWNER}" ;;
      "recipient()(address)") echo "${LOCKABLE}" ;;
      "nudgeStreamer()(address)") echo "${STREAMER}" ;;
      "donationSplit()(uint256)")
        if [ "$to" = "${ADDR.RatchetTreasurySplit}" ]; then echo "reverted: $sig" >&2; exit 1; fi; echo 50 ;;
      "nudgeSplit()(uint256)") echo "\${STUB_NUDGE_SPLIT:-60}" ;;
      "treasury()(address)") echo "\${STUB_TREASURY:-${TREASURY_SAFE}}" ;;
      "primeToken()(address)") echo "\${STUB_PRIME:-${USDC}}" ;;
      "dispatcherToIndex(address)(uint256)")
        case "$arg" in
          ${ADDR.UniboostEYEV2}) echo 8 ;;
          ${ADDR.UniboostSCXV2}) echo "\${STUB_SCX_INDEX:-9}" ;;
          ${ADDR.UniboostFLXV2}) echo 10 ;;
          ${ADDR.RatchetTreasurySplit}) echo 11 ;;
          *) echo 0 ;;
        esac ;;
      "authVersion()(uint256)")
        if [ "$to" = "${ADDR.RatchetTreasurySplit}" ]; then echo "reverted: $sig" >&2; exit 1; fi; echo 1 ;;
      "poolerAuthVersion(address)(uint256)")
        if [ "$to" = "${ADDR.RatchetTreasurySplit}" ]; then echo "reverted: $sig" >&2; exit 1; fi; echo 1 ;;
      "acceptedIndex(uint256)(bool)") echo true ;;
      "tokenMinter()(address)") echo "${NFT_MINTER}" ;;
      "dispatcherIndex()(uint256)") echo 11 ;;
      "nudgeSize()(uint256)") echo 0 ;;
      "pauser()(address)") echo "${ZERO}" ;;
      "isRegistered(address)(bool)") echo "\${STUB_BM_REGISTERED:-false}" ;;
      "configs(uint256)(address,uint256,uint256,bool)")
        printf '%s\\n%s\\n%s\\n%s\\n' "0x9cd4E3EB3B519C925a0000239990E27F9019f3B3" 11027061 2 "\${STUB_V1_DISABLED:-true}" ;;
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

function runNode(script, args, extra = {}) {
    return spawnSync('node', [script, ...args], { encoding: 'utf8', env: env(extra) });
}

function scratchBook() {
    const dir = scratchDir();
    const book = path.join(dir, 'mainnet-addresses.ts');
    fs.copyFileSync(BOOK, book);
    // Start every patch test from the pre-broadcast state (the five keys as zero placeholders).
    let src = fs.readFileSync(book, 'utf8');
    for (const k of KEYS) src = src.replace(keyRe(k), `$1"${ZERO}"$3`);
    fs.writeFileSync(book, src);
    return book;
}

function writeProgress(status = 'completed', keys = Object.keys(ADDR)) {
    const dir = scratchDir();
    const file = path.join(dir, 'progress.json');
    const c = {};
    keys.forEach((k, i) => (c[k] = { address: ADDR[k], contractName: NAME[k], createNonce: 40 + i, deployed: false }));
    fs.writeFileSync(file, JSON.stringify({ chainId: 1, deploymentStatus: status, stage: 'complete', contracts: c }));
    return file;
}

function writeRunLatest(txs, receipts) {
    const dir = scratchDir();
    const file = path.join(dir, 'run-latest.json');
    fs.writeFileSync(file, JSON.stringify({ chain: 1, transactions: txs, receipts }));
    return file;
}

/** A full run: six CREATEs (three of them `Uniboost`) and two CALLs, all successful unless overridden. */
function fullRun(statusOf = () => '0x1') {
    const txs = [];
    const receipts = [];
    Object.keys(ADDR).forEach((k, i) => {
        txs.push({ hash: `0xc${i}`, transactionType: 'CREATE', contractName: NAME[k], contractAddress: ADDR[k] });
        receipts.push({ transactionHash: `0xc${i}`, status: statusOf(`0xc${i}`) });
    });
    txs.push({ hash: '0xa1', transactionType: 'CALL', function: 'registerDispatcher(address,uint256,uint256)' });
    txs.push({ hash: '0xa2', transactionType: 'CALL', function: 'setDispatcherDisabled(uint256,bool)' });
    receipts.push({ transactionHash: '0xa1', status: statusOf('0xa1') });
    receipts.push({ transactionHash: '0xa2', status: statusOf('0xa2') });
    return writeRunLatest(txs, receipts);
}

const NO_RUN = path.join(os.tmpdir(), 'story156-no-run-latest.json');

function bookValue(book, key) {
    const m = fs.readFileSync(book, 'utf8').match(keyRe(key));
    return m && m[2];
}

// ---------------- the real book ----------------

test('real book: the five keys exist (zero until the human broadcast); V1 and batch-minter keys are as pinned, UniboostRatchetV2 is zero', () => {
    for (const k of KEYS) {
        const v = bookValue(BOOK, k);
        assert.ok(v, `${k} present`);
    }
    for (const [k, want] of Object.entries(KEPT)) assert.equal(bookValue(BOOK, k).toLowerCase(), want.toLowerCase(), k);
    assert.equal(bookValue(BOOK, 'MintPageView'), null, 'no MintPageView book key (ViewRouter resolves it)');
});

// ---------------- confirmer ----------------

test('confirm: flips pending -> completed on live code and matching receipts (three Uniboost CREATEs by address)', () => {
    const progress = writeProgress('pending');
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', fullRun(), '--code-stub', '1']);
    assert.equal(r.status, 0, r.stderr);
    const p = JSON.parse(fs.readFileSync(progress, 'utf8'));
    assert.equal(p.deploymentStatus, 'completed');
    for (const k of Object.keys(ADDR)) assert.equal(p.contracts[k].deployed, true, k);
});

test('confirm: a failed CALL receipt refuses (exit 2)', () => {
    const progress = writeProgress('pending');
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', fullRun((h) => (h === '0xa2' ? '0x0' : '0x1')), '--code-stub', '1']);
    assert.equal(r.status, 2);
    assert.equal(JSON.parse(fs.readFileSync(progress, 'utf8')).deploymentStatus, 'pending');
});

test('confirm: a failed CREATE receipt refuses (exit 2)', () => {
    const progress = writeProgress('pending');
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', fullRun((h) => (h === '0xc3' ? '0x0' : '0x1')), '--code-stub', '1']);
    assert.equal(r.status, 2);
});

test('confirm: a CREATE the progress file does not record refuses (exit 4)', () => {
    const progress = writeProgress('pending', ['UniboostEYEV2', 'UniboostSCXV2']);
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', fullRun(), '--code-stub', '1']);
    assert.equal(r.status, 4);
    assert.match(r.stderr, /not in the progress file/);
});

test('confirm: a contractName mismatch at a recorded address refuses (exit 4)', () => {
    const progress = writeProgress('pending', ['RatchetV2BatchNFTMinter']);
    const run = writeRunLatest(
        [{ hash: '0xc', transactionType: 'CREATE', contractName: 'Uniboost', contractAddress: ADDR.RatchetV2BatchNFTMinter }],
        [{ transactionHash: '0xc', status: '0x1' }]
    );
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', run, '--code-stub', '1']);
    assert.equal(r.status, 4);
});

test('confirm: no live code yet refuses (exit 5); a resume with no run-latest confirms from code alone', () => {
    let progress = writeProgress('pending');
    let r = runNode(CONFIRM, ['--progress', progress, '--run-latest', NO_RUN, '--code-stub', '0']);
    assert.equal(r.status, 5);
    progress = writeProgress('pending');
    r = runNode(CONFIRM, ['--progress', progress, '--run-latest', NO_RUN, '--code-stub', '1']);
    assert.equal(r.status, 0, r.stderr);
});

// ---------------- receipts missing from run-latest.json (story 162, audit pps79l3) ----------------

const SECRET_RPC = 'http://rpc.example/secret-key';

/** The full run with the receipt of `hash` dropped, as when forge stops before saving it. */
function runWithoutReceipt(hash) {
    const file = fullRun();
    const run = JSON.parse(fs.readFileSync(file, 'utf8'));
    run.receipts = run.receipts.filter((r) => r.transactionHash !== hash);
    fs.writeFileSync(file, JSON.stringify(run));
    return file;
}

function receipt(hash, status = '0x1', contractAddress = null) {
    return JSON.stringify({ transactionHash: hash, status, contractAddress });
}

function confirmWithout(hash, extra = {}) {
    const progress = writeProgress('pending');
    const r = runNode(CONFIRM, ['--progress', progress, '--run-latest', runWithoutReceipt(hash), '--code-stub', '1'], {
        RPC_MAINNET: SECRET_RPC,
        ...extra,
    });
    return { ...r, deploymentStatus: JSON.parse(fs.readFileSync(progress, 'utf8')).deploymentStatus };
}

function patchWithout(hash, extra = {}) {
    const run = runWithoutReceipt(hash);
    return runNode(
        PATCH,
        ['--addresses', scratchBook(), '--progress', writeProgress(), '--run-latest', run, '--no-backup', '--skip-chain-check'],
        { MAINNET_RPC_URL: SECRET_RPC, ...extra }
    );
}

test('receipt lookup: a missing CALL receipt found on chain confirms, and prints the manual ledger command', () => {
    const r = confirmWithout('0xa2', { STUB_RECEIPT: receipt('0xa2') });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.deploymentStatus, 'completed');
    assert.match(r.stdout, /0xa2.*from the chain/);
    assert.match(
        r.stdout,
        /npm run ledger:record -- --tx 0xa2 --note "protocol-nft-v2 cutover, receipt missing from run-latest\.json"/
    );
});

test('receipt lookup: a missing CREATE receipt found on chain passes the confirmer and the patcher', () => {
    const found = { STUB_RECEIPT: receipt('0xc3', '0x1', ADDR.RatchetTreasurySplit.toLowerCase()) };
    const c = confirmWithout('0xc3', found);
    assert.equal(c.status, 0, c.stderr);
    assert.equal(c.deploymentStatus, 'completed');
    assert.match(c.stdout, /ledger:record -- --tx 0xc3/);
    const p = patchWithout('0xc3', found);
    assert.equal(p.status, 0, p.stderr);
    assert.match(p.stdout, /0xc3.*from the chain/);
});

test('receipt lookup: a CREATE receipt at another address refuses (exit 4)', () => {
    for (const at of [ADDR.UniboostEYEV2, null]) {
        const found = { STUB_RECEIPT: receipt('0xc3', '0x1', at) };
        const c = confirmWithout('0xc3', found);
        assert.equal(c.status, 4, c.stderr);
        assert.equal(c.deploymentStatus, 'pending');
        assert.equal(patchWithout('0xc3', found).status, 4);
    }
});

test('receipt lookup: a reverted transaction refuses (exit 2)', () => {
    const call = confirmWithout('0xa2', { STUB_RECEIPT: receipt('0xa2', '0x0') });
    assert.equal(call.status, 2);
    assert.equal(call.deploymentStatus, 'pending');
    assert.equal(confirmWithout('0xc3', { STUB_RECEIPT: receipt('0xc3', '0x0') }).status, 2);
    assert.equal(patchWithout('0xc3', { STUB_RECEIPT: receipt('0xc3', '0x0') }).status, 2);
});

test('receipt lookup: no receipt on chain, or no hash in the file, refuses (exit 2) and points to the runbook', () => {
    for (const hash of ['0xa2', '0xc3']) {
        const r = confirmWithout(hash);
        assert.equal(r.status, 2, r.stderr);
        assert.match(r.stderr, /replaced/);
        assert.match(r.stderr, /docs\/runbooks\/protocol-nft-v2-cutover\.md/);
        assert.equal(r.deploymentStatus, 'pending');
    }
    assert.equal(patchWithout('0xc3').status, 2);

    for (const tx of [{ transactionType: 'CALL' }, { transactionType: 'CALL', hash: null }]) {
        // A receipt without a hash must not be taken for it.
        const run = writeRunLatest([tx], [{ status: '0x1' }]);
        const r = runNode(CONFIRM, ['--progress', writeProgress('pending'), '--run-latest', run, '--code-stub', '1'], {
            RPC_MAINNET: SECRET_RPC,
            STUB_RECEIPT: receipt('0xa2'),
        });
        assert.equal(r.status, 2, r.stderr);
    }
});

test('receipt lookup: RPC unset, unreachable or answering nonsense is exit 6, never "did not land"', () => {
    const cases = [
        { RPC_MAINNET: '', MAINNET_RPC_URL: '' },
        { STUB_RPC_DOWN: '1' },
        { STUB_RECEIPT: 'not json' },
        { STUB_RECEIPT: '"a string"' },
        { STUB_RECEIPT: '{}' },
        { STUB_RECEIPT: receipt('0xffff') }, // another transaction's receipt
        { STUB_RECEIPT: receipt('0xc3', '0x7') },
    ];
    for (const extra of cases) {
        for (const r of [confirmWithout('0xc3', extra), patchWithout('0xc3', extra)]) {
            assert.equal(r.status, 6, `${JSON.stringify(extra)}: ${r.stderr}`);
            assert.match(r.stderr, /could not be looked up/);
            assert.doesNotMatch(r.stderr, /did not land/);
        }
        assert.equal(confirmWithout('0xa2', extra).status, 6);
    }
});

test('receipt lookup: the RPC URL is in neither the arguments nor the output, even when the RPC fails', () => {
    for (const extra of [{ STUB_RECEIPT: receipt('0xc3', '0x1', ADDR.RatchetTreasurySplit) }, { STUB_RPC_DOWN: '1' }, {}]) {
        for (const f of [confirmWithout, patchWithout]) {
            const log = path.join(scratchDir(), 'args');
            const r = f('0xc3', { ...extra, STUB_LOG: log });
            assert.equal(fs.readFileSync(log, 'utf8').trim(), 'rpc eth_getTransactionReceipt 0xc3', 'the lookup ran');
            assert.ok(!(r.stdout + r.stderr).includes('secret-key'), 'URL not printed');
        }
    }
});

test('receipt lookup: a receipt in the file is used as is, with no RPC call', () => {
    const log = path.join(scratchDir(), 'args');
    const r = runNode(CONFIRM, ['--progress', writeProgress('pending'), '--run-latest', fullRun(), '--code-stub', '1'], {
        RPC_MAINNET: SECRET_RPC,
        STUB_LOG: log,
    });
    assert.equal(r.status, 0, r.stderr);
    assert.ok(!fs.existsSync(log), 'no lookup');
    assert.doesNotMatch(r.stdout, /ledger:record/);
});

// ---------------- patcher ----------------

function patch(book, progress, extraArgs = [], extraEnv = {}) {
    return runNode(PATCH, ['--addresses', book, '--progress', progress, '--run-latest', NO_RUN, '--no-backup', ...extraArgs], {
        RPC_MAINNET: 'http://stub',
        ...extraEnv,
    });
}

test('patch: FILLS the five zero placeholders only, behind the on-chain gate; key set unchanged; MintPageView not booked', () => {
    const book = scratchBook();
    const before = fs.readFileSync(book, 'utf8');
    const r = patch(book, writeProgress());
    assert.equal(r.status, 0, r.stderr + r.stdout);
    for (const k of KEYS) assert.equal(bookValue(book, k), ADDR[k], k);
    for (const [k, want] of Object.entries(KEPT)) assert.equal(bookValue(book, k).toLowerCase(), want.toLowerCase(), k);
    const after = fs.readFileSync(book, 'utf8');
    assert.deepEqual(dataKeys(after), dataKeys(before));
    assert.match(after, /protocol-nft-v2 cutover \(story 156\)/);
    assert.ok(!after.includes(ADDR.MintPageView), 'MintPageView never written');
    assert.equal(bookValue(book, 'UniboostRatchetV2'), ZERO, 'never deployed on mainnet, stays zero');
});

test('patch: idempotent - a second run writes nothing', () => {
    const book = scratchBook();
    const progress = writeProgress();
    assert.equal(patch(book, progress).status, 0);
    const once = fs.readFileSync(book, 'utf8');
    const r = patch(book, progress);
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /already patched/);
    assert.equal(fs.readFileSync(book, 'utf8'), once);
});

test('patch: COLLIDE on one key writes nothing at all (exit 4)', () => {
    const book = scratchBook();
    let src = fs.readFileSync(book, 'utf8');
    src = src.replace(keyRe('UniboostFLXV2'), '$1"0x9999999999999999999999999999999999999999"$3');
    fs.writeFileSync(book, src);
    const r = patch(book, writeProgress());
    assert.equal(r.status, 4);
    assert.match(r.stderr, /COLLIDE UniboostFLXV2/);
    assert.equal(fs.readFileSync(book, 'utf8'), src, 'nothing written');
});

test('patch: refuses a progress file that is not completed (exit 2)', () => {
    const r = patch(scratchBook(), writeProgress('pending'));
    assert.equal(r.status, 2);
});

test('patch: refuses a changed V1 key (exit 4)', () => {
    const book = scratchBook();
    let src = fs.readFileSync(book, 'utf8');
    src = src.replace(keyRe('EyeBatchNFTMinter'), '$1"0x9999999999999999999999999999999999999999"$3');
    fs.writeFileSync(book, src);
    const r = patch(book, writeProgress());
    assert.equal(r.status, 4);
    assert.match(r.stderr, /EyeBatchNFTMinter/);
});

test('patch: refuses a book whose UniboostRatchetV2 is not zero (exit 4)', () => {
    const book = scratchBook();
    const src = fs.readFileSync(book, 'utf8').replace(keyRe('UniboostRatchetV2'), '$1"0x9999999999999999999999999999999999999999"$3');
    fs.writeFileSync(book, src);
    const r = patch(book, writeProgress());
    assert.equal(r.status, 4);
    assert.match(r.stderr, /UniboostRatchetV2/);
    assert.equal(fs.readFileSync(book, 'utf8'), src, 'nothing written');
});

// The patcher keeps its own copies of the two pinned values: they must be the cutover script's.
test('patch: the gate checks the same treasury and split the cutover script pins', () => {
    const sol = fs.readFileSync(path.join(ROOT, 'script', 'DeployMainnetProtocolNftV2.s.sol'), 'utf8');
    const js = fs.readFileSync(PATCH, 'utf8');
    const pick = (src, re) => src.match(re)[1];
    assert.equal(pick(js, /TREASURY_SAFE = '(0x[0-9a-fA-F]{40})'/), pick(sol, /TREASURY_SAFE = (0x[0-9a-fA-F]{40});/));
    assert.equal(pick(js, /NUDGE_SPLIT = '(\d+)'/), pick(sol, /RATCHET_V2_NUDGE_SPLIT = (\d+);/));
});

test('patch: the on-chain gate refuses an unfinished cutover (V1 still mintable) and writes nothing (exit 5)', () => {
    const book = scratchBook();
    const before = fs.readFileSync(book, 'utf8');
    const r = patch(book, writeProgress(), [], { STUB_V1_DISABLED: 'false' });
    assert.equal(r.status, 5);
    assert.match(r.stderr, /still mintable/);
    assert.equal(fs.readFileSync(book, 'utf8'), before);
});

test('patch: the on-chain gate refuses a wrong split, treasury or prime on the splitter, a wrong index, or a PauserV2 registration', () => {
    for (const [envv, re] of [
        [{ STUB_NUDGE_SPLIT: '100' }, /RatchetTreasurySplit nudgeSplit\(\) is not 60/],
        [{ STUB_TREASURY: ZERO }, /RatchetTreasurySplit treasury\(\) is not the Safe/],
        [{ STUB_TREASURY: OWNER }, /RatchetTreasurySplit treasury\(\) is not the Safe/],
        [{ STUB_PRIME: ZERO }, /RatchetTreasurySplit primeToken\(\) is not USDC/],
        [{ STUB_SCX_INDEX: '0' }, /UniboostSCXV2 is not registered/],
        [{ STUB_BM_REGISTERED: 'true' }, /PauserV2/],
    ]) {
        const r = patch(scratchBook(), writeProgress(), [], envv);
        assert.equal(r.status, 5, JSON.stringify(envv));
        assert.match(r.stderr, re);
    }
});

test('patch: refuses without RPC unless --skip-chain-check (scratch copies only)', () => {
    const book = scratchBook();
    let r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup']);
    assert.equal(r.status, 5);
    r = runNode(PATCH, ['--addresses', book, '--progress', writeProgress(), '--run-latest', NO_RUN, '--no-backup', '--skip-chain-check']);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(bookValue(book, 'RatchetTreasurySplit'), ADDR.RatchetTreasurySplit);
});

test('patch: a run-latest CREATE at a different contractName refuses (exit 4)', () => {
    const run = writeRunLatest(
        [{ hash: '0xc', transactionType: 'CREATE', contractName: 'MintPageView', contractAddress: ADDR.UniboostEYEV2 }],
        [{ transactionHash: '0xc', status: '0x1' }]
    );
    const r = runNode(
        PATCH,
        ['--addresses', scratchBook(), '--progress', writeProgress(), '--run-latest', run, '--no-backup', '--skip-chain-check'],
        {}
    );
    assert.equal(r.status, 4);
});
