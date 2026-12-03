// Story 142 - off-chain helpers of the step-lock cutover, tested on SCRATCH COPIES only.
// Run: node --test test/js/step-lock-offchain.test.js   (npm run test:step-lock-offchain)
//
// Never touches server/deployments/mainnet-addresses.ts, script/helpers/PauserV2Registry.sol or a real progress
// file: every case copies them into a fresh temp dir and builds its own progress / run-latest fixtures. `cast code` is
// stubbed (--code-stub) and the patcher's on-chain gate is skipped (--skip-chain-check), so no RPC is needed.
// `cast` itself must be on PATH (checksumming only, no RPC).

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const ROOT = path.join(__dirname, '..', '..');
const PATCHER = path.join(ROOT, 'scripts', 'patch-mainnet-addresses-step-lock.js');
const CONFIRM = path.join(ROOT, 'scripts', 'confirm-step-lock-progress.js');
const QUOTE = path.join(ROOT, 'scripts', 'quote-nudge-discount-buy-and-burn.js');
const BOOK = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const REGISTRY = path.join(ROOT, 'script', 'helpers', 'PauserV2Registry.sol');

const A = {
    NudgeStreamerV2: '0x1111111111111111111111111111111111111142',
    NudgeDiscountLockableBatchMinter: '0x2222222222222222222222222222222222222142',
    StepLockGate: '0x3333333333333333333333333333333333333142',
    UsdcToWbtcAccumulator: '0x4444444444444444444444444444444444444142',
};
const NAMES = {
    NudgeStreamerV2: 'NudgeStreamerV2',
    NudgeDiscountLockableBatchMinter: 'BatchNFTMinterNudgeDiscountLockable',
    StepLockGate: 'StepLockGate',
    UsdcToWbtcAccumulator: 'UsdcToWbtcAccumulator',
};
const OLD_ND = '0xD41235bC400BAEDD23aA416Db1F62c944981C42a';

function scratch() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'story142-'));
    const copy = (src, name) => {
        const dst = path.join(dir, name || path.basename(src));
        fs.copyFileSync(src, dst);
        return dst;
    };
    const write = (name, obj) => {
        const dst = path.join(dir, name);
        fs.writeFileSync(dst, typeof obj === 'string' ? obj : JSON.stringify(obj, null, 2));
        return dst;
    };
    return { dir, copy, write };
}

function node(script, args, env = {}) {
    const e = { ...process.env };
    delete e.RPC_MAINNET;
    delete e.MAINNET_RPC_URL;
    delete e.BUY_AND_BURN_MINTER;
    Object.assign(e, env);
    return spawnSync('node', [script, ...args], { encoding: 'utf8', env: e });
}

function progress({ status = 'completed', stage = 'complete', enableBlock = 26514321, addrs = A } = {}) {
    const contracts = {};
    for (const k of Object.keys(addrs)) {
        contracts[k] = { address: addrs[k], contractName: NAMES[k], createNonce: 100, deployed: status === 'completed' };
    }
    contracts.NudgePotForwarder = { address: '0x5555555555555555555555555555555555555142', contractName: 'NudgePotForwarder' };
    return {
        chainId: 1,
        networkName: 'mainnet',
        deploymentStatus: status,
        stage,
        cutover: { equalPrice: 10956736, localPassBlock: 26514000, enableBlock, enableTx: enableBlock ? '0xabc' : '' },
        configSteps: ['deploy_NudgeStreamerV2'],
        contracts,
    };
}

function runLatest({ creates = Object.keys(A), enable = true, status = '0x1', addrs = A } = {}) {
    const transactions = [];
    const receipts = [];
    let i = 0;
    for (const k of creates) {
        const hash = `0x${String(++i).padStart(64, '0')}`;
        transactions.push({ hash, transactionType: 'CREATE', contractName: NAMES[k], contractAddress: addrs[k] });
        receipts.push({ transactionHash: hash, status, blockNumber: '0x1949a00' });
    }
    if (enable) {
        const hash = `0x${'e'.repeat(64)}`;
        transactions.push({ hash, transactionType: 'CALL', contractName: 'StepLockGate', contractAddress: addrs.StepLockGate, function: 'enable()' });
        receipts.push({ transactionHash: hash, status: '0x1', blockNumber: '0x1949a51' }); // 26515025
    }
    return { chain: 1, transactions, receipts };
}

function patch(s, { prog = progress(), run = runLatest(), book, registry } = {}) {
    const p = s.write('progress.json', prog);
    const r = s.write('run-latest.json', run);
    return node(PATCHER, ['--progress', p, '--run-latest', r, '--addresses', book, '--registry', registry, '--no-backup', '--skip-chain-check']);
}

function fnBody(src, name) {
    const m = src.match(new RegExp(`function ${name}\\(\\)[^{]*\\{([\\s\\S]*?)\\n\\s*\\}`));
    return m[1];
}

function bookValue(src, key) {
    const m = src.match(new RegExp(`\\n  ${key}: "(0x[0-9a-fA-F]{40})"`));
    return m && m[1];
}

// ------------------------------------------------------------------ patcher

test('patcher: fills the four zero placeholders, keeps the old minter + GatherWBTC, appends the registry; re-run is a no-op', () => {
    const s = scratch();
    const book = s.copy(BOOK);
    const registry = s.copy(REGISTRY);
    const bookBefore = fs.readFileSync(book, 'utf8');
    const regBefore = fs.readFileSync(registry, 'utf8');
    for (const k of Object.keys(A)) assert.equal(bookValue(bookBefore, k).toLowerCase(), '0x' + '0'.repeat(40), `${k} starts zero`);

    const r = patch(s, { book, registry });
    assert.equal(r.status, 0, r.stderr);
    const after = fs.readFileSync(book, 'utf8');
    for (const k of Object.keys(A)) assert.equal(bookValue(after, k).toLowerCase(), A[k].toLowerCase(), `${k} filled`);
    assert.equal(bookValue(after, 'NudgeDiscountBatchMinter'), bookValue(bookBefore, 'NudgeDiscountBatchMinter'), 'old minter key unchanged');
    assert.equal(bookValue(after, 'GatherWBTC'), bookValue(bookBefore, 'GatherWBTC'), 'GatherWBTC unchanged');
    assert.match(after, /^\/\/ Updated \d{4}-\d{2}-\d{2}: step-lock cutover \(story 142\) — NudgeStreamerV2 \(minRestart\(USDC\)=1000000\)/m);

    const reg = fs.readFileSync(registry, 'utf8');
    const adds = fnBody(reg, 'postMigrationAdditions');
    assert.match(adds, new RegExp(`a\\[\\d+\\] = ${A.StepLockGate}; // StepLockGate \\(story 142\\)`, 'i'));
    assert.match(adds, new RegExp(`a\\[\\d+\\] = ${A.NudgeDiscountLockableBatchMinter}; // BatchNFTMinterNudgeDiscountLockable \\(story 142\\)`, 'i'));
    assert.match(fnBody(reg, 'postMigrationRemovals'), new RegExp(`${OLD_ND}; // BatchNFTMinterNudgeDiscount, retired \\(story 142\\)`));
    assert.equal(fnBody(reg, 'postMigrationReadditions'), fnBody(regBefore, 'postMigrationReadditions'), 'readditions byte-for-byte');
    const n = (fnBody(regBefore, 'postMigrationAdditions').match(/a\[\d+\] =/g) || []).length;
    assert.match(adds, new RegExp(`a = new address\\[\\]\\(${n + 2}\\);`), 'additions size bumped by 2');

    const r2 = patch(s, { book, registry });
    assert.equal(r2.status, 0, r2.stderr);
    assert.equal(fs.readFileSync(book, 'utf8'), after, 'idempotent book');
    assert.equal(fs.readFileSync(registry, 'utf8'), reg, 'idempotent registry');
});

test('patcher: a non-zero different value is a COLLIDE and writes nothing', () => {
    const s = scratch();
    const book = s.copy(BOOK);
    const registry = s.copy(REGISTRY);
    const src = fs.readFileSync(book, 'utf8').replace(/(\n {2}StepLockGate: )"0x0{40}"/, '$1"0x9999999999999999999999999999999999999999"');
    fs.writeFileSync(book, src);
    const regBefore = fs.readFileSync(registry, 'utf8');
    const r = patch(s, { book, registry });
    assert.equal(r.status, 4);
    assert.match(r.stderr, /COLLIDE StepLockGate/);
    assert.equal(fs.readFileSync(book, 'utf8'), src, 'book untouched (no partial fill)');
    assert.equal(fs.readFileSync(registry, 'utf8'), regBefore, 'registry untouched');
});

test('patcher: refuses progress that is not completed, and receipts that disagree', () => {
    const s = scratch();
    const book = s.copy(BOOK);
    const registry = s.copy(REGISTRY);
    let r = patch(s, { prog: progress({ status: 'pending' }), book, registry });
    assert.equal(r.status, 2);
    assert.match(r.stderr, /expected "completed"/);
    r = patch(s, { run: runLatest({ addrs: { ...A, StepLockGate: '0x7777777777777777777777777777777777777777' } }), book, registry });
    assert.equal(r.status, 4);
    assert.match(r.stderr, /StepLockGate .* != run-latest CREATE/);
    r = patch(s, { run: runLatest({ status: '0x0' }), book, registry });
    assert.equal(r.status, 2);
    assert.equal(fs.readFileSync(book, 'utf8'), fs.readFileSync(BOOK, 'utf8'), 'nothing written');
});

test('patcher: a resume-only run-latest (no CREATE) patches from the completed progress', () => {
    const s = scratch();
    const book = s.copy(BOOK);
    const registry = s.copy(REGISTRY);
    const r = patch(s, { run: runLatest({ creates: [], enable: false }), book, registry });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(bookValue(fs.readFileSync(book, 'utf8'), 'StepLockGate').toLowerCase(), A.StepLockGate.toLowerCase());
});

test('patcher: without --skip-chain-check and no RPC it fails closed (exit 5)', () => {
    const s = scratch();
    const book = s.copy(BOOK);
    const registry = s.copy(REGISTRY);
    const p = s.write('progress.json', progress());
    const rl = s.write('run-latest.json', runLatest());
    const r = node(PATCHER, ['--progress', p, '--run-latest', rl, '--addresses', book, '--registry', registry, '--no-backup']);
    assert.equal(r.status, 5);
    assert.match(r.stderr, /RPC_MAINNET unset/);
});

// ------------------------------------------------------------------ confirm

test('confirm: pending + success receipts + live code -> completed, with the enable() block recorded', () => {
    const s = scratch();
    const p = s.write('progress.json', progress({ status: 'pending', stage: 'awaiting_drain', enableBlock: 0 }));
    const rl = s.write('run-latest.json', runLatest());
    const r = node(CONFIRM, ['--progress', p, '--run-latest', rl, '--code-stub', '1']);
    assert.equal(r.status, 0, r.stderr);
    const out = JSON.parse(fs.readFileSync(p, 'utf8'));
    assert.equal(out.deploymentStatus, 'completed');
    assert.equal(out.cutover.enableBlock, 0x1949a51);
    assert.equal(out.cutover.enableTx, `0x${'e'.repeat(64)}`);
    for (const k of Object.keys(A)) assert.equal(out.contracts[k].deployed, true);
});

test('confirm: a resume run (no CREATE, no enable()) keeps the recorded cutover block', () => {
    const s = scratch();
    const p = s.write('progress.json', progress({ status: 'completed', enableBlock: 26515025 }));
    const rl = s.write('run-latest.json', runLatest({ creates: [], enable: false }));
    const r = node(CONFIRM, ['--progress', p, '--run-latest', rl, '--code-stub', '1']);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(JSON.parse(fs.readFileSync(p, 'utf8')).cutover.enableBlock, 26515025);
});

test('confirm: no cutover block anywhere -> exit 6; --enable-block records it by hand', () => {
    const s = scratch();
    const p = s.write('progress.json', progress({ status: 'pending', enableBlock: 0 }));
    const rl = s.write('run-latest.json', runLatest({ creates: [], enable: false }));
    let r = node(CONFIRM, ['--progress', p, '--run-latest', rl, '--code-stub', '1']);
    assert.equal(r.status, 6);
    assert.equal(JSON.parse(fs.readFileSync(p, 'utf8')).deploymentStatus, 'pending', 'file left pending');
    r = node(CONFIRM, ['--progress', p, '--run-latest', rl, '--code-stub', '1', '--enable-block', '26515025']);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(JSON.parse(fs.readFileSync(p, 'utf8')).cutover.enableBlock, 26515025);
});

test('confirm: exit 5 without code; exit 4 on a receipts/progress mismatch; exit 2 on a failed CREATE', () => {
    const s = scratch();
    const p = s.write('progress.json', progress({ status: 'pending', enableBlock: 0 }));
    let r = node(CONFIRM, ['--progress', p, '--run-latest', s.write('rl.json', runLatest()), '--code-stub', '0']);
    assert.equal(r.status, 5);
    r = node(CONFIRM, [
        '--progress', p,
        '--run-latest', s.write('rl2.json', runLatest({ addrs: { ...A, NudgeStreamerV2: '0x8888888888888888888888888888888888888888' } })),
        '--code-stub', '1',
    ]);
    assert.equal(r.status, 4);
    r = node(CONFIRM, ['--progress', p, '--run-latest', s.write('rl3.json', runLatest({ status: '0x0' })), '--code-stub', '1']);
    assert.equal(r.status, 2);
    r = node(CONFIRM, ['--progress', p, '--run-latest', s.write('rl4.json', runLatest())]);
    assert.equal(r.status, 5, 'RPC_MAINNET unset and no stub');
});

// ------------------------------------------------------------------ quote helper: BUY_AND_BURN_MINTER

test('quote: BUY_AND_BURN_MINTER unset or unknown refuses before the RPC, naming both values', () => {
    for (const env of [{}, { BUY_AND_BURN_MINTER: 'new' }, { BUY_AND_BURN_MINTER: '' }]) {
        const r = node(QUOTE, ['all', '50'], env);
        assert.notEqual(r.status, 0);
        assert.equal(r.stdout, '');
        assert.match(r.stderr, /BUY_AND_BURN_MINTER must be 'old' \(book NudgeDiscountBatchMinter\) or 'lockable' \(book NudgeDiscountLockableBatchMinter\)/);
    }
});

test('quote: lockable resolves NudgeDiscountLockableBatchMinter (zero placeholder until patched); old resolves the old minter', () => {
    let r = node(QUOTE, ['all', '50'], { BUY_AND_BURN_MINTER: 'lockable' });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /NudgeDiscountLockableBatchMinter in mainnet-addresses.ts is the zero placeholder/);
    // old: the real book holds 0xD412 (non-zero), so it gets past the book and fails closed on the missing RPC.
    r = node(QUOTE, ['all', '50'], { BUY_AND_BURN_MINTER: 'old' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /BUY_AND_BURN_MINTER : old -> NudgeDiscountBatchMinter/);
    assert.match(r.stderr, /RPC_MAINNET/);
    // lockable on a patched scratch book: resolved, then RPC refusal.
    const s = scratch();
    const book = s.copy(BOOK);
    fs.writeFileSync(book, fs.readFileSync(book, 'utf8').replace(/(\n {2}NudgeDiscountLockableBatchMinter: )"0x0{40}"/, `$1"${A.NudgeDiscountLockableBatchMinter}"`));
    r = node(QUOTE, ['all', '50', '--address-book', book], { BUY_AND_BURN_MINTER: 'lockable' });
    assert.match(r.stderr, /lockable -> NudgeDiscountLockableBatchMinter/);
    assert.match(r.stderr, /RPC_MAINNET/);
});

// ------------------------------------------------------------------ npm keys (stub node / forge / npm on PATH)

function runKeyWithStubs(key, env = {}) {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const cmd = pkg.scripts[key];
    assert.ok(cmd, `missing npm key ${key}`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'step-lock-key-'));
    const log = path.join(dir, 'calls.log');
    for (const bin of ['node', 'forge', 'npm']) {
        fs.writeFileSync(
            path.join(dir, bin),
            `#!/bin/sh\necho "${bin} BUY_AND_BURN_MINTER=$BUY_AND_BURN_MINTER STEP_LOCK_BROADCAST=$STEP_LOCK_BROADCAST PREVIEW_MODE=$PREVIEW_MODE $*" >> "${log}"\n` +
                (bin === 'node' ? 'case "$1" in scripts/quote-nudge-discount-buy-and-burn.js) echo "export USDC_IN_WEI=1"; echo "export MIN_PHUSD_OUT_WEI=1";; esac\n' : '') +
                'exit 0\n',
            { mode: 0o755 }
        );
    }
    const r = spawnSync('sh', ['-c', cmd], {
        cwd: ROOT,
        encoding: 'utf8',
        env: { PATH: `${dir}:/usr/bin:/bin`, RPC_MAINNET: 'http://stub.invalid', ...env },
    });
    const calls = fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : [];
    return { r, calls };
}

test('step-lock:preview: PREVIEW_MODE, no --broadcast, no ledger, no Ledger signer', () => {
    const { r, calls } = runKeyWithStubs('step-lock:preview');
    assert.equal(r.status, 0, r.stderr);
    assert.equal(calls.length, 1);
    assert.match(calls[0], /^forge .*PREVIEW_MODE=true script script\/DeployMainnetStepLock\.s\.sol:DeployMainnetStepLock/);
    assert.doesNotMatch(calls[0], /--broadcast|--ledger/);
});

test('step-lock:broadcast: backup -> forge (Ledger) -> confirm -> patch -> pauser-v2-verify -> step-lock:verify -> ledger-record LAST', () => {
    const { r, calls } = runKeyWithStubs('step-lock:broadcast');
    assert.equal(r.status, 0, r.stderr);
    const order = [
        /^node .* scripts\/backup-mainnet-addresses\.js$/,
        /^forge .*STEP_LOCK_BROADCAST=true .*script script\/DeployMainnetStepLock\.s\.sol:DeployMainnetStepLock .*--broadcast .*--ledger --hd-paths m\/44'\/60'\/46'\/0\/0/,
        /^node .* scripts\/confirm-step-lock-progress\.js$/,
        /^node .* scripts\/patch-mainnet-addresses-step-lock\.js$/,
        /^npm .* run pauser-v2-verify$/,
        /^npm .* run step-lock:verify$/,
        /^node .* scripts\/ledger-record\.js DeployMainnetStepLock\.s\.sol 1$/,
    ];
    assert.equal(calls.length, order.length, calls.join('\n'));
    order.forEach((re, i) => assert.match(calls[i], re, `step ${i}: ${calls[i]}`));
});

test('step-lock:verify: read-only forge script, no --broadcast / --sender', () => {
    const { calls } = runKeyWithStubs('step-lock:verify');
    assert.match(calls[0], /^forge .*script script\/VerifyStepLockMainnet\.s\.sol:VerifyStepLockMainnet --rpc-url/);
    assert.doesNotMatch(calls[0], /--broadcast|--sender|--ledger/);
});

for (const key of ['nudge-discount:buy-and-burn:preview', 'nudge-discount:buy-and-burn:broadcast']) {
    test(`${key}: BUY_AND_BURN_MINTER reaches both the quote and forge unchanged`, () => {
        const { r, calls } = runKeyWithStubs(key, { BUY_AND_BURN_MINTER: 'old' });
        assert.equal(r.status, 0, r.stderr);
        assert.match(calls[0], /^node BUY_AND_BURN_MINTER=old .*quote-nudge-discount-buy-and-burn\.js/);
        assert.match(calls[1], /^forge BUY_AND_BURN_MINTER=old /);
    });
}

// ------------------------------------------------------------------ story 148: anvil relock-cooldown skip key
// Real node, STUB `cast` on PATH (logs every call; chain id, relockAllowedAt and the block timestamp come from env),
// and a scratch progress file via STEP_LOCK_ANVIL_PROGRESS. Nothing reaches an RPC.

const SKIP_KEY = 'step-lock:anvil:skip-relock-cooldown';
const SKIP_GATE = '0xA4aE77554847958aC0854f06601267c9F9C75dfD';

function runSkipKey({ chainId = '31337', allowedAt = '0', ts = '1000', progress } = {}) {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const cmd = pkg.scripts[SKIP_KEY];
    assert.ok(cmd, `missing npm key ${SKIP_KEY}`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'story148-skip-'));
    const log = path.join(dir, 'calls.log');
    const next = path.join(dir, 'next-ts');
    const prog = path.join(dir, 'progress.31337.json');
    fs.writeFileSync(prog, progress ?? JSON.stringify({ contracts: { StepLockGate: { address: SKIP_GATE } } }));
    fs.writeFileSync(
        path.join(dir, 'cast'),
        `#!/bin/sh\necho "cast $*" >> "${log}"\n` +
            'case "$1" in\n' +
            `  chain-id) echo "${chainId}";;\n` +
            `  call) echo "${allowedAt} [stub]";;\n` +
            `  block) if [ -f "${next}" ]; then cat "${next}"; else echo "${ts}"; fi;;\n` +
            `  rpc) if [ "$2" = evm_setNextBlockTimestamp ]; then echo "$3" > "${next}"; fi; echo null;;\n` +
            'esac\nexit 0\n',
        { mode: 0o755 }
    );
    const r = spawnSync('sh', ['-c', cmd], {
        cwd: ROOT,
        encoding: 'utf8',
        env: { PATH: `${dir}:${path.dirname(process.execPath)}:/usr/bin:/bin`, STEP_LOCK_ANVIL_PROGRESS: prog },
    });
    const calls = fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : [];
    return { r, calls };
}

test(`${SKIP_KEY}: key is appended (story 149's setter keys follow it), has a Story 148 description and runs the helper`, () => {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const keys = Object.keys(pkg.scripts);
    const at = keys.indexOf(SKIP_KEY);
    assert.ok(at > 0, `missing ${SKIP_KEY}`);
    assert.equal(keys[at - 1], `//${SKIP_KEY}`);
    assert.deepEqual(keys.slice(at + 1), SETTER_KEYS, 'only story 149 keys appended after it');
    assert.match(pkg.scripts[`//${SKIP_KEY}`], /^Story 148 - /);
    assert.equal(pkg.scripts[SKIP_KEY], 'node scripts/step-lock-anvil-skip-relock-cooldown.js');
    assert.doesNotMatch(pkg.scripts['//step-lock:acceptance-local'], /PublicBatchRequired/);
    assert.match(pkg.scripts['//step-lock:acceptance-local'], /StepLock__RelockCooldown/);
});

test(`${SKIP_KEY}: refuses a non-anvil chain before touching anything else`, () => {
    for (const chainId of ['1', '11155111']) {
        const { r, calls } = runSkipKey({ chainId, allowedAt: '5000' });
        assert.notEqual(r.status, 0);
        assert.match(r.stderr, /not anvil \(31337\)/);
        assert.equal(calls.length, 1, calls.join('\n'));
        assert.match(calls[0], /^cast chain-id --rpc-url http:\/\/localhost:8545$/);
    }
});

test(`${SKIP_KEY}: no-op with no cooldown running (0 or already elapsed)`, () => {
    for (const [allowedAt, ts] of [['0', '1000'], ['1000', '1000'], ['900', '1000']]) {
        const { r, calls } = runSkipKey({ allowedAt, ts });
        assert.equal(r.status, 0, r.stderr);
        assert.match(r.stdout, /no cooldown running/);
        assert.ok(calls.some((c) => c.startsWith(`cast call ${SKIP_GATE} relockAllowedAt()(uint256)`)), calls.join('\n'));
        assert.ok(!calls.some((c) => c.startsWith('cast rpc')), calls.join('\n'));
    }
});

test(`${SKIP_KEY}: a running cooldown -> evm_setNextBlockTimestamp(relockAllowedAt) then evm_mine`, () => {
    const { r, calls } = runSkipKey({ allowedAt: '4600', ts: '1000' });
    assert.equal(r.status, 0, r.stderr);
    const rpc = calls.filter((c) => c.startsWith('cast rpc'));
    assert.deepEqual(rpc, [
        'cast rpc evm_setNextBlockTimestamp 4600 --rpc-url http://localhost:8545',
        'cast rpc evm_mine --rpc-url http://localhost:8545',
    ]);
    assert.match(r.stdout, /1000 -> 4600/);
});

test(`${SKIP_KEY}: refuses a missing or zero StepLockGate in the progress file`, () => {
    for (const progress of ['{"contracts":{}}', JSON.stringify({ contracts: { StepLockGate: { address: `0x${'0'.repeat(40)}` } } })]) {
        const { r, calls } = runSkipKey({ allowedAt: '4600', progress });
        assert.notEqual(r.status, 0);
        assert.ok(!calls.some((c) => c.startsWith('cast rpc') || c.startsWith('cast call')), calls.join('\n'));
    }
});

// ---------------- story 149: the relock-cooldown owner setter keys ----------------

const SET_PREVIEW = 'step-lock:set-relock-cooldown:preview';
const SET_BROADCAST = 'step-lock:set-relock-cooldown:broadcast';
const SETTER_KEYS = [`//${SET_PREVIEW}`, SET_PREVIEW, `//${SET_BROADCAST}`, SET_BROADCAST];

test('setter keys: appended last in order, each with a Story 149 description first', () => {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const keys = Object.keys(pkg.scripts);
    assert.deepEqual(keys.slice(-4), SETTER_KEYS);
    assert.match(pkg.scripts[`//${SET_PREVIEW}`], /^Story 149 - /);
    assert.match(pkg.scripts[`//${SET_BROADCAST}`], /^Story 149 - /);
    assert.match(pkg.scripts[`//${SET_BROADCAST}`], /LEDGER_NOTE/);
    assert.match(pkg.scripts[`//${SET_PREVIEW}`], /RELOCK_COOLDOWN_HOURS=<n> npm run step-lock:set-relock-cooldown:preview/);
    for (const k of ['//step-lock:preview', '//step-lock:broadcast']) {
        assert.match(pkg.scripts[k], /1 h relock cooldown/, k);
    }
    assert.match(pkg.scripts['//step-lock:verify'], /relock cooldown within 1-168 h/);
});

test(`${SET_PREVIEW}: PREVIEW_MODE forge script, no --broadcast, no Ledger, no ledger recorder`, () => {
    const { r, calls } = runKeyWithStubs(SET_PREVIEW, { RELOCK_COOLDOWN_HOURS: '2' });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(calls.length, 1, calls.join('\n'));
    assert.match(
        calls[0],
        /^forge .*PREVIEW_MODE=true script script\/SetRelockCooldownMainnet\.s\.sol:SetRelockCooldownMainnet --rpc-url http:\/\/stub\.invalid --sender 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6 -vvv$/
    );
    assert.doesNotMatch(calls[0], /--broadcast|--ledger/);
    assert.ok(!calls.some((c) => /ledger-record/.test(c)), 'no recorder on preview');
});

test(`${SET_BROADCAST}: forge (Ledger m/44'/60'/46'/0/0, --broadcast) then ledger-record LAST`, () => {
    const { r, calls } = runKeyWithStubs(SET_BROADCAST, { RELOCK_COOLDOWN_HOURS: '2' });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(calls.length, 2, calls.join('\n'));
    assert.match(
        calls[0],
        /^forge .*script script\/SetRelockCooldownMainnet\.s\.sol:SetRelockCooldownMainnet .*--sender 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6 --broadcast --skip-simulation --slow --ledger --hd-paths m\/44'\/60'\/46'\/0\/0 --legacy --with-gas-price 300000000 --gas-estimate-multiplier 200 -vvv$/
    );
    assert.doesNotMatch(calls[0], /PREVIEW_MODE=true/);
    assert.match(calls[1], /^node .* scripts\/ledger-record\.js SetRelockCooldownMainnet\.s\.sol 1$/);
});

test('setter keys: RELOCK_COOLDOWN_HOURS is required - unset refuses before forge', () => {
    for (const key of [SET_PREVIEW, SET_BROADCAST]) {
        const { r, calls } = runKeyWithStubs(key);
        assert.notEqual(r.status, 0, key);
        assert.match(r.stderr, /RELOCK_COOLDOWN_HOURS is required/);
        assert.equal(calls.length, 0, `${key}: nothing ran: ${calls.join('\n')}`);
    }
});
