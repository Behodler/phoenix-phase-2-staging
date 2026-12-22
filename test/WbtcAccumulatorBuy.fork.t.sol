// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "@forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {UsdcToWbtcAccumulator} from "@yield-claim-nft/dispatchers/UsdcToWbtcAccumulator.sol";
import {WbtcAccumulatorBuy} from "../script/WbtcAccumulatorBuy.s.sol";
import {NudgeDiscountMainnetBase} from "../script/helpers/NudgeDiscountMainnetBase.sol";

/// @dev Runs `WbtcAccumulatorBuy` against a fork-deployed accumulator, with inputs, sender and mode injected through
///      its virtual readers (vm.setEnv is process-wide, so tests never use the env).
contract WbtcAccumulatorBuyHarness is WbtcAccumulatorBuy {
    address internal target;
    uint256 internal usdcIn;
    uint256 internal minOut;
    address internal sender;
    bool internal immutable preview;
    bool internal zeroBook;

    constructor(address target_, bool preview_) {
        target = target_;
        preview = preview_;
        sender = OWNER;
    }

    function setInputs(uint256 usdcIn_, uint256 minOut_) external {
        usdcIn = usdcIn_;
        minOut = minOut_;
    }

    function setSender(address s) external {
        sender = s;
    }

    /// @dev Story 158: the production resolver on a book whose step-lock keys are still zero placeholders.
    function setZeroBook(bool v) external {
        zeroBook = v;
    }

    function _bookStepLock(string memory key) internal view override returns (address) {
        if (zeroBook) return address(0);
        return super._bookStepLock(key);
    }

    /// @notice The script's own live quote (QuoterV2 is non-view, hence not `view`).
    function quote(uint256 usdcIn_) external returns (uint256) {
        return _quote(UsdcToWbtcAccumulator(target), usdcIn_);
    }

    /// @dev address(0) target = the production resolver (reads the real book).
    function _resolveAccumulator() internal view override returns (address) {
        if (target == address(0)) return super._resolveAccumulator();
        return target;
    }

    function _inputsFromEnv() internal view override returns (uint256, uint256, uint256) {
        return (usdcIn, minOut, 1800);
    }

    function _sender() internal view override returns (address) {
        return sender;
    }

    function _previewModeFromEnv() internal view override returns (bool) {
        return preview;
    }
}

/// @dev A hostile "router" on the real V3 factory: it delivers the WBTC to the accumulator as asked, but also credits
///      OWNER 1 wei of USDC. Proves the per-tx OWNER invariant is live (the script must refuse such a run).
contract OwnerCreditingRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    address public immutable factory;
    address public immutable owner_;

    constructor(address factory_, address ownerToCredit) {
        factory = factory_;
        owner_ = ownerToCredit;
    }

    function exactInputSingle(ExactInputSingleParams calldata p) external payable returns (uint256) {
        IERC20(p.tokenIn).transferFrom(msg.sender, address(this), p.amountIn);
        IERC20(p.tokenOut).transfer(p.recipient, p.amountOutMinimum);
        IERC20(p.tokenIn).transfer(owner_, 1);
        return p.amountOutMinimum;
    }
}

/**
 * @title WbtcAccumulatorBuyForkTest  (story 143, sprint step-lock)
 * @notice Deploys and wires a `UsdcToWbtcAccumulator` on a mainnet fork exactly as the step-lock cutover does (USDC,
 *         WBTC, SwapRouter v1, 0.3% tier, owner OWNER, OWNER an authorised buyer), funds it with USDC as index-5 mints
 *         would, and runs `WbtcAccumulatorBuy` with the floor derived from the script's own QuoterV2 quote. Asserts the
 *         buy (WBTC measured by delta, landing on the accumulator), OWNER unchanged, and every refusal. Skipped
 *         without RPC_MAINNET - a skip is NOT a pass.
 */
contract WbtcAccumulatorBuyForkTest is Test {
    uint256 constant FORK_BLOCK = 26_514_000; // == DeployMainnetStepLock.fork.t.sol
    address constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant UNI_V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564;
    address constant UNI_V3_FACTORY = 0x1F98431c8aD98523631AE4a59f267346ea31F984;
    uint256 constant FUNDED_USDC = 3_000e6; // ~270 index-5 mints at ~$11 each: a weekly batch

    UsdcToWbtcAccumulator acc;
    bool forked;

    function setUp() public {
        string memory rpc = vm.envOr("RPC_MAINNET", string(""));
        if (bytes(rpc).length == 0) rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc, FORK_BLOCK);
        forked = true;
        acc = new UsdcToWbtcAccumulator(USDC, WBTC, UNI_V3_ROUTER, 3000, OWNER);
        vm.prank(OWNER);
        acc.setAuthorizedBuyer(OWNER, true);
        deal(USDC, address(acc), FUNDED_USDC);
    }

    function _harness(bool preview) internal returns (WbtcAccumulatorBuyHarness h) {
        h = new WbtcAccumulatorBuyHarness(address(acc), preview);
    }

    function test_fork_buy_happyPath_wbtcByDelta_ownerUnchanged() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = IERC20(USDC).balanceOf(address(acc));
        uint256 q = h.quote(usdcIn);
        assertGt(q, 0, "quote");
        uint256 floor_ = (q * 9950) / 10000; // the helper's default 50 bps
        uint256 accWbtc0 = IERC20(WBTC).balanceOf(address(acc));
        uint256 ownerUsdc0 = IERC20(USDC).balanceOf(OWNER);
        uint256 ownerWbtc0 = IERC20(WBTC).balanceOf(OWNER);
        uint256 ownerEth0 = OWNER.balance;
        h.setInputs(usdcIn, floor_);
        h.run();
        uint256 delta = IERC20(WBTC).balanceOf(address(acc)) - accWbtc0;
        assertEq(h.lastWbtcOut(), delta, "out measured by the accumulator's WBTC delta");
        assertEq(delta, q, "no trade in between: delta == the QuoterV2 quote");
        assertGe(delta, floor_, "delta clears the floor");
        assertEq(h.lastQuote(), q, "script re-quoted the same value");
        assertEq(IERC20(USDC).balanceOf(address(acc)), 0, "all USDC sold");
        assertEq(IERC20(USDC).allowance(address(acc), UNI_V3_ROUTER), 0, "router allowance reset");
        assertEq(IERC20(USDC).balanceOf(OWNER), ownerUsdc0, "OWNER USDC unchanged");
        assertEq(IERC20(WBTC).balanceOf(OWNER), ownerWbtc0, "OWNER WBTC unchanged");
        assertEq(OWNER.balance, ownerEth0, "OWNER ETH unchanged");
    }

    function test_fork_partialBuy() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = FUNDED_USDC / 3;
        h.setInputs(usdcIn, (h.quote(usdcIn) * 9990) / 10000);
        h.run();
        assertEq(IERC20(USDC).balanceOf(address(acc)), FUNDED_USDC - usdcIn, "only usdcIn sold");
        assertGt(IERC20(WBTC).balanceOf(address(acc)), 0, "WBTC on the accumulator");
    }

    function test_fork_floorAtMaxTolerance_accepted() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = FUNDED_USDC;
        h.setInputs(usdcIn, (h.quote(usdcIn) * 9900) / 10000); // exactly the band edge (100 bps)
        h.run();
        assertGt(h.lastWbtcOut(), 0);
    }

    function test_fork_refuses_floorAboveQuote() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = FUNDED_USDC;
        h.setInputs(usdcIn, h.quote(usdcIn) + 1);
        vm.expectRevert(bytes("quote: MIN_WBTC_OUT_WEI above the live quote - pool moved, re-quote"));
        h.run();
    }

    function test_fork_refuses_floorBelowBand() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = FUNDED_USDC;
        uint256 q = h.quote(usdcIn);
        h.setInputs(usdcIn, (q * 9900) / 10000 - 1);
        vm.expectRevert(
            bytes("quote: MIN_WBTC_OUT_WEI more than MAX_TOLERANCE_BPS (1%) below the live quote - re-quote")
        );
        h.run();
    }

    function test_fork_refuses_zeroInputs() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        h.setInputs(0, 1);
        vm.expectRevert(bytes("input: USDC_IN_WEI unset or zero (quote with scripts/quote-wbtc-accumulator-buy.js)"));
        h.run();
        h.setInputs(1, 0);
        vm.expectRevert(bytes("input: MIN_WBTC_OUT_WEI unset or zero - refusing an unprotected swap"));
        h.run();
    }

    function test_fork_refuses_inputAboveBalance() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        h.setInputs(FUNDED_USDC + 1, 1);
        vm.expectRevert(bytes("preflight: USDC_IN_WEI exceeds the accumulator's USDC balance"));
        h.run();
    }

    function test_fork_refuses_emptyAccumulator() public {
        if (!forked) vm.skip(true);
        deal(USDC, address(acc), 0);
        WbtcAccumulatorBuyHarness h = _harness(true);
        h.setInputs(1, 1);
        vm.expectRevert(bytes("preflight: the accumulator holds 0 USDC - nothing to buy with"));
        h.run();
    }

    function test_fork_refuses_nonBuyerSender() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(false); // broadcast mode: the sender is the buyer
        h.setSender(makeAddr("notTheBuyer"));
        h.setInputs(1, 1);
        vm.expectRevert(bytes("preflight: sender is not an authorised buyer (authVersion)"));
        h.run();
    }

    function test_fork_refuses_deauthorisedOwner_killSwitch() public {
        if (!forked) vm.skip(true);
        vm.prank(OWNER);
        acc.incrementAuthVersion();
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = FUNDED_USDC;
        h.setInputs(usdcIn, (h.quote(usdcIn) * 9950) / 10000);
        vm.expectRevert(bytes("preflight: sender is not an authorised buyer (authVersion)"));
        h.run();
    }

    /// @dev The production resolver reads the real book's UsdcToWbtcAccumulator, which was deployed after FORK_BLOCK,
    ///      so at this block it has no code and the script refuses before any transaction.
    function test_fork_productionResolver_refusesWithoutCode() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = new WbtcAccumulatorBuyHarness(address(0), true); // the real book
        h.setInputs(1, 1);
        vm.expectRevert(bytes("preflight: UsdcToWbtcAccumulator has no code"));
        h.run();
    }

    /// @dev The production resolver on a book whose UsdcToWbtcAccumulator is a zero placeholder (injected: the real
    ///      key is filled since the step-lock broadcast).
    function test_fork_productionResolver_refusesZeroPlaceholder() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = new WbtcAccumulatorBuyHarness(address(0), true);
        h.setZeroBook(true);
        h.setInputs(1, 1);
        vm.expectRevert(
            bytes(
                "preflight: mainnet-addresses.ts UsdcToWbtcAccumulator is the zero placeholder - the step-lock cutover is not patched yet"
            )
        );
        h.run();
    }

    function test_fork_refuses_wrongOwner() public {
        if (!forked) vm.skip(true);
        acc = new UsdcToWbtcAccumulator(USDC, WBTC, UNI_V3_ROUTER, 3000, makeAddr("someoneElse"));
        deal(USDC, address(acc), FUNDED_USDC);
        WbtcAccumulatorBuyHarness h = _harness(true);
        h.setInputs(1, 1);
        vm.expectRevert(bytes("preflight: accumulator owner() != OWNER"));
        h.run();
    }

    function test_fork_ownerInvariant_tripsOnAnyCredit() public {
        if (!forked) vm.skip(true);
        WbtcAccumulatorBuyHarness h = _harness(true);
        uint256 usdcIn = FUNDED_USDC;
        uint256 q = h.quote(usdcIn);
        OwnerCreditingRouter evil = new OwnerCreditingRouter(UNI_V3_FACTORY, OWNER);
        deal(WBTC, address(evil), q);
        vm.prank(OWNER);
        acc.setRouter(address(evil));
        h.setInputs(usdcIn, (q * 9950) / 10000);
        vm.expectPartialRevert(NudgeDiscountMainnetBase.OwnerBalanceIncreased.selector);
        h.run();
    }
}
