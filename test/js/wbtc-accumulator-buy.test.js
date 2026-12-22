// Story 143 - off-chain tests of scripts/quote-wbtc-accumulator-buy.js and the wbtc-accumulator:buy:* npm keys.
// Run: node --test test/js/wbtc-accumulator-buy.test.js   (npm run test:wbtc-accumulator-buy-offchain)
//
// No RPC: the RPC env is stripped, and the cases that need chain reads run against a STUB `cast` on PATH that answers
// from env-provided values. The real book is only read, never written; rehearsal books are scratch copies.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const ROOT = path.join(__dirname, '..', '..');
const QUOTE = path.join(ROOT, 'scripts', 'quote-wbtc-accumulator-buy.js');
const BOOK = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
const { minOutFor, QUOTER_V2 } = require(QUOTE);
const { ZERO } = require('./pre-broadcast');

const ACC = '0x1111111111111111111111111111111111111143';
const USDC = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const WBTC = '0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599';
const ROUTER = '0xE592427A0AEce92De3Edee1F18E0157C05861564';
const FACTORY = '0x1F98431c8aD98523631AE4a59f267346ea31F984';

function bareEnv(extra = {}) {
    const e = { ...process.env };
    delete e.RPC_MAINNET;
    delete e.MAINNET_RPC_URL;
    return { ...e, ...extra };
}

function node(args, env = {}) {
    return spawnSync('node', [QUOTE, ...args], { encoding: 'utf8', env: bareEnv(env) });
}

/** A scratch copy of the real book with the accumulator key set to `addr` (a rehearsal book). */
function rehearsalBook(addr = ACC) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'story143-book-'));
    const book = path.join(dir, 'mainnet-addresses.ts');
    const src = fs.readFileSync(BOOK, 'utf8');
    const out = src.replace(/(\n {2}UsdcToWbtcAccumulator: )"0x[0-9a-fA-F]{40}"/, `$1"${addr}"`);
    assert.notEqual(out, src, 'rehearsal book: accumulator key replaced');
    fs.writeFileSync(book, out);
    return book;
}

/**
 * A stub `cast` answering the helper's reads. Values come from env: STUB_CHAIN, STUB_BALANCE, STUB_QUOTE,
 * STUB_ROUTER_FACTORY, STUB_PRIME, STUB_TARGET. Every call is logged so tests can inspect what was asked.
 */
function castStub() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'story143-cast-'));
    const log = path.join(dir, 'calls.log');
    fs.writeFileSync(
        path.join(dir, 'cast'),
        `#!/bin/sh
echo "cast $*" >> "${log}"
case "$1" in
  chain-id) echo "\${STUB_CHAIN:-1}"; exit 0 ;;
  block-number) echo 26514000; exit 0 ;;
esac
case "$3" in
  "primeToken()(address)") echo "\${STUB_PRIME:-${USDC}}" ;;
  "targetToken()(address)") echo "\${STUB_TARGET:-${WBTC}}" ;;
  "router()(address)") echo "${ROUTER}" ;;
  "poolFee()(uint24)") echo "3000" ;;
  "factory()(address)")
    if [ "$2" = "${QUOTER_V2}" ]; then echo "${FACTORY}"; else echo "\${STUB_ROUTER_FACTORY:-${FACTORY}}"; fi ;;
  "balanceOf(address)(uint256)") echo "\${STUB_BALANCE:-3000000000} [3e9]" ;;
  quoteExactInputSingle*) echo "\${STUB_QUOTE:-5043421} [5.043e6]"; echo "1929439205691437680857670678074"; echo 1; echo 98226 ;;
  *) echo "unexpected cast call: $*" >&2; exit 9 ;;
esac
exit 0
`,
        { mode: 0o755 }
    );
    return { dir, log };
}

function quoteWithStub(args, env = {}) {
    const stub = castStub();
    const r = spawnSync('node', [QUOTE, ...args, '--address-book', rehearsalBook()], {
        encoding: 'utf8',
        env: bareEnv({ PATH: `${stub.dir}:${process.env.PATH}`, RPC_MAINNET: 'http://stub.invalid', ...env }),
    });
    const calls = fs.existsSync(stub.log) ? fs.readFileSync(stub.log, 'utf8').trim().split('\n') : [];
    return { r, calls };
}

// ------------------------------------------------------------------ arguments and tolerance

test('quote: tolerance must be an integer 1..100; amount an integer or "all"; nothing on STDOUT', () => {
    for (const args of [
        ['all', '0'],
        ['all', '101'],
        ['all', '1.5'],
        ['all', '-5'],
        ['all', 'abc'],
        ['abc'],
        ['0'],
        ['1.5'],
        [],
        ['all', '50', 'extra'],
    ]) {
        const r = node(args);
        assert.notEqual(r.status, 0, `args ${JSON.stringify(args)}`);
        assert.equal(r.stdout, '', `args ${JSON.stringify(args)}`);
    }
});

test('quote: tolerance 1 and 100 are accepted (band edges)', () => {
    for (const tol of ['1', '100']) {
        const { r } = quoteWithStub(['all', tol]);
        assert.equal(r.status, 0, r.stderr);
    }
});

test('quote: default tolerance is 50 bps', () => {
    const { r } = quoteWithStub(['all']);
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, new RegExp(`MIN_WBTC_OUT_WEI=${minOutFor(5043421n, 50n)}\\n`));
    assert.match(r.stderr, /tolerance \(bps\)\s+: 50/);
});

// ------------------------------------------------------------------ book

test('quote: refuses a zero book entry before touching the RPC', () => {
    const r = node(['all', '50', '--address-book', rehearsalBook(ZERO)], { RPC_MAINNET: 'http://must-not-be-used.invalid' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /UsdcToWbtcAccumulator in mainnet-addresses\.ts is the zero placeholder/);
});

test('quote: --address-book override is read; with no RPC configured it fails closed', () => {
    const r = node(['all', '50', '--address-book', rehearsalBook()]);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /RPC_MAINNET/);
});

test('quote: --address-book reads the accumulator from the given book', () => {
    const { r, calls } = quoteWithStub(['all', '50']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(calls.some((c) => c.startsWith(`cast call ${ACC} primeToken()(address)`)), calls.join('\n'));
    assert.match(r.stderr, new RegExp(`accumulator\\s+: ${ACC}`));
});

test('quote: --address-book without a path refuses', () => {
    const r = node(['all', '50', '--address-book']);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
});

// ------------------------------------------------------------------ floor arithmetic

test('floor: quote * (10000 - tol) / 10000, floored, never rounded up', () => {
    assert.equal(minOutFor(10000n, 50n), 9950n);
    assert.equal(minOutFor(5043421n, 50n), 5018203n); // 5018203.895 -> 5018203
    assert.equal(minOutFor(199n, 50n), 198n); // 198.005 -> 198
    assert.equal(minOutFor(1999n, 100n), 1979n); // 1979.01 -> 1979
    assert.equal(minOutFor(1n, 1n), 0n); // 0.9999 -> 0 (the helper then refuses)
});

test('quote: a floor that rounds to 0 refuses', () => {
    const { r } = quoteWithStub(['all', '50'], { STUB_QUOTE: '1' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /rounded to 0/);
});

test('quote: a zero quote refuses', () => {
    const { r } = quoteWithStub(['all', '50'], { STUB_QUOTE: '0' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /quote is zero/);
});

// ------------------------------------------------------------------ chain reads

test('quote: STDOUT carries only the two exports; `all` uses the whole USDC balance; quoted on the live route', () => {
    const { r, calls } = quoteWithStub(['all', '50'], { STUB_BALANCE: '2500000000', STUB_QUOTE: '4200000' });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, `export USDC_IN_WEI=2500000000\nexport MIN_WBTC_OUT_WEI=${minOutFor(4200000n, 50n)}\n`);
    const q = calls.find((c) => c.includes('quoteExactInputSingle'));
    assert.ok(q, 'QuoterV2 was called');
    assert.ok(q.startsWith(`cast call ${QUOTER_V2} `), q);
    assert.ok(q.includes(`(${USDC},${WBTC},2500000000,3000,0)`), `quoted with the accumulator's poolFee: ${q}`);
    assert.ok(calls.some((c) => c.startsWith(`cast call ${ACC} router()(address)`)), 'router read on chain');
    assert.ok(calls.some((c) => c.startsWith(`cast call ${ACC} poolFee()(uint24)`)), 'poolFee read on chain');
});

test('quote: an explicit amount is used as-is; above the balance refuses', () => {
    let { r } = quoteWithStub(['1000000000', '80'], { STUB_BALANCE: '3000000000', STUB_QUOTE: '1681140' });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, `export USDC_IN_WEI=1000000000\nexport MIN_WBTC_OUT_WEI=${minOutFor(1681140n, 80n)}\n`);
    ({ r } = quoteWithStub(['3000000001', '50'], { STUB_BALANCE: '3000000000' }));
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /exceeds the accumulator's USDC balance/);
});

test('quote: an empty accumulator refuses', () => {
    const { r } = quoteWithStub(['all', '50'], { STUB_BALANCE: '0' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /holds 0 USDC/);
});

test('quote: wrong chain, mismatched tokens and a router off the quoter\'s factory all refuse', () => {
    for (const [env, re] of [
        [{ STUB_CHAIN: '11155111' }, /expected 1/],
        [{ STUB_PRIME: '0xdC035D45d973E3EC169d2276DDab16f1e407384F' }, /primeToken .* != book USDC/],
        [{ STUB_TARGET: '0xdC035D45d973E3EC169d2276DDab16f1e407384F' }, /targetToken .* != book WBTC/],
        [{ STUB_ROUTER_FACTORY: '0x0000000000000000000000000000000000000001' }, /!= QuoterV2 factory/],
    ]) {
        const { r } = quoteWithStub(['all', '50'], env);
        assert.notEqual(r.status, 0, JSON.stringify(env));
        assert.equal(r.stdout, '', JSON.stringify(env));
        assert.match(r.stderr, re);
    }
});

// ------------------------------------------------------------------ npm keys
// Run the real key strings under `sh` with stub `node` / `forge` on PATH: nothing reaches an RPC or a Ledger.

function runKeyWithStubs(key, { quoteFails = false, env = {} } = {}) {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const cmd = pkg.scripts[key];
    assert.ok(cmd, `missing npm key ${key}`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'story143-key-'));
    const log = path.join(dir, 'calls.log');
    fs.writeFileSync(
        path.join(dir, 'node'),
        `#!/bin/sh
echo "node $*" >> "${log}"
case "$1" in
  scripts/quote-wbtc-accumulator-buy.js)
    if [ -n "$QUOTE_FAILS" ]; then echo "quote failed" >&2; exit 3; fi
    echo "export USDC_IN_WEI=3000000000"
    echo "export MIN_WBTC_OUT_WEI=5018203" ;;
esac
exit 0
`,
        { mode: 0o755 }
    );
    fs.writeFileSync(
        path.join(dir, 'forge'),
        `#!/bin/sh
echo "forge USDC_IN_WEI=$USDC_IN_WEI MIN_WBTC_OUT_WEI=$MIN_WBTC_OUT_WEI PREVIEW_MODE=$PREVIEW_MODE $*" >> "${log}"
exit 0
`,
        { mode: 0o755 }
    );
    const r = spawnSync('sh', ['-c', cmd], {
        cwd: ROOT,
        encoding: 'utf8',
        env: {
            PATH: `${dir}:/usr/bin:/bin`,
            RPC_MAINNET: 'http://stub.invalid',
            ...(quoteFails ? { QUOTE_FAILS: '1' } : {}),
            ...env,
        },
    });
    const calls = fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : [];
    return { r, calls };
}

for (const key of ['wbtc-accumulator:buy:preview', 'wbtc-accumulator:buy:broadcast']) {
    test(`${key}: quotes all at 50 bps by default and hands the floor to forge`, () => {
        const { r, calls } = runKeyWithStubs(key);
        assert.equal(r.status, 0, r.stderr);
        assert.equal(calls[0], 'node scripts/quote-wbtc-accumulator-buy.js all 50');
        assert.match(calls[1], /^forge USDC_IN_WEI=3000000000 MIN_WBTC_OUT_WEI=5018203 /);
        assert.match(calls[1], /WbtcAccumulatorBuy\.s\.sol:WbtcAccumulatorBuy/);
        assert.match(calls[1], /--sender 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6/);
    });

    test(`${key}: WBTC_BUY_USDC / WBTC_BUY_TOLERANCE_BPS override the quote inputs`, () => {
        const { r, calls } = runKeyWithStubs(key, { env: { WBTC_BUY_USDC: '2000000000', WBTC_BUY_TOLERANCE_BPS: '80' } });
        assert.equal(r.status, 0, r.stderr);
        assert.equal(calls[0], 'node scripts/quote-wbtc-accumulator-buy.js 2000000000 80');
    });

    test(`${key}: a failed quote stops the key before forge runs`, () => {
        const { r, calls } = runKeyWithStubs(key, { quoteFails: true });
        assert.notEqual(r.status, 0);
        assert.ok(!calls.some((c) => c.startsWith('forge')), `forge ran after a failed quote: ${calls.join(' | ')}`);
        assert.ok(!calls.some((c) => c.includes('ledger-record')), 'no ledger row after a failed quote');
    });
}

test('wbtc-accumulator:buy:preview: simulation only, never the ledger recorder', () => {
    const { calls } = runKeyWithStubs('wbtc-accumulator:buy:preview');
    assert.match(calls[1], /PREVIEW_MODE=true/);
    assert.doesNotMatch(calls[1], /--broadcast/);
    assert.doesNotMatch(calls[1], /--ledger/);
    assert.ok(!calls.some((c) => c.includes('ledger-record')));
});

test('wbtc-accumulator:buy:broadcast: Ledger broadcast, then the tax-ledger recorder LAST', () => {
    const { r, calls } = runKeyWithStubs('wbtc-accumulator:buy:broadcast');
    assert.equal(r.status, 0, r.stderr);
    assert.match(calls[1], /PREVIEW_MODE= /);
    assert.match(calls[1], /--broadcast/);
    assert.match(calls[1], /--ledger --hd-paths m\/44'\/60'\/46'\/0\/0/);
    assert.match(calls[1], /--with-gas-price 300000000/);
    assert.equal(calls[calls.length - 1], 'node scripts/ledger-record.js WbtcAccumulatorBuy.s.sol 1');
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    assert.match(pkg.scripts['wbtc-accumulator:buy:broadcast'], /&& node scripts\/ledger-record\.js WbtcAccumulatorBuy\.s\.sol 1$/);
    assert.match(pkg.scripts['//wbtc-accumulator:buy'], /LEDGER_NOTE/);
});

test('package.json: the story-143 keys are appended at the end, after the step-lock keys', () => {
    const keys = Object.keys(JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8')).scripts);
    const i = keys.indexOf('//wbtc-accumulator:buy');
    assert.ok(i > keys.indexOf('test:step-lock-offchain'), 'after the 142 keys');
    assert.deepEqual(keys.slice(i, i + 3), [
        '//wbtc-accumulator:buy',
        'wbtc-accumulator:buy:preview',
        'wbtc-accumulator:buy:broadcast',
    ]);
});
