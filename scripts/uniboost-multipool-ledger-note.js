#!/usr/bin/env node
/**
 * uniboost-multipool-ledger-note.js
 *
 * Prints the tax-ledger note for a `uniboost:multipool:broadcast` run (script/UniboostMultiPool.s.sol). It reads the
 * CONFIRMED receipts in broadcast/UniboostMultiPool.s.sol/1/run-latest.json and decodes
 *   - each Uniboost `Pooled(address indexed pooler, uint256 primeSpent, uint256 liquidity, uint256 minLP)` event, and
 *   - (story 150) the Bitcoin Buildup accumulator's `Bought(address indexed buyer, uint256 usdcIn, uint256 wbtcOut)`
 *     event, emitted when MultiPoolerV2's BTC row swaps the accumulator's USDC for WBTC,
 * and states what was pooled / bought and that neither the LP nor the WBTC is the wallet's:
 *
 *   node scripts/ledger-record.js UniboostMultiPool.s.sol 1 --note "$(node scripts/uniboost-multipool-ledger-note.js)"
 *
 * ACCOUNTING POSITION. The USDC spent belongs to the Uniboost dispatcher contracts and the UsdcToWbtcAccumulator (NFT
 * mint proceeds retained by the protocol), not to the sending wallet. The LP is minted to and stays on the
 * dispatchers as protocol-owned liquidity, and the WBTC is bought to and stays on the accumulator. The wallet neither
 * disposes of nor acquires any token, so the only personal cost is gas (fee_zar). The note records the amounts so the
 * row is self-explaining without the chain.
 *
 * A caller-supplied LEDGER_NOTE is prepended. This helper NEVER exits non-zero and always prints a note (falling
 * back to the static wording) so it can never stop the recorder from running after a confirmed broadcast.
 *
 * Exports (for test/js/uniboost-multipool-ledger-note.test.js): POOLED_TOPIC, BOUGHT_TOPIC, buildNote, detailFromRun.
 * Env overrides for tests only: UMP_NOTE_RUN (run-latest.json path), UMP_NOTE_BOOK (address book path).
 */

const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..');
const RUN = path.join(ROOT, 'broadcast', 'UniboostMultiPool.s.sol', '1', 'run-latest.json');
const BOOK = path.join(ROOT, 'server', 'deployments', 'mainnet-addresses.ts');
// keccak256("Pooled(address,uint256,uint256,uint256)")
const POOLED_TOPIC = '0xaf6cb2e6187986f98607346b0da39860f8bcc4e2e024c1926efa779809b07adb';
// keccak256("Bought(address,uint256,uint256)") - UsdcToWbtcAccumulator
const BOUGHT_TOPIC = '0xa9a40dec7a304e5915d11358b968c1e8d365992abf20f82285d1df1b30c8e24c';
// Book key suffix -> label. Story 155: the V1 rows (UniboostEYE/SCX/FLX) and the protocol-nft-v2 V2 rows
// (UniboostEYEV2/SCXV2/FLXV2). Matched as the EXACT key (`Uniboost<suffix>: "`), so UniboostEYE never matches
// UniboostEYEV2. UniboostRatchetV2 is deliberately absent: Ratchet V2 is never a pool row (the script refuses it),
// so it is never named as one here; any Pooled event it could emit would show up under its raw address.
const NAMES = { EYE: 'EYE', SCX: 'SCX', FLX: 'FLX', EYEV2: 'EYE V2', SCXV2: 'SCX V2', FLXV2: 'FLX V2' };

const BASE =
    'protocol-owned LP, gas only: MultiPoolerV2 batch-pooled USDC held by the Uniboost NFT dispatchers into the ' +
    'target/WETH UniV2 pairs and swapped USDC held by the Bitcoin Buildup UsdcToWbtcAccumulator for WBTC; the USDC ' +
    'was protocol funds (not the wallet), the LP is minted to and held by the dispatcher contracts and the WBTC by ' +
    'the accumulator (not the wallet), so no token was acquired or disposed of by the wallet';

function fmtUnits(v, decimals, dp) {
    const s = v.toString().padStart(decimals + 1, '0');
    const whole = s.slice(0, s.length - decimals);
    const frac = s.slice(s.length - decimals).slice(0, dp);
    return `${whole}.${frac}`;
}

/** Book address (lower-case) -> label, for the V1 + V2 Uniboosts and the accumulator. Zero placeholders are skipped. */
function names(bookSrc) {
    const out = {};
    for (const [suffix, label] of Object.entries(NAMES)) {
        const m = bookSrc.match(new RegExp(`\\n  Uniboost${suffix}: "(0x[0-9a-fA-F]{40})"`));
        if (m && !/^0x0{40}$/.test(m[1])) out[m[1].toLowerCase()] = label;
    }
    const acc = bookSrc.match(/\n {2}UsdcToWbtcAccumulator: "(0x[0-9a-fA-F]{40})"/);
    if (acc) out[acc[1].toLowerCase()] = 'Bitcoin Buildup';
    return out;
}

/** The detail suffix for a parsed run-latest.json, or '' when it holds no Pooled/Bought events. */
function detailFromRun(run, bookSrc = '') {
    const byAddr = names(bookSrc);
    const pooled = [];
    const bought = [];
    let total = 0n;
    for (const r of run.receipts || []) {
        for (const log of r.logs || []) {
            const topic = (log.topics || [])[0];
            const addr = (log.address || '').toLowerCase();
            const data = (log.data || '').replace(/^0x/, '');
            if (topic === POOLED_TOPIC) {
                const primeSpent = BigInt('0x' + data.slice(0, 64));
                const liquidity = BigInt('0x' + data.slice(64, 128));
                total += primeSpent;
                pooled.push(`${byAddr[addr] || addr} ${fmtUnits(primeSpent, 6, 2)} USDC -> ${fmtUnits(liquidity, 18, 6)} LP`);
            } else if (topic === BOUGHT_TOPIC) {
                const usdcIn = BigInt('0x' + data.slice(0, 64));
                const wbtcOut = BigInt('0x' + data.slice(64, 128));
                bought.push(`${byAddr[addr] || addr} ${fmtUnits(usdcIn, 6, 2)} USDC -> ${fmtUnits(wbtcOut, 8, 8)} WBTC`);
            }
        }
    }
    let out = '';
    if (pooled.length > 0) out += `; pooled ${pooled.join(', ')} (total ${fmtUnits(total, 6, 2)} USDC)`;
    if (bought.length > 0) out += `; bought ${bought.join(', ')} (WBTC kept by the accumulator)`;
    return out;
}

/** The full note: optional LEDGER_NOTE, the static wording, then the decoded detail (best effort). */
function buildNote({ runPath = RUN, bookPath = BOOK, userNote = '' } = {}) {
    let note = BASE;
    try {
        const run = JSON.parse(fs.readFileSync(runPath, 'utf8'));
        let bookSrc = '';
        try {
            bookSrc = fs.readFileSync(bookPath, 'utf8');
        } catch (_) {
            /* fall through: unnamed addresses */
        }
        note += detailFromRun(run, bookSrc);
    } catch (e) {
        console.error(`[uniboost-multipool-ledger-note] could not decode ${runPath}: ${e.message}; using the static note`);
    }
    const user = (userNote || '').trim();
    return user ? `${user}; ${note}` : note;
}

module.exports = { POOLED_TOPIC, BOUGHT_TOPIC, BASE, NAMES, buildNote, detailFromRun, names };

if (require.main === module) {
    try {
        process.stdout.write(
            buildNote({
                runPath: process.env.UMP_NOTE_RUN || RUN,
                bookPath: process.env.UMP_NOTE_BOOK || BOOK,
                userNote: process.env.LEDGER_NOTE || '',
            })
        );
    } catch (e) {
        // Never exit non-zero: the recorder must still run after a confirmed broadcast.
        process.stdout.write(BASE);
    }
}
