#!/usr/bin/env node
/**
 * quote-wbtc-accumulator-buy.js  (story 143, sprint step-lock; modelled on quote-nudge-discount-buy-and-burn.js)
 *
 * Computes the slippage floor for `UsdcToWbtcAccumulator.buy(usdcIn, minWbtcOut, deadline)` on the index-5
 * accumulator (script/WbtcAccumulatorBuy.s.sol, npm `wbtc-accumulator:buy:*`) and prints it as env-var assignments:
 *
 *     eval "$(node scripts/quote-wbtc-accumulator-buy.js all 50)"
 *     # -> export USDC_IN_WEI=...   export MIN_WBTC_OUT_WEI=...
 *
 * The npm keys wbtc-accumulator:buy:preview and :broadcast run this helper themselves, immediately before forge
 * (inputs WBTC_BUY_USDC, default `all`, and WBTC_BUY_TOLERANCE_BPS, default 50), and stop if it exits non-zero.
 * A trade on the pool between quoting and broadcasting can still push the live output below the floor; the run then
 * reverts and you simply run the key again.
 *
 * WHAT IT QUOTES. Uniswap V3 QuoterV2 `quoteExactInputSingle` (eth_call only), on the route the accumulator itself
 * is configured with: its owner-settable `router()` and `poolFee()` are read on chain, never assumed. QuoterV2 is
 * used instead of slot0 pool maths because it simulates the real swap, so it includes the fee and every tick crossed.
 * The quoter must belong to the same Uniswap V3 factory as the accumulator's router, or the helper refuses.
 *     quote            = QuoterV2.quoteExactInputSingle(USDC, WBTC, usdcIn, poolFee, 0).amountOut
 *     MIN_WBTC_OUT_WEI = quote * (10000 - TOLERANCE_BPS) / 10000                         (BigInt floor, never up)
 * The forge script re-quotes through the same QuoterV2 at execution and requires the floor in [quote * 0.99, quote].
 *
 * WHICH CONTRACT. Book key `UsdcToWbtcAccumulator` in server/deployments/mainnet-addresses.ts. It is the zero
 * placeholder until the human broadcasts the step-lock cutover (phStaging2:142) and its patcher fills it; until then
 * the helper refuses BEFORE touching the RPC.
 *
 * USAGE
 *   node scripts/quote-wbtc-accumulator-buy.js <USDC_IN_WEI|all> [TOLERANCE_BPS] [--address-book <path>]
 *     USDC_IN_WEI    USDC (6dp) to sell, or `all` for the accumulator's whole USDC balance. Must not exceed it.
 *     TOLERANCE_BPS  integer 1..100 (default 50). Capped at 100 = WbtcAccumulatorBuy.s.sol's MAX_TOLERANCE_BPS.
 *     --address-book REHEARSAL ONLY: read the accumulator from another copy of the book (a fork rehearsal against
 *                    a fork-deployed accumulator). Production runs never pass it.
 *   Env: RPC_MAINNET (or MAINNET_RPC_URL) required.
 *
 * STDOUT carries ONLY the two `export` lines. Diagnostics go to STDERR. On any failure (zero book entry, RPC, cast
 * missing, a zero quote or floor) it prints NOTHING to STDOUT and exits non-zero.
 */

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const DEFAULT_BOOK = path.join(__dirname, '..', 'server', 'deployments', 'mainnet-addresses.ts');
const ZERO = '0x0000000000000000000000000000000000000000';
const DEFAULT_TOLERANCE_BPS = 50n;
const MAX_TOLERANCE_BPS = 100n; // WbtcAccumulatorBuy.s.sol MAX_TOLERANCE_BPS
/// Uniswap V3 QuoterV2 on mainnet (== WbtcAccumulatorBuy.s.sol QUOTER_V2).
const QUOTER_V2 = '0x61fFE014bA17989E743c5F6cB21bF9697530B21e';
const BOOK_KEY = 'UsdcToWbtcAccumulator';

const TAG = '[quote-wbtc-accumulator-buy]';

function fail(msg, code = 1) {
    console.error(`${TAG} ERROR: ${msg}`);
    process.exit(code);
}

function log(msg) {
    console.error(`${TAG} ${msg}`);
}

/** The floor: quote * (10000 - tol) / 10000, BigInt floor (never rounds up). */
function minOutFor(quote, tol) {
    return (BigInt(quote) * (10000n - BigInt(tol))) / 10000n;
}

function bookAddress(bookPath, key) {
    let src;
    try {
        src = fs.readFileSync(bookPath, 'utf8');
    } catch (e) {
        fail(`cannot read ${bookPath}: ${e.message}`);
    }
    const m = src.match(new RegExp(`\\n  ${key}: "(0x[0-9a-fA-F]{40})"`));
    if (!m) fail(`key ${key} not found in ${path.basename(bookPath)}`);
    return m[1];
}

function cast(rpc, args) {
    const res = spawnSync('cast', [...args, '--rpc-url', rpc], { encoding: 'utf8', env: process.env });
    if (res.error) fail(`failed to spawn 'cast' (is Foundry installed?): ${res.error.message}`);
    // Never echo the RPC URL: report only the call.
    if (res.status !== 0) fail(`cast ${args.slice(0, 3).join(' ')} failed:\n${(res.stderr || res.stdout || '').trim()}`);
    return (res.stdout || '').trim();
}

function first(s) {
    return s.split(/\s+/)[0];
}

function uintCall(rpc, target, sig, ...a) {
    return BigInt(first(cast(rpc, ['call', target, sig, ...a])));
}

function addrCall(rpc, target, sig) {
    return first(cast(rpc, ['call', target, sig]));
}

function sameAddr(a, b) {
    return a.toLowerCase() === b.toLowerCase();
}

function parseArgs(argv) {
    const pos = [];
    let book = DEFAULT_BOOK;
    for (let i = 0; i < argv.length; i++) {
        if (argv[i] === '--address-book') {
            if (!argv[i + 1]) fail('--address-book needs a path');
            book = path.resolve(argv[++i]);
        } else pos.push(argv[i]);
    }
    if (pos.length < 1 || pos.length > 2) {
        fail('usage: quote-wbtc-accumulator-buy.js <USDC_IN_WEI|all> [TOLERANCE_BPS] [--address-book <path>]');
    }
    const amount = pos[0];
    if (amount !== 'all' && !/^[0-9]+$/.test(amount)) fail(`USDC_IN_WEI must be an integer (6dp) or "all", got "${amount}"`);
    if (amount !== 'all' && BigInt(amount) === 0n) fail('USDC_IN_WEI must be non-zero');
    let tol = DEFAULT_TOLERANCE_BPS;
    if (pos.length === 2) {
        if (!/^[0-9]+$/.test(pos[1])) fail(`TOLERANCE_BPS must be an integer, got "${pos[1]}"`);
        tol = BigInt(pos[1]);
        if (tol < 1n || tol > MAX_TOLERANCE_BPS) fail(`TOLERANCE_BPS out of range (1..${MAX_TOLERANCE_BPS}): ${tol}`);
    }
    return { amount, tol, book };
}

function main() {
    const { amount, tol, book } = parseArgs(process.argv.slice(2));

    const acc = bookAddress(book, BOOK_KEY);
    if (sameAddr(acc, ZERO)) {
        fail(
            `${BOOK_KEY} in mainnet-addresses.ts is the zero placeholder - the step-lock cutover has not been ` +
                'broadcast/patched yet. Nothing to quote.'
        );
    }
    const bookUsdc = bookAddress(book, 'USDC');
    const bookWbtc = bookAddress(book, 'WBTC');

    const rpc = process.env.RPC_MAINNET || process.env.MAINNET_RPC_URL;
    if (!rpc) fail('RPC_MAINNET (or MAINNET_RPC_URL) is not set');
    const chainId = cast(rpc, ['chain-id']);
    if (chainId !== '1') fail(`RPC chain id is ${chainId}, expected 1 (mainnet)`);

    const usdc = addrCall(rpc, acc, 'primeToken()(address)');
    const wbtc = addrCall(rpc, acc, 'targetToken()(address)');
    if (!sameAddr(usdc, bookUsdc)) fail(`accumulator primeToken ${usdc} != book USDC ${bookUsdc}`);
    if (!sameAddr(wbtc, bookWbtc)) fail(`accumulator targetToken ${wbtc} != book WBTC ${bookWbtc}`);

    // The route the accumulator will actually trade on (owner-settable), read live.
    const router = addrCall(rpc, acc, 'router()(address)');
    const poolFee = uintCall(rpc, acc, 'poolFee()(uint24)');
    const routerFactory = addrCall(rpc, router, 'factory()(address)');
    const quoterFactory = addrCall(rpc, QUOTER_V2, 'factory()(address)');
    if (!sameAddr(routerFactory, quoterFactory)) {
        fail(`accumulator router factory ${routerFactory} != QuoterV2 factory ${quoterFactory} - cannot quote this route`);
    }

    const balance = uintCall(rpc, usdc, 'balanceOf(address)(uint256)', acc);
    const usdcIn = amount === 'all' ? balance : BigInt(amount);
    if (usdcIn === 0n) fail('the accumulator holds 0 USDC - nothing to buy with');
    if (usdcIn > balance) fail(`USDC_IN_WEI ${usdcIn} exceeds the accumulator's USDC balance ${balance}`);

    const block = cast(rpc, ['block-number']);
    const quoteRaw = cast(rpc, [
        'call',
        QUOTER_V2,
        'quoteExactInputSingle((address,address,uint256,uint24,uint160))(uint256,uint160,uint32,uint256)',
        `(${usdc},${wbtc},${usdcIn},${poolFee},0)`,
    ]);
    const quote = BigInt(first(quoteRaw));
    if (quote === 0n) fail('QuoterV2 quote is zero');

    const minOut = minOutFor(quote, tol);
    if (minOut === 0n) fail('the floor rounded to 0 - refusing to emit an unprotected floor');

    log(`block               : ${block}`);
    log(`accumulator         : ${acc}`);
    log(`router / poolFee    : ${router} / ${poolFee}`);
    log(`USDC balance        : ${balance} (~${Number(balance) / 1e6} USDC)`);
    log(`USDC_IN_WEI         : ${usdcIn} (~${Number(usdcIn) / 1e6} USDC)`);
    log(`quote WBTC out      : ${quote} (~${Number(quote) / 1e8} WBTC)`);
    log(`tolerance (bps)     : ${tol}`);
    log(`MIN_WBTC_OUT_WEI    : ${minOut}`);

    process.stdout.write(`export USDC_IN_WEI=${usdcIn}\nexport MIN_WBTC_OUT_WEI=${minOut}\n`);
}

if (require.main === module) main();

module.exports = { minOutFor, QUOTER_V2, MAX_TOLERANCE_BPS, DEFAULT_TOLERANCE_BPS };
