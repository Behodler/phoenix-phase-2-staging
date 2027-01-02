/**
 * receipt-lookup.js  (phStaging2:162, audit pps79l3)
 *
 * Finds the receipt of a broadcast transaction: in forge's run-latest.json, or on chain by hash when the file lacks it.
 * Forge can stop after the last transaction is mined but before it saves the receipt. A re-run then has nothing to send
 * and leaves that file as it is, so the file alone would say "missing" for ever.
 *
 * Returns a result; the caller decides how to fail:
 *   { source: 'file',  receipt }   in run-latest.json; no RPC call is made
 *   { source: 'chain', receipt }   read from the chain; `status` is '0x1' or '0x0'
 *   { source: 'none',  reason }    no hash to look up, or the chain has no receipt for it
 *   { source: 'error', reason }    the lookup could not be made: says nothing about whether the transaction landed
 *
 * The RPC URL usually holds a key. It goes to `cast` as ETH_RPC_URL, never as an argument, and is never in `reason`.
 */

const { execFileSync } = require('child_process');

const TIMEOUT_MS = 60_000;

function findReceipt(run, hash, rpcUrl) {
    if (typeof hash !== 'string' || !/^0x[0-9a-fA-F]+$/.test(hash)) {
        return { source: 'none', reason: 'run-latest.json has no transaction hash for it, so it was never sent' };
    }
    const saved = (run.receipts || []).find((r) => r.transactionHash === hash);
    if (saved) return { source: 'file', receipt: saved };
    if (!rpcUrl) return { source: 'error', reason: 'the RPC URL is unset' };

    let out;
    try {
        // Not `cast receipt`: that waits for the transaction. This prints `null` when there is no receipt.
        out = execFileSync('cast', ['rpc', 'eth_getTransactionReceipt', hash], {
            encoding: 'utf8',
            env: { ...process.env, ETH_RPC_URL: rpcUrl },
            stdio: ['ignore', 'pipe', 'pipe'],
            timeout: TIMEOUT_MS,
        });
    } catch {
        return { source: 'error', reason: 'the RPC call failed' }; // cast's own message can contain the URL
    }
    let receipt;
    try {
        receipt = JSON.parse(out);
    } catch {
        return { source: 'error', reason: 'the RPC answer is not JSON' };
    }
    if (receipt === null) {
        return { source: 'none', reason: 'the chain has no receipt for it: not mined yet, or replaced by another transaction' };
    }
    const usable =
        String(receipt.transactionHash).toLowerCase() === hash.toLowerCase() && ['0x0', '0x1'].includes(receipt.status);
    if (!usable) return { source: 'error', reason: 'the RPC answer is not the receipt of this transaction' };
    return { source: 'chain', receipt };
}

module.exports = { findReceipt };
