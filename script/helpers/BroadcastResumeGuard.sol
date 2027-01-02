// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title BroadcastResumeGuard  (phStaging2:159, audit pps76l1; phStaging2:162, audits pps79l1 and pps79l2)
 * @notice Decides what a resumed cutover may do with CREATEs its progress file records but the chain does not have, or
 *         has something else in place of; and whether the cutover is finished, so that a re-run must send nothing.
 *
 *         Under `--skip-simulation` forge runs the whole script locally before it signs anything, so the progress file
 *         lists every PLANNED CREATE. If the broadcast stops partway, some recorded addresses have no code because
 *         their transactions were never sent. That looks the same as a CREATE waiting in the mempool, except in the
 *         sender's nonces: with nothing in flight, the pending nonce equals the confirmed one.
 *
 *         `confirmed` MUST be the fork's nonce (`vm.getNonce(sender)`), never an RPC "latest" count. The RPC reads the
 *         live head: a CREATE mined after the fork block would make "latest" equal "pending" while the fork still shows
 *         no code, and the caller would deploy it twice.
 *
 *         Pure: takes values, does no I/O. The caller reads the nonces and the file, and words the refusals.
 */
library BroadcastResumeGuard {
    enum Nonces {
        Clear, // nothing in flight
        InFlight, // a tx is pending, or was mined after the fork block
        RpcLagging // the RPC is behind the fork: its answer proves nothing
    }

    enum Codeless {
        NeverLanded, // never sent, or its nonce was consumed without creating it: safe to redeploy
        Booked, // the address book holds it
        Confirmed, // the confirmer saw live code there
        NoCreateNonce, // not an entry the script writes
        AddressMismatch // not the sender's CREATE at the recorded nonce
    }

    enum Occupant {
        NoCode, // nothing there: classify with `codeless`
        Ours, // the contract this cutover deploys under that key: adopt it
        Foreign // another contract took the address: our CREATE never landed, so `codeless` decides here too
    }

    function nonces(uint256 pending, uint256 confirmed) internal pure returns (Nonces) {
        if (pending > confirmed) return Nonces.InFlight;
        if (pending < confirmed) return Nonces.RpcLagging;
        return Nonces.Clear;
    }

    /// @notice What a recorded address holds.
    /// @param identified It answers as the contract the key names. Judge by what cannot change (immutables, codehash): a
    ///        changed owner or setting must not make our own contract look foreign, or it would be deployed twice.
    function occupant(bool hasCode, bool identified) internal pure returns (Occupant) {
        if (!hasCode) return Occupant.NoCode;
        return identified ? Occupant.Ours : Occupant.Foreign;
    }

    /// @notice Whether the cutover is finished. Either input is enough: when everything landed but the confirmer has not
    ///         run, the file still says `pending`, and that is when an operator re-runs.
    /// @param markedCompleted The confirmer set the progress file to `completed`.
    /// @param completeOnChain The chain shows the cutover's LAST step done, with every recorded contract ours. Never
    ///        derive it from the file's list of steps: that is the plan, not what landed.
    function finished(bool markedCompleted, bool completeOnChain) internal pure returns (bool) {
        return markedCompleted || completeOnChain;
    }

    /// @notice Classify a recorded CREATE that is not on-chain: no code, or `Foreign`. Only meaningful once `nonces` is
    ///         `Clear`.
    /// @param booked The address book holds a non-zero address for it.
    /// @param confirmed Its `deployed` flag is true.
    /// @param hasCreateNonce The entry records a create nonce.
    /// @param recorded The recorded address.
    /// @param expected The sender's CREATE address at the recorded nonce (ignored without one).
    function codeless(bool booked, bool confirmed, bool hasCreateNonce, address recorded, address expected)
        internal
        pure
        returns (Codeless)
    {
        if (booked) return Codeless.Booked;
        if (confirmed) return Codeless.Confirmed;
        if (!hasCreateNonce) return Codeless.NoCreateNonce;
        if (recorded != expected) return Codeless.AddressMismatch;
        return Codeless.NeverLanded;
    }

    /// @notice Decode an RPC quantity as `vm.rpc` returns it: minimal big-endian bytes, not an ABI word. Empty is
    ///         refused, because reading it as 0 would turn "no answer" into a nonce.
    function quantity(bytes memory raw) internal pure returns (uint256) {
        require(raw.length > 0 && raw.length <= 32, "RPC returned an unusable quantity");
        return uint256(bytes32(raw)) >> (8 * (32 - raw.length));
    }
}
