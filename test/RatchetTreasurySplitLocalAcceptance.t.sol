// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "@forge-std/Test.sol";
import {DeployMocks} from "../script/DeployMocks.s.sol";
import {AcceptRatchetTreasurySplitLocal} from "../script/AcceptRatchetTreasurySplitLocal.s.sol";
import {AcceptProtocolNftV2Local} from "../script/AcceptProtocolNftV2Local.s.sol";

/// @title  RatchetTreasurySplitLocalAcceptanceTest  (story 157)
/// @notice In-process evidence for `ratchet-treasury-split:acceptance-local` when no anvil is running: the WHOLE
///         `DeployMocks.run()` (Phases 1 - 11.24 and the terminal sweep) on a fresh in-memory chain 31337 with no
///         node, then the acceptance scripts. The deployer is the published anvil key, as under `npm run dev`.
/// @dev    OPT-IN (`RATCHET_SPLIT_INPROCESS=true forge test --match-contract RatchetTreasurySplitLocalAcceptance`):
///         `DeployMocks.run()` ends by WRITING `server/deployments/progress.31337.json`, so a plain `forge test` must
///         not run it. The write is deterministic: on a fresh chain it reproduces the committed file's addresses.
contract RatchetTreasurySplitLocalAcceptanceTest is Test {
    /// @dev Foundry's / anvil's published account #0 key (local only; see .envrc's ANVIL_PRIVATE_KEY).
    uint256 internal constant ANVIL_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function setUp() public {
        if (!vm.envOr("RATCHET_SPLIT_INPROCESS", false)) {
            vm.skip(true);
            return;
        }
        vm.chainId(31337);
        vm.setEnv("ANVIL_PRIVATE_KEY", vm.toString(bytes32(ANVIL_KEY)));
        vm.deal(vm.addr(ANVIL_KEY), 10_000 ether);
        new DeployMocks().run();
    }

    function test_ratchetTreasurySplitAcceptance() public {
        new AcceptRatchetTreasurySplitLocal().run();
    }

    /// @dev Phase 11.24 swaps index 11; the protocol-nft-v2 acceptance must still pass on the new layout.
    function test_protocolNftV2AcceptanceStillPasses() public {
        new AcceptProtocolNftV2Local().run();
    }
}
