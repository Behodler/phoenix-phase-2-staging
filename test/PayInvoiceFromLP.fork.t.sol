// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PayInvoiceFromLP} from "../script/PayInvoiceFromLP.s.sol";
import {InvoicePaymentHelper} from "../src/periphery/InvoicePaymentHelper.sol";

/**
 * @title PayInvoiceFromLPForkTest
 * @notice Mainnet fork (skipped without RPC_MAINNET). Runs script/PayInvoiceFromLP.s.sol in
 *         PREVIEW_MODE (OWNER pranked) against the live UniPoolerV2, phUSD/sUSDS pair, sUSDS and
 *         Sky PSM, just after the invoice-25 payout. Covers the happy path and every env guard.
 */
contract PayInvoiceFromLPForkTest is Test {
    /// @dev A few blocks after the invoice-25 payout (txs in blocks 26_541_692..26_541_698).
    uint256 constant FORK_BLOCK = 26_541_710;

    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant UNI_POOLER_V2 = 0x56997ea45091CBc01DB8a09E60DEDB8b3706a3D2;
    address constant PAIR = 0x0b96b8ab66d40ba3C7501aa8C28Cdc37688F6F7f;
    address constant SUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD;
    address constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant SKY_PSM = 0xA188EEC8F81263234dA3622A406892F3D630f98c;
    address constant RECIPIENT = 0x1355a62025cfF63858dcEfC1B1D3C15C8aCf1498;

    PayInvoiceFromLP script;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        script = new PayInvoiceFromLP();
        // Every test sets the same value: forge runs tests in parallel threads sharing one env,
        // so the invoice inputs go through pay() arguments instead of vm.setEnv.
        vm.setEnv("PREVIEW_MODE", "true");
    }

    function test_paysExactUsdcBurnsPhusdAndLeavesOwnerUntouched() public {
        uint256 recipBefore = IERC20(USDC).balanceOf(RECIPIENT);
        uint256 supplyBefore = IERC20(PHUSD).totalSupply();
        uint256 poolerLpBefore = IERC20(PAIR).balanceOf(UNI_POOLER_V2);
        uint256 ownerUsdcBefore = IERC20(USDC).balanceOf(OWNER);

        script.pay(RECIPIENT, 230e6, address(0));

        assertEq(IERC20(USDC).balanceOf(RECIPIENT) - recipBefore, 230e6, "recipient delta");
        assertLt(IERC20(PHUSD).totalSupply(), supplyBefore, "phUSD burned");
        assertLt(IERC20(PAIR).balanceOf(UNI_POOLER_V2), poolerLpBefore, "LP left the pooler");
        assertEq(IERC20(USDC).balanceOf(OWNER), ownerUsdcBefore, "owner USDC untouched");
    }

    function test_paysANonRoundAmount() public {
        uint256 recipBefore = IERC20(USDC).balanceOf(RECIPIENT);
        script.pay(RECIPIENT, 123_456_789, address(0));
        assertEq(IERC20(USDC).balanceOf(RECIPIENT) - recipBefore, 123_456_789, "recipient delta");
    }

    function test_refusesMissingRecipient() public {
        vm.expectRevert(bytes("INVOICE_RECIPIENT unset"));
        script.pay(address(0), 230e6, address(0));
    }

    function test_refusesOwnerAsRecipient() public {
        vm.expectRevert(bytes("recipient is OWNER/protocol"));
        script.pay(OWNER, 230e6, address(0));
    }

    function test_refusesPoolerAsRecipient() public {
        vm.expectRevert(bytes("recipient is OWNER/protocol"));
        script.pay(UNI_POOLER_V2, 230e6, address(0));
    }

    function test_refusesZeroAmount() public {
        vm.expectRevert(bytes("INVOICE_USDC unset"));
        script.pay(RECIPIENT, 0, address(0));
    }

    function test_refusesInvoiceAboveTenPercentOfProtocolLp() public {
        vm.expectRevert(bytes("lp > 10% of protocol LP"));
        script.pay(RECIPIENT, 10_000_000e6, address(0));
    }

    function test_refusesReusedHelperWithDifferentInvoice() public {
        InvoicePaymentHelper other =
            new InvoicePaymentHelper(OWNER, PAIR, SUSDS, PHUSD, SKY_PSM, UNI_POOLER_V2, RECIPIENT, 100e18, 100e6);
        address reuse = address(other);
        vm.expectRevert(bytes("INVOICE_HELPER params"));
        script.pay(RECIPIENT, 230e6, reuse);
    }

    function test_reusesHelperAfterAbort() public {
        InvoicePaymentHelper helper =
            new InvoicePaymentHelper(OWNER, PAIR, SUSDS, PHUSD, SKY_PSM, UNI_POOLER_V2, RECIPIENT, 230e18, 230e6);
        // Simulate a broadcast that rescued LP into the helper and then failed at execute.
        vm.prank(OWNER);
        (bool ok,) = UNI_POOLER_V2.call(
            abi.encodeWithSignature("rescueERC20(address,address,uint256)", PAIR, address(helper), 1e15)
        );
        require(ok, "rescue");
        address reuse = address(helper);
        uint256 recipBefore = IERC20(USDC).balanceOf(RECIPIENT);
        script.pay(RECIPIENT, 230e6, reuse);
        assertTrue(helper.done(), "helper done");
        assertEq(IERC20(USDC).balanceOf(RECIPIENT) - recipBefore, 230e6, "recipient delta");
    }
}
