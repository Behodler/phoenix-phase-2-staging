// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {FundTreasurySignerGas} from "../script/interactions/FundTreasurySignerGas.s.sol";

/// @notice Mainnet fork (skipped without RPC_MAINNET). Runs FundTreasurySignerGas with OWNER pranked.
contract FundTreasurySignerGasForkTest is Test {
    uint256 constant FORK_BLOCK = 26721475; // 2026-12-27, before the first funding

    FundTreasurySignerGas script;
    address owner;
    address signer;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        script = new FundTreasurySignerGas();
        owner = script.OWNER();
        signer = script.SIGNER();
        vm.deal(owner, 1 ether);
        vm.deal(signer, 0);
    }

    function test_sendsTwentyDollarsOfEth() public {
        // Chainlink ETH/USD answer 1600.00000000 -> 20 / 1600 = 0.0125 ETH.
        _mockPrice(1600e8, block.timestamp);
        script.fund(20, true);
        assertEq(signer.balance, 0.0125 ether, "signer received");
        assertEq(owner.balance, 1 ether - 0.0125 ether, "owner paid exactly that");
    }

    function test_livePriceIsUsable() public {
        assertEq(script.fund(20, true), signer.balance);
    }

    function test_refusesSecondRun() public {
        script.fund(20, true);
        vm.expectRevert("SIGNER already funded");
        script.fund(20, true);
    }

    function test_refusesAmountOutOfRange() public {
        vm.expectRevert("FUND_USD out of (0, 100]");
        script.fund(0, true);
        vm.expectRevert("FUND_USD out of (0, 100]");
        script.fund(101, true);
    }

    function test_refusesStalePrice() public {
        _mockPrice(1600e8, block.timestamp - 2 hours);
        vm.expectRevert("Chainlink ETH/USD stale");
        script.fund(20, true);
    }

    function test_refusesLowOwnerBalance() public {
        vm.deal(owner, 1);
        vm.expectRevert("OWNER balance too low");
        script.fund(20, true);
    }

    function _mockPrice(int256 answer, uint256 updatedAt) internal {
        vm.mockCall(
            script.CHAINLINK_ETH_USD(),
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(uint80(1), answer, updatedAt, updatedAt, uint80(1))
        );
    }
}
