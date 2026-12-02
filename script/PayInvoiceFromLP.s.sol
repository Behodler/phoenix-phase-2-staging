// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// ============================================================================
// PayInvoiceFromLP — pay a contractor invoice in USDC straight from protocol-owned
// phUSD/sUSDS LP, burning the phUSD half. No funds touch the deployer.
//
// Promoted from the Temp scratchpad that paid invoice 24 (2026-11-27) and invoice 25
// (2026-12-02, 230 USDC, helper 0x7ad0…1729). The money path is unchanged; only the
// recipient and amount moved from constants to environment variables.
//
// INPUTS (both required; no defaults)
//   INVOICE_RECIPIENT  contractor address that receives the USDC
//   INVOICE_USDC       amount in USDC base units (6 dp), e.g. 230000000 = 230 USDC
//   INVOICE_HELPER     optional: reuse a helper left behind by a failed execute
//
// WHY THREE TRANSACTIONS AND NOT ONE
//   UniPoolerV2's only LP exit is its owner's `rescueERC20` (onlyOwner), and the
//   owner is the deployer EOA, which cannot batch calls. Making the rescue part of
//   the helper's call would mean handing ownership of the live index-4 dispatcher
//   to a fresh contract. Instead the LP goes pooler -> helper (contract to
//   contract), and the whole money path (unwrap, burn, redeem, PSM, pay) is ONE
//   call on the helper (src/periphery/InvoicePaymentHelper.sol):
//     1. deploy InvoicePaymentHelper (owner = OWNER, every address immutable)
//     2. UniPoolerV2.rescueERC20(PhusdSusdsPair, helper, lp)
//     3. helper.execute(maxPhusdBurn, deadline):
//          a. LP -> pair, pair.burn(helper)             phUSD + sUSDS out
//          b. sUSDS out >= sUSDS.previewWithdraw(usds amount) (live), else revert
//          c. phUSD.burn(helper, all phUSD out)          <= maxPhusdBurn
//          d. sUSDS.withdraw(usds amount, helper, helper) exact assets
//          e. PSM.buyGem(RECIPIENT, INVOICE_USDC)        USDC lands on RECIPIENT
//          f. leftover sUSDS (the LP sizing buffer) -> UniPoolerV2
//          g. assert RECIPIENT USDC delta == INVOICE_USDC and the helper is empty
//   Between steps 2 and 3 the LP sits on the helper, which only OWNER can drive.
//   If step 3 ever fails, `helper.abort()` returns the LP (and any sUSDS) to
//   UniPoolerV2. Re-run with INVOICE_HELPER=<helper> to reuse it: deployment is
//   skipped and the rescue only tops the helper's LP up to the required amount.
//
// SAFETY PARAMETERS (source: owner, invoice-24/25 procedure)
//   - RECIPIENT and amount come from the owner per invoice; the script refuses a zero
//     recipient, OWNER or UniPoolerV2 as recipient, and a zero amount.
//   - PSM tout must be 0 (re-checked live) so exactly N USDC is paid for exactly N USDS;
//     any fee reverts rather than short-pays the invoice.
//   - LP is sized from live reserves at script time plus LP_BUFFER_BPS = 20
//     (covers the UniV2 feeTo mintFee dilution, rounding and sUSDS drift). The
//     leftover sUSDS returns to UniPoolerV2; the buffer's phUSD is burned too.
//   - Anti-sandwich: the burn is pro-rata, so manipulation that cuts the sUSDS side
//     by more than the ~20 bps buffer reverts (step b); maxPhusdBurn = quoted
//     phUSD out + 1% caps a manipulation in the other direction. Deadline 1h.
//   - Sanity cap: lp must be <= 10% of UniPoolerV2's LP holding.
//
// Run: INVOICE_RECIPIENT=0x… INVOICE_USDC=230000000 npm run pay-invoice-from-lp:preview
//      (mainnet fork, impersonates OWNER; asserts the deployer's balances are untouched)
//      INVOICE_RECIPIENT=0x… INVOICE_USDC=230000000 LEDGER_NOTE="invoice N: …" \
//        npm run pay-invoice-from-lp:broadcast
//      (the broadcast key ends with the tax-ledger recorder, which reads LEDGER_NOTE)
// Tests: test/PayInvoiceFromLP.fork.t.sol
// ============================================================================

import "@forge-std/Script.sol";
import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {InvoicePaymentHelper, IV2Pair, IPsm} from "../src/periphery/InvoicePaymentHelper.sol";

interface IUniPoolerV2Admin {
    function owner() external view returns (address);
    function pair() external view returns (address);
    function sUSDS() external view returns (address);
    function phUSD() external view returns (address);
    function rescueERC20(address token, address to, uint256 amount) external;
}

contract PayInvoiceFromLP is Script {
    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant UNI_POOLER_V2 = 0x56997ea45091CBc01DB8a09E60DEDB8b3706a3D2;
    address constant PAIR = 0x0b96b8ab66d40ba3C7501aa8C28Cdc37688F6F7f;
    address constant SUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD;
    address constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;
    address constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant SKY_PSM = 0xA188EEC8F81263234dA3622A406892F3D630f98c;

    uint256 constant LP_BUFFER_BPS = 20;
    uint256 constant PHUSD_CAP_BPS = 100;
    uint256 constant MAX_LP_SHARE_BPS = 1000;
    uint256 constant DEADLINE = 1 hours;

    IUniPoolerV2Admin constant pooler = IUniPoolerV2Admin(UNI_POOLER_V2);

    function run() external {
        pay(
            vm.envOr("INVOICE_RECIPIENT", address(0)),
            vm.envOr("INVOICE_USDC", uint256(0)),
            vm.envOr("INVOICE_HELPER", address(0))
        );
    }

    /// @param RECIPIENT    contractor receiving the USDC (INVOICE_RECIPIENT)
    /// @param PAYMENT_USDC amount in USDC base units (INVOICE_USDC)
    /// @param existing     helper to reuse after a failed execute, or address(0) (INVOICE_HELPER)
    function pay(address RECIPIENT, uint256 PAYMENT_USDC, address existing) public {
        require(block.chainid == 1, "mainnet only");

        // ---- Invoice inputs (owner-supplied per invoice; no defaults) ----
        require(RECIPIENT != address(0), "INVOICE_RECIPIENT unset");
        require(RECIPIENT != OWNER && RECIPIENT != UNI_POOLER_V2, "recipient is OWNER/protocol");
        require(PAYMENT_USDC > 0, "INVOICE_USDC unset");
        uint256 USDS_AMOUNT = PAYMENT_USDC * IPsm(SKY_PSM).to18ConversionFactor();
        console.log("invoice recipient         ", RECIPIENT);
        console.log("invoice USDC (6dp)        ", PAYMENT_USDC);

        // ---- Preflight (view only) ----
        require(pooler.owner() == OWNER, "UniPoolerV2 owner != OWNER");
        require(pooler.pair() == PAIR && pooler.sUSDS() == SUSDS && pooler.phUSD() == PHUSD, "pooler wiring");
        require(IERC4626(SUSDS).asset() == USDS, "sUSDS asset != USDS");
        require(IPsm(SKY_PSM).gem() == USDC && IPsm(SKY_PSM).usds() == USDS, "PSM wiring");
        require(IPsm(SKY_PSM).tout() == 0, "PSM tout != 0");
        require(IERC20(USDC).balanceOf(_pocket()) >= PAYMENT_USDC, "PSM pocket USDC < payment");

        (uint256 rS, uint256 rP) = _reserves();
        uint256 ts = IV2Pair(PAIR).totalSupply();
        uint256 needShares = IERC4626(SUSDS).previewWithdraw(USDS_AMOUNT);
        uint256 lpNeeded = _ceilDiv(needShares * ts, rS) * (10_000 + LP_BUFFER_BPS) / 10_000;
        uint256 poolerLp = IERC20(PAIR).balanceOf(UNI_POOLER_V2);
        require(lpNeeded <= poolerLp * MAX_LP_SHARE_BPS / 10_000, "lp > 10% of protocol LP");
        uint256 quotedPhusd = lpNeeded * rP / ts;
        uint256 maxPhusdBurn = quotedPhusd * (10_000 + PHUSD_CAP_BPS) / 10_000;

        console.log("sUSDS needed for USDS amt ", needShares);
        console.log("LP to withdraw            ", lpNeeded);
        console.log("UniPoolerV2 LP held       ", poolerLp);
        console.log("quoted phUSD to burn      ", quotedPhusd);
        console.log("maxPhusdBurn              ", maxPhusdBurn);

        uint256[5] memory ownerBefore = _ownerBalances();
        uint256 recipBefore = IERC20(USDC).balanceOf(RECIPIENT);
        uint256 phusdSupplyBefore = IERC20(PHUSD).totalSupply();
        uint256 poolerSusdsBefore = IERC20(SUSDS).balanceOf(UNI_POOLER_V2);

        bool isPreview = vm.envOr("PREVIEW_MODE", false);
        if (isPreview) vm.startPrank(OWNER);
        else vm.startBroadcast();

        // 1. Helper (reused when INVOICE_HELPER is set, e.g. after a failed execute).
        InvoicePaymentHelper helper;
        if (existing != address(0)) {
            helper = InvoicePaymentHelper(existing);
            require(helper.owner() == OWNER && !helper.done(), "INVOICE_HELPER unusable");
            require(
                helper.recipient() == RECIPIENT && helper.paymentUsdc() == PAYMENT_USDC
                    && helper.lpSource() == UNI_POOLER_V2 && helper.pair() == PAIR,
                "INVOICE_HELPER params"
            );
        } else {
            helper = new InvoicePaymentHelper(
                OWNER, PAIR, SUSDS, PHUSD, SKY_PSM, UNI_POOLER_V2, RECIPIENT, USDS_AMOUNT, PAYMENT_USDC
            );
        }

        // 2. LP pooler -> helper (contract to contract), topping up only what is missing.
        uint256 held = IERC20(PAIR).balanceOf(address(helper));
        if (held < lpNeeded) pooler.rescueERC20(PAIR, address(helper), lpNeeded - held);

        // 3. One call: unwrap, burn phUSD, redeem, PSM, pay, return surplus.
        uint256 paid = helper.execute(maxPhusdBurn, block.timestamp + DEADLINE);

        if (isPreview) vm.stopPrank();
        else vm.stopBroadcast();

        // ---- Post-conditions ----
        require(paid == PAYMENT_USDC, "paid != PAYMENT_USDC");
        require(IERC20(USDC).balanceOf(RECIPIENT) - recipBefore == PAYMENT_USDC, "recipient delta");
        require(helper.done(), "helper not done");
        uint256[5] memory ownerAfter = _ownerBalances();
        for (uint256 i; i < 5; ++i) {
            require(ownerAfter[i] == ownerBefore[i], "deployer token balance moved");
        }
        uint256 burned = phusdSupplyBefore - IERC20(PHUSD).totalSupply();
        require(burned > 0 && burned <= maxPhusdBurn, "phUSD burn out of bounds");
        uint256 returned = IERC20(SUSDS).balanceOf(UNI_POOLER_V2) - poolerSusdsBefore;

        console.log("helper                    ", address(helper));
        console.log("USDC paid to recipient    ", paid);
        console.log("phUSD burned              ", burned);
        console.log("sUSDS returned to pooler  ", returned);
        console.log("UniPoolerV2 LP after      ", IERC20(PAIR).balanceOf(UNI_POOLER_V2));
    }

    function _reserves() internal view returns (uint256 rS, uint256 rP) {
        (uint112 r0, uint112 r1,) = IV2Pair(PAIR).getReserves();
        (rS, rP) = IV2Pair(PAIR).token0() == SUSDS ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
    }

    /// LitePSM USDC pocket (DssLitePsm.pocket), via the wrapper's `psm()`.
    function _pocket() internal view returns (address) {
        (bool ok, bytes memory ret) = SKY_PSM.staticcall(abi.encodeWithSignature("psm()"));
        require(ok, "wrapper psm()");
        address lite = abi.decode(ret, (address));
        (ok, ret) = lite.staticcall(abi.encodeWithSignature("pocket()"));
        require(ok, "lite pocket()");
        return abi.decode(ret, (address));
    }

    function _ownerBalances() internal view returns (uint256[5] memory b) {
        address[5] memory toks = [PAIR, SUSDS, USDS, PHUSD, USDC];
        for (uint256 i; i < 5; ++i) {
            b[i] = IERC20(toks[i]).balanceOf(OWNER);
        }
    }

    function _ceilDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        return (a + b - 1) / b;
    }
}
