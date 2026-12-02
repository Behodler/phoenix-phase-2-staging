// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// Promoted unchanged from the Temp scratchpad that paid invoices 24 and 25 (2026-11-27,
// 2026-12-02; invoice 25 helper 0x7ad0…1729). Driven by script/PayInvoiceFromLP.s.sol.

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

interface IV2Pair {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function totalSupply() external view returns (uint256);
    function getReserves() external view returns (uint112, uint112, uint32);
    function burn(address to) external returns (uint256 amount0, uint256 amount1);
}

interface IPsm {
    function buyGem(address usr, uint256 gemAmt) external returns (uint256 usdsInWad);
    function tout() external view returns (uint256);
    function to18ConversionFactor() external view returns (uint256);
    function gem() external view returns (address);
    function usds() external view returns (address);
}

interface IPhusdBurn {
    function burn(address holder, uint256 amount) external;
}

/// @notice One-shot: turns the phUSD/sUSDS LP it holds into an exact USDC payment to `recipient`,
///         burning the phUSD side and returning surplus sUSDS to `lpSource`. Every address and
///         amount is immutable; only `owner` can execute or abort.
contract InvoicePaymentHelper {
    using SafeERC20 for IERC20;

    address public immutable owner;
    address public immutable pair;
    address public immutable sUSDS;
    address public immutable usds;
    address public immutable phUSD;
    address public immutable psm;
    address public immutable usdc;
    address public immutable lpSource;
    address public immutable recipient;
    uint256 public immutable usdsAmount;
    uint256 public immutable paymentUsdc;
    bool public done;

    error NotOwner();
    error AlreadyDone();
    error Expired();
    error NoLP();
    error FeeNonZero(uint256 tout);
    error InsufficientSUSDS(uint256 out, uint256 needed);
    error TooMuchPhUSD(uint256 out, uint256 maxBurn);
    error PaymentMismatch(uint256 received, uint256 expected);
    error Residual(address token, uint256 amount);

    event InvoicePaid(
        address indexed recipient, uint256 usdcPaid, uint256 lpBurned, uint256 phusdBurned, uint256 susdsReturned
    );
    event Aborted(uint256 lpReturned, uint256 susdsReturned);

    constructor(
        address owner_,
        address pair_,
        address sUSDS_,
        address phUSD_,
        address psm_,
        address lpSource_,
        address recipient_,
        uint256 usdsAmount_,
        uint256 paymentUsdc_
    ) {
        owner = owner_;
        pair = pair_;
        sUSDS = sUSDS_;
        usds = IERC4626(sUSDS_).asset();
        phUSD = phUSD_;
        psm = psm_;
        usdc = IPsm(psm_).gem();
        lpSource = lpSource_;
        recipient = recipient_;
        usdsAmount = usdsAmount_;
        paymentUsdc = paymentUsdc_;
        require(IPsm(psm_).usds() == usds, "psm usds != sUSDS asset");
        require(usdsAmount_ == paymentUsdc_ * IPsm(psm_).to18ConversionFactor(), "usds/usdc amounts differ");
        // FlaxToken.burn spends msg.sender's allowance over `holder`, even when holder == msg.sender
        // (precedent: AntimatterPoolSeeder constructor).
        IERC20(phUSD_).forceApprove(address(this), type(uint256).max);
    }

    function execute(uint256 maxPhusdBurn, uint256 deadline) external returns (uint256 usdcPaid) {
        if (msg.sender != owner) revert NotOwner();
        if (done) revert AlreadyDone();
        if (block.timestamp > deadline) revert Expired();
        uint256 tout = IPsm(psm).tout();
        if (tout != 0) revert FeeNonZero(tout);

        // a. Unwrap all LP held here.
        uint256 lp = IERC20(pair).balanceOf(address(this));
        if (lp == 0) revert NoLP();
        IERC20(pair).safeTransfer(pair, lp);
        IV2Pair(pair).burn(address(this));
        uint256 susdsOut = IERC20(sUSDS).balanceOf(address(this));
        uint256 phusdOut = IERC20(phUSD).balanceOf(address(this));

        // b. Enough sUSDS for exactly `usdsAmount` USDS, at the live share price.
        uint256 needed = IERC4626(sUSDS).previewWithdraw(usdsAmount);
        if (susdsOut < needed) revert InsufficientSUSDS(susdsOut, needed);

        // c. Burn the whole phUSD side.
        if (phusdOut > maxPhusdBurn) revert TooMuchPhUSD(phusdOut, maxPhusdBurn);
        IPhusdBurn(phUSD).burn(address(this), phusdOut);

        // d. Redeem exactly `usdsAmount` USDS.
        IERC4626(sUSDS).withdraw(usdsAmount, address(this), address(this));

        // e. USDS -> USDC at the PSM, delivered straight to the recipient (tout == 0: 1:1).
        uint256 before = IERC20(usdc).balanceOf(recipient);
        IERC20(usds).forceApprove(psm, usdsAmount);
        IPsm(psm).buyGem(recipient, paymentUsdc);
        IERC20(usds).forceApprove(psm, 0);
        usdcPaid = IERC20(usdc).balanceOf(recipient) - before;
        if (usdcPaid != paymentUsdc) revert PaymentMismatch(usdcPaid, paymentUsdc);

        // f. Surplus sUSDS (the sizing buffer) back to the protocol's pooler.
        uint256 surplus = IERC20(sUSDS).balanceOf(address(this));
        if (surplus > 0) IERC20(sUSDS).safeTransfer(lpSource, surplus);

        // g. Nothing may remain here.
        _requireEmpty();
        done = true;
        emit InvoicePaid(recipient, usdcPaid, lp, phusdOut, surplus);
    }

    /// @notice Escape hatch: return any LP and sUSDS held here to the pooler.
    function abort() external {
        if (msg.sender != owner) revert NotOwner();
        uint256 lp = IERC20(pair).balanceOf(address(this));
        uint256 s = IERC20(sUSDS).balanceOf(address(this));
        if (lp > 0) IERC20(pair).safeTransfer(lpSource, lp);
        if (s > 0) IERC20(sUSDS).safeTransfer(lpSource, s);
        emit Aborted(lp, s);
    }

    function _requireEmpty() internal view {
        address[5] memory toks = [pair, sUSDS, usds, phUSD, usdc];
        for (uint256 i; i < toks.length; ++i) {
            uint256 b = IERC20(toks[i]).balanceOf(address(this));
            if (b != 0) revert Residual(toks[i], b);
        }
    }
}
