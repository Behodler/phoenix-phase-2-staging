// Story 150 - off-chain tests of scripts/uniboost-multipool-ledger-note.js (Pooled + Bought decoding).
// Run: node --test test/js/uniboost-multipool-ledger-note.test.js   (npm run test:uniboost-multipool-ledger-note)
//
// No RPC and no real broadcast: run-latest.json and the address book are scratch fixtures.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { keccak256, toHex } = require('viem');

const NOTE = path.join(__dirname, '..', '..', 'scripts', 'uniboost-multipool-ledger-note.js');
const { POOLED_TOPIC, BOUGHT_TOPIC, BASE, buildNote, detailFromRun, names } = require(NOTE);

const EYE = '0x9cd4e3eb3b519c925a0000239990e27f9019f3b3';
const ACC = '0xfd40bf58c125078062d8c16dbe078cddbcde8cf6';
const MPV2 = '0x00000000000000000000000000000000000000a2';
const BOOK_SRC = `export const x = {\n  UniboostEYE: "${EYE}",\n  UsdcToWbtcAccumulator: "${ACC}",\n};\n`;

const word = (v) => BigInt(v).toString(16).padStart(64, '0');
const topicAddr = (a) => '0x' + a.replace(/^0x/, '').padStart(64, '0');

function pooledLog(addr, primeSpent, liquidity, minLP) {
    return { address: addr, topics: [POOLED_TOPIC, topicAddr(MPV2)], data: '0x' + word(primeSpent) + word(liquidity) + word(minLP) };
}

function boughtLog(addr, usdcIn, wbtcOut) {
    return { address: addr, topics: [BOUGHT_TOPIC, topicAddr(MPV2)], data: '0x' + word(usdcIn) + word(wbtcOut) };
}

function scratch(run, book = BOOK_SRC) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'story150-note-'));
    const runPath = path.join(dir, 'run-latest.json');
    const bookPath = path.join(dir, 'book.ts');
    fs.writeFileSync(runPath, typeof run === 'string' ? run : JSON.stringify(run));
    fs.writeFileSync(bookPath, book);
    return { runPath, bookPath };
}

test('topics are the keccak of the event signatures', () => {
    assert.equal(POOLED_TOPIC, keccak256(toHex('Pooled(address,uint256,uint256,uint256)')));
    assert.equal(BOUGHT_TOPIC, keccak256(toHex('Bought(address,uint256,uint256)')));
});

test('decodes a mixed batch: Pooled rows and the Bitcoin Buildup Bought row', () => {
    const run = { receipts: [{ logs: [pooledLog(EYE, 12_340_000n, 5n * 10n ** 17n, 1n), boughtLog(ACC, 10_956_736n, 11_234n)] }] };
    const d = detailFromRun(run, BOOK_SRC);
    assert.match(d, /; pooled EYE 12\.34 USDC -> 0\.500000 LP \(total 12\.34 USDC\)/);
    assert.match(d, /; bought Bitcoin Buildup 10\.95 USDC -> 0\.00011234 WBTC \(WBTC kept by the accumulator\)/);
});

test('decodes a buys-only batch', () => {
    const d = detailFromRun({ receipts: [{ logs: [boughtLog(ACC, 50_000_000n, 49_850n)] }] }, BOOK_SRC);
    assert.equal(d, '; bought Bitcoin Buildup 50.00 USDC -> 0.00049850 WBTC (WBTC kept by the accumulator)');
});

test('an unknown emitter is named by its address', () => {
    const other = '0x00000000000000000000000000000000000000ff';
    const d = detailFromRun({ receipts: [{ logs: [boughtLog(other, 1_000_000n, 1n)] }] }, '');
    assert.match(d, new RegExp(`bought ${other} 1\\.00 USDC -> 0\\.00000001 WBTC`));
});

test('ignores unrelated logs; no events -> no detail', () => {
    const d = detailFromRun({ receipts: [{ logs: [{ address: ACC, topics: ['0x' + '1'.repeat(64)], data: '0x' }] }] }, BOOK_SRC);
    assert.equal(d, '');
});

test('buildNote prepends LEDGER_NOTE and falls back to the static wording on a bad run file', () => {
    const { runPath, bookPath } = scratch('{not json');
    const n = buildNote({ runPath, bookPath, userNote: ' weekly ' });
    assert.equal(n, `weekly; ${BASE}`);
});

test('CLI never exits non-zero and prints the decoded note', () => {
    const { runPath, bookPath } = scratch({ receipts: [{ logs: [boughtLog(ACC, 20_000_000n, 19_940n)] }] });
    const r = spawnSync('node', [NOTE], { encoding: 'utf8', env: { ...process.env, UMP_NOTE_RUN: runPath, UMP_NOTE_BOOK: bookPath, LEDGER_NOTE: '' } });
    assert.equal(r.status, 0);
    assert.ok(r.stdout.startsWith(BASE));
    assert.match(r.stdout, /bought Bitcoin Buildup 20\.00 USDC -> 0\.00019940 WBTC/);
});

test('CLI with a missing run file still exits 0 with the static note', () => {
    const r = spawnSync('node', [NOTE], { encoding: 'utf8', env: { ...process.env, UMP_NOTE_RUN: '/nonexistent/run.json', LEDGER_NOTE: '' } });
    assert.equal(r.status, 0);
    assert.equal(r.stdout, BASE);
});

// Story 155 (protocol-nft-v2): V2 book keys are named, never confused with V1, and Ratchet V2 is never a pool row.
const FLX = '0xbda3314052ae46b912f22b6202f2c66641eed183';
const EYE_V2 = '0x00000000000000000000000000000000000000e2';
const FLX_V2 = '0x00000000000000000000000000000000000000f2';
const RATCHET_V2 = '0x00000000000000000000000000000000000000a7';
const ZERO = '0x0000000000000000000000000000000000000000';
const BOOK_V2 =
    `export const x = {\n  UniboostEYE: "${EYE}",\n  UniboostFLX: "${FLX}",\n  UniboostEYEV2: "${EYE_V2}",\n` +
    `  UniboostSCXV2: "${ZERO}",\n  UniboostFLXV2: "${FLX_V2}",\n  UniboostRatchetV2: "${RATCHET_V2}",\n};\n`;

test('names: V2 keys map to "<X> V2", V1 keys stay V1, zero placeholders and Ratchet V2 are not pool rows', () => {
    const n = names(BOOK_V2);
    assert.equal(n[EYE], 'EYE');
    assert.equal(n[FLX], 'FLX');
    assert.equal(n[EYE_V2], 'EYE V2');
    assert.equal(n[FLX_V2], 'FLX V2');
    assert.equal(n[ZERO], undefined, 'zero placeholder never named');
    assert.equal(n[RATCHET_V2], undefined, 'Ratchet V2 is never named as a pool row');
    assert.equal(Object.values(n).filter((v) => /Ratchet/.test(v)).length, 0);
});

test('decodes a post-cutover batch: final FLX V1 pool plus V2 rows', () => {
    const run = {
        receipts: [
            {
                logs: [
                    pooledLog(FLX, 11_156_795n, 10n ** 16n, 1n),
                    pooledLog(EYE_V2, 16_540_000n, 2n * 10n ** 16n, 1n),
                    pooledLog(FLX_V2, 5_000_000n, 3n * 10n ** 15n, 1n),
                ],
            },
        ],
    };
    const d = detailFromRun(run, BOOK_V2);
    assert.match(d, /pooled FLX 11\.15 USDC -> 0\.010000 LP, EYE V2 16\.54 USDC -> 0\.020000 LP, FLX V2 5\.00 USDC -> 0\.003000 LP/);
    assert.match(d, /\(total 32\.69 USDC\)/);
});
