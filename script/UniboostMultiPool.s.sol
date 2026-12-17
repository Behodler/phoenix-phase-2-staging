// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/Script.sol";
import "@forge-std/console.sol";

/**
 * @title UniboostMultiPool  (story 150 repointed it at MultiPoolerV2 and added the Bitcoin Buildup buy row)
 * @notice One owner transaction: `MultiPoolerV2.execute(PoolCall[] pools, BuyCall[] buys)` on the book's
 *         `MultiPoolerV2`, which forwards
 *           - one `Uniboost.pool(amountIn, minPairOut, minTargetOut, minLP)` per protocol-token NFT dispatcher
 *             (UniboostEYE / UniboostSCX / UniboostFLX = NFTMinter indices 1 / 2 / 3). Each Uniboost zaps its
 *             retained USDC: USDC -> WETH (its primeToPairPath), half the WETH -> target token, then addLiquidity
 *             on the target/WETH UniV2 pair. The LP stays on the Uniboost dispatcher (protocol-owned liquidity);
 *           - then (the BTC row) one `UsdcToWbtcAccumulator.buy(usdcIn, minWbtcOut, deadline)` on the Bitcoin
 *             Buildup dispatcher (NFTMinter index 5): the USDC its mints left on the accumulator is swapped for
 *             WBTC on Uniswap V3 (the accumulator's own router()/poolFee()) and the WBTC STAYS ON THE ACCUMULATOR.
 *         Nothing moves through OWNER: the tax-ledger row is gas only.
 *
 *         WHY THE SCRIPT QUOTES ITSELF (unlike unipooler:pool, which takes floors from scripts/quote-unipooler-pool.js).
 *         Uniboost has no on-chain quotePool, and its LP depends on the post-swap reserves, the UniV2 protocol fee
 *         mint and any transfer fee on the target token, none of which `cast call` can reproduce. All three rows also
 *         sell USDC into the SAME USDC/WETH pair in sequence, so a row's WETH quote depends on the rows before it.
 *         The script therefore runs the whole batch once on the fork (snapshot, prank MultiPoolerV2, row by row, each
 *         row's swap floors quoted with router.getAmountsOut at that row's simulated state), records each row's
 *         quotes and LP, reverts the snapshot, and sets every floor to quote * (10000 - TOLERANCE_BPS) / 10000.
 *         The BTC row is quoted with Uniswap QuoterV2 `quoteExactInputSingle(USDC, WBTC, amount, accumulator.poolFee(),
 *         0)` (book key `UniswapV3QuoterV2`) and its buy is simulated in the same snapshot (prank MultiPoolerV2,
 *         accumulator WBTC delta measured); its floor uses the same tolerance. The V3 USDC/WBTC pool shares no pool
 *         with the Uniboosts' V2 pairs, so the pool rows do not move its quote.
 *
 *         INPUTS (CLAUDE.md "Configuration Safety"):
 *           UNIBOOST_POOL_TOLERANCE_BPS  integer 1..100, default 50. Above 100 (1%) is refused. Applies to every row.
 *           UNIBOOST_POOL_EYE_USDC / _SCX_USDC / _FLX_USDC
 *                                        USDC (6dp) to pool per dispatcher, default the whole balance; 0 skips
 *                                        the row. More than the balance is refused.
 *           UNIBOOST_POOL_BTC_USDC       USDC (6dp) the accumulator sells for WBTC, default its whole balance; 0
 *                                        skips the BTC row. More than the balance is refused.
 *           UNIBOOST_POOL_BTC_MIN_USDC   dust threshold, default 10_000_000 (10 USDC, ~1 Bitcoin Buildup mint; the
 *                                        human's choice 2026-12-17). Below it the BTC row is SKIPPED (logged, not a
 *                                        revert). Must be >= 1 USDC: 0 is refused (no zero safety parameter).
 *         A pool row whose any floor rounds to 0 (dust) is SKIPPED, never sent with a zero floor. A BTC row whose
 *         floor rounds to 0 is refused. If every pool row AND the BTC row are skipped the script reverts: nothing to do.
 *
 *         CALLER. MultiPoolerV2.execute is onlyPooler; the script require()s MultiPoolerV2.owner() == pooler() ==
 *         OWNER, and per pool row that the Uniboost is NFTMinter.configs(i).dispatcher, is owned by OWNER, is not
 *         paused, has prime USDC, pair WETH, the V2 router, and authorizes MultiPoolerV2 (poolerAuthVersion ==
 *         authVersion). For the BTC row: NFTMinter.configs(5).dispatcher == book UsdcToWbtcAccumulator, owner OWNER,
 *         primeToken USDC, targetToken WBTC, buyerAuthVersion(MultiPoolerV2) == authVersion, and (mainnet) the
 *         accumulator's router on QuoterV2's Uniswap V3 factory with a pool for its fee tier.
 *         Kill switches: MultiPoolerV2.setPooler(address(0)); each Uniboost's incrementAuthVersion(); the
 *         accumulator's incrementAuthVersion() / setAuthorizedBuyer(MultiPoolerV2, false).
 *
 *         NO FUNDS TO THE LEDGER: OWNER's USDC and WBTC must be EXACTLY unchanged and its ETH must not rise, asserted
 *         right after the batch transaction (`_ownerInvariant`).
 *
 *         MAINNET WINDOW (story 150 -> 151). Until the human broadcasts phStaging2:151 and its patcher fills the book's
 *         `MultiPoolerV2`, the mainnet key is a zero placeholder and this script refuses to run. Use the standalone
 *         keys in that window (wbtc-accumulator:buy:* for the BTC buy; the old MultiPooler is still live but no key
 *         targets it any more), or broadcast 151 first. See docs/runbooks/uniboost-multipool.md.
 *
 *         CHAINS. Mainnet (1) reads server/deployments/mainnet-addresses.ts. ANVIL (31337) reads
 *         server/deployments/local-addresses.ts, takes OWNER to be the DeployMocks deployer (ANVIL_PRIVATE_KEY, default
 *         Foundry account 0), and SKIPS the router/QuoterV2 factory check, because the local V3 router and quoter are
 *         fixed-rate mocks with no factory. That relaxation is gated on `block.chainid == 31337` only.
 *
 * Preview:   npm run uniboost:multipool:preview        (PREVIEW_MODE=true, OWNER prank on a fork, nothing signed)
 * Local:     npm run uniboost:multipool:preview:local  (PREVIEW_MODE=true against the anvil at :8545, nothing signed)
 * Broadcast: npm run uniboost:multipool:broadcast      (Ledger m/44'/60'/46'/0/0, then the tax-ledger recorder)
 */

interface IUMPMultiPoolerV2 {
    struct PoolCall {
        address uniboost;
        uint256 amountIn;
        uint256 minPairOut;
        uint256 minTargetOut;
        uint256 minLP;
    }

    struct BuyCall {
        address accumulator;
        uint256 usdcIn;
        uint256 minWbtcOut;
        uint256 deadline;
    }

    function owner() external view returns (address);
    function pooler() external view returns (address);
    function execute(PoolCall[] calldata pools, BuyCall[] calldata buys) external;
}

interface IUMPUniboost {
    function owner() external view returns (address);
    function paused() external view returns (bool);
    function primeToken() external view returns (address);
    function pairToken() external view returns (address);
    function targetToken() external view returns (address);
    function targetPool() external view returns (address);
    function router() external view returns (address);
    function primeToPairPath() external view returns (address[] memory);
    function authVersion() external view returns (uint256);
    function poolerAuthVersion(address pooler) external view returns (uint256);
    function pool(uint256 amountIn, uint256 minPairOut, uint256 minTargetOut, uint256 minLP) external;
}

interface IUMPAccumulator {
    function owner() external view returns (address);
    function primeToken() external view returns (address);
    function targetToken() external view returns (address);
    function router() external view returns (address);
    function poolFee() external view returns (uint24);
    function authVersion() external view returns (uint256);
    function buyerAuthVersion(address buyer) external view returns (uint256);
    function buy(uint256 usdcIn, uint256 minWbtcOut, uint256 deadline) external returns (uint256 wbtcOut);
}

/// @dev Uniswap V3 QuoterV2. NOT view on mainnet: it simulates the swap and reverts internally, so it is a plain
///      call (never sent as a transaction: it runs outside the broadcast window).
interface IUMPQuoterV2 {
    struct QuoteExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    function factory() external view returns (address);

    function quoteExactInputSingle(QuoteExactInputSingleParams memory params)
        external
        returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate);
}

interface IUMPUniV3Router {
    function factory() external view returns (address);
}

interface IUMPUniV3Factory {
    function getPool(address a, address b, uint24 fee) external view returns (address);
}

interface IUMPRouter {
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
}

interface IUMPNFTMinter {
    function configs(uint256 index)
        external
        view
        returns (address dispatcher, uint256 price, uint256 growthBasisPoints, bool disabled);
}

interface IUMPERC20 {
    function balanceOf(address account) external view returns (uint256);
}

contract UniboostMultiPool is Script {
    uint256 public constant CHAIN_ID = 1;
    uint256 public constant ANVIL_CHAIN_ID = 31337;
    string public constant ADDRESS_BOOK = "server/deployments/mainnet-addresses.ts";
    string public constant LOCAL_ADDRESS_BOOK = "server/deployments/local-addresses.ts";

    /// @dev Mainnet OWNER EOA (Ledger m/44'/60'/46'/0/0); MultiPoolerV2 owner and pooler.
    address public constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address public constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F; // NFTMinter (V2)
    address public constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address public constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address public constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address public constant UNIV2_ROUTER = 0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D;
    /// @dev Foundry/anvil account 0 key: the DeployMocks deployer, i.e. OWNER on the local chain.
    uint256 internal constant ANVIL_DEFAULT_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    uint256 public constant DEFAULT_TOLERANCE_BPS = 50;
    /// @dev Loosest floor accepted: 1% below the simulated quote (same cap as unipooler:pool / buy-and-burn).
    uint256 public constant MAX_TOLERANCE_BPS = 100;

    /// @dev Bitcoin Buildup = NFTMinter index 5 (UsdcToWbtcAccumulator).
    uint256 public constant BTC_INDEX = 5;
    /// @dev Default BTC dust threshold: 10 USDC (~1 mint). The human's choice 2026-12-17.
    uint256 public constant DEFAULT_BTC_MIN_USDC = 10_000_000;
    /// @dev The lowest dust threshold accepted: 1 USDC. 0 would disable the guard entirely.
    uint256 public constant MIN_BTC_MIN_USDC = 1_000_000;
    /// @dev Swap deadline for the BTC buy, added to the block timestamp (same as wbtc-accumulator:buy).
    uint256 public constant DEADLINE_SECS = 1800;

    /// @dev Sentinel for "the dispatcher's whole USDC balance" (the env default).
    uint256 internal constant ALL = type(uint256).max;

    /// @dev The addresses the run resolves once, per chain.
    struct Net {
        string book;
        address owner;
        address nftMinter;
        address usdc;
        address weth;
        address wbtc;
        address v2Router;
        address quoter;
    }

    struct Row {
        string name;
        IUMPUniboost uniboost;
        address lp; // target/WETH UniV2 pair
        uint256 balance; // USDC on the dispatcher
        uint256 amountIn;
        uint256 pairQuote;
        uint256 targetQuote;
        uint256 lpQuote;
        bool included;
    }

    struct Btc {
        IUMPAccumulator acc;
        uint256 balance; // USDC on the accumulator
        uint256 amountIn; // 0 = row skipped before quoting
        uint256 quote; // QuoterV2 quote
        uint256 simOut; // simulated WBTC delta
        uint256 minOut;
        bool included;
    }

    struct Before {
        uint256 ownerUsdc;
        uint256 ownerWbtc;
        uint256 ownerEth;
        uint256 accUsdc;
        uint256 accWbtc;
    }

    /// @dev Results, read by the fork tests.
    uint256 public lastPoolCount;
    uint256 public lastBtcWbtcOut;
    bool public lastBtcIncluded;

    function run() external {
        console.log("=================================================");
        console.log("  MultiPoolerV2.execute() - Uniboost EYE/SCX/FLX + Bitcoin Buildup buy");
        console.log("=================================================");
        require(
            block.chainid == CHAIN_ID || block.chainid == ANVIL_CHAIN_ID,
            "Wrong chain ID - expected Mainnet (1) or anvil (31337)"
        );

        bool isPreview = _previewModeFromEnv();
        console.log(isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed)" : "Mode: BROADCAST (Ledger)");

        uint256 tol = _toleranceFromEnv();
        require(tol >= 1 && tol <= MAX_TOLERANCE_BPS, "input: UNIBOOST_POOL_TOLERANCE_BPS must be 1..100");
        (uint256 btcRequested, uint256 btcMin) = _btcFromEnv();
        require(btcMin >= MIN_BTC_MIN_USDC, "input: UNIBOOST_POOL_BTC_MIN_USDC must be >= 1 USDC (1000000)");

        Net memory net = _net();
        IUMPMultiPoolerV2 mp = IUMPMultiPoolerV2(_resolveMultiPoolerV2(net.book));
        require(mp.owner() == net.owner, "preflight: MultiPoolerV2 owner is not OWNER");
        require(mp.pooler() == net.owner, "preflight: MultiPoolerV2.pooler() is not OWNER");

        (uint256 aEye, uint256 aScx, uint256 aFlx) = _amountsFromEnv();
        Row[] memory rows = new Row[](3);
        rows[0] = _row(net, "EYE", 1, address(mp), aEye);
        rows[1] = _row(net, "SCX", 2, address(mp), aScx);
        rows[2] = _row(net, "FLX", 3, address(mp), aFlx);
        Btc memory btc = _btcRow(net, address(mp), btcRequested, btcMin);

        _simulate(net, rows, btc, address(mp), tol);

        (IUMPMultiPoolerV2.PoolCall[] memory calls, uint256[] memory lpBefore) = _buildPoolCalls(rows, tol);
        IUMPMultiPoolerV2.BuyCall[] memory buys = _buildBuyCalls(btc);
        require(calls.length > 0 || buys.length > 0, "preflight: nothing to pool or buy - every row skipped");
        console.log("  tolerance (bps)    :", tol);

        Before memory b = _before(net, btc);
        if (isPreview) {
            vm.startPrank(net.owner);
        } else {
            vm.startBroadcast();
        }
        mp.execute(calls, buys);
        if (isPreview) {
            vm.stopPrank();
        } else {
            vm.stopBroadcast();
        }
        // NO FUNDS TO THE LEDGER: asserted right after the (only) transaction, before anything else.
        _ownerInvariant(net, b);

        _checkPools(net, calls, lpBefore, rows);
        _checkBtc(net, btc, b, address(mp));
        lastPoolCount = calls.length;
        lastBtcIncluded = btc.included;
        console.log("OK: pooled", calls.length, "Uniboost dispatcher(s) in one MultiPoolerV2 tx; LP stays on each");
        if (btc.included) console.log("OK: Bitcoin Buildup bought WBTC (stays on the accumulator):", lastBtcWbtcOut);
        if (isPreview) {
            console.log("PREVIEW: nothing broadcast. Run uniboost:multipool:broadcast with the Ledger.");
        }
    }

    // ---------------------------------------------------------------------------------------------- network

    function _net() internal view returns (Net memory n) {
        if (block.chainid == CHAIN_ID) {
            n.book = _addressBook();
            n.owner = OWNER;
            n.nftMinter = NFT_MINTER;
            n.usdc = USDC;
            n.weth = WETH;
            n.wbtc = WBTC;
            n.v2Router = UNIV2_ROUTER;
        } else {
            // ANVIL (31337) ONLY: every address comes from the generated local book; OWNER is the DeployMocks
            // deployer. WETH9 is not a book key (extract-addresses drops the UniV2 backing stack), so it is read
            // from UniboostEYE.pairToken() and every row is then required to share it.
            n.book = _localAddressBook();
            n.owner = vm.addr(vm.envOr("ANVIL_PRIVATE_KEY", ANVIL_DEFAULT_KEY));
            n.nftMinter = _requireBook(n.book, "NFTMinter");
            n.usdc = _requireBook(n.book, "USDC");
            n.wbtc = _requireBook(n.book, "WBTC");
            n.v2Router = _requireBook(n.book, "UniswapV2Router");
            n.weth = IUMPUniboost(_requireBook(n.book, "UniboostEYE")).pairToken();
        }
        n.quoter = _requireBook(n.book, "UniswapV3QuoterV2");
        require(n.quoter.code.length > 0, "preflight: UniswapV3QuoterV2 has no code");
    }

    // ---------------------------------------------------------------------------------------------- building

    function _row(Net memory net, string memory name, uint256 index, address mp, uint256 requested)
        internal
        view
        returns (Row memory r)
    {
        string memory key = string.concat("Uniboost", name);
        IUMPUniboost u = IUMPUniboost(_bookAddress(net.book, key));
        require(address(u) != address(0), string.concat("preflight: address book ", key, " missing or zero"));
        (address d,,,) = IUMPNFTMinter(net.nftMinter).configs(index);
        require(d == address(u), string.concat("preflight: ", key, " is not the live NFTMinter dispatcher"));
        require(u.owner() == net.owner, string.concat("preflight: ", key, " owner is not OWNER"));
        require(!u.paused(), string.concat("preflight: ", key, " is paused"));
        require(u.primeToken() == net.usdc, string.concat("preflight: ", key, " prime is not USDC"));
        require(u.pairToken() == net.weth, string.concat("preflight: ", key, " pair token is not WETH"));
        require(u.router() == net.v2Router, string.concat("preflight: ", key, " router is not UniV2 Router02"));
        require(
            u.poolerAuthVersion(mp) == u.authVersion(),
            string.concat("preflight: ", key, " does not authorize MultiPoolerV2")
        );

        r.name = name;
        r.uniboost = u;
        r.lp = u.targetPool();
        r.balance = IUMPERC20(net.usdc).balanceOf(address(u));
        if (requested == ALL) {
            r.amountIn = r.balance;
        } else {
            require(requested <= r.balance, string.concat("input: UNIBOOST_POOL_", name, "_USDC exceeds the balance"));
            r.amountIn = requested;
        }
    }

    /// @dev The Bitcoin Buildup row. Preflight always runs (a mis-wired accumulator is refused even when the row is
    ///      skipped); the amount is then resolved, and a row below the dust threshold is skipped with a log line.
    function _btcRow(Net memory net, address mp, uint256 requested, uint256 minUsdc)
        internal
        view
        returns (Btc memory btc)
    {
        IUMPAccumulator acc = IUMPAccumulator(_requireBook(net.book, "UsdcToWbtcAccumulator"));
        (address d,,,) = IUMPNFTMinter(net.nftMinter).configs(BTC_INDEX);
        require(d == address(acc), "preflight: UsdcToWbtcAccumulator is not the live NFTMinter index-5 dispatcher");
        require(address(acc).code.length > 0, "preflight: UsdcToWbtcAccumulator has no code");
        require(acc.owner() == net.owner, "preflight: UsdcToWbtcAccumulator owner is not OWNER");
        require(acc.primeToken() == net.usdc, "preflight: UsdcToWbtcAccumulator primeToken is not USDC");
        require(acc.targetToken() == net.wbtc, "preflight: UsdcToWbtcAccumulator targetToken is not WBTC");
        require(
            acc.buyerAuthVersion(mp) == acc.authVersion(),
            "preflight: UsdcToWbtcAccumulator does not authorize MultiPoolerV2 as buyer"
        );
        _preflightRoute(net, acc);

        btc.acc = acc;
        btc.balance = IUMPERC20(net.usdc).balanceOf(address(acc));
        uint256 amount = btc.balance;
        if (requested != ALL) {
            require(requested <= btc.balance, "input: UNIBOOST_POOL_BTC_USDC exceeds the balance");
            amount = requested;
        }
        if (amount == 0) {
            console.log("  BTC: SKIPPED (amount 0)");
        } else if (amount < minUsdc) {
            console.log("  BTC: SKIPPED (below UNIBOOST_POOL_BTC_MIN_USDC) - USDC waiting on the accumulator:", amount);
        } else {
            btc.amountIn = amount;
        }
    }

    /// @dev Port of WbtcAccumulatorBuy._preflight's route checks: the accumulator's router must sit on the same
    ///      Uniswap V3 factory as QuoterV2 (else the quote is not for the route the buy takes) and a pool must exist
    ///      for its fee tier. ANVIL (31337) skips both: the local V3 router and quoter are fixed-rate mocks with no
    ///      factory, and the mock quoter reads the mock router's own rate, so they cannot disagree.
    function _preflightRoute(Net memory net, IUMPAccumulator acc) internal view {
        address router = acc.router();
        require(router.code.length > 0, "preflight: accumulator router has no code");
        if (block.chainid == ANVIL_CHAIN_ID) return;
        address factory = IUMPQuoterV2(net.quoter).factory();
        require(
            IUMPUniV3Router(router).factory() == factory,
            "preflight: accumulator router is not on QuoterV2's Uniswap V3 factory - cannot quote its route"
        );
        require(
            IUMPUniV3Factory(factory).getPool(net.usdc, net.wbtc, acc.poolFee()) != address(0),
            "preflight: no Uniswap V3 USDC/WBTC pool for the accumulator's poolFee"
        );
    }

    /// @dev Runs the batch row by row on the fork exactly as MultiPoolerV2 would (pranking it as the caller): pool
    ///      rows first, quoting each row's swap legs at that row's simulated state with the router's own math and
    ///      measuring its LP; then the BTC row, quoted with QuoterV2 and bought at the quote, measuring the
    ///      accumulator's WBTC delta. Then reverts every state change. Passing the exact quotes as floors proves they
    ///      are reachable.
    function _simulate(Net memory net, Row[] memory rows, Btc memory btc, address mp, uint256 tol) internal {
        uint256 snap = vm.snapshotState();
        for (uint256 i; i < rows.length; i++) {
            _simulateRow(net, rows[i], mp);
        }
        if (btc.amountIn > 0) {
            btc.quote = _quote(net, btc.acc, btc.amountIn);
            require(btc.quote > 0, "quote: QuoterV2 quote for the BTC row is zero");
            btc.minOut = _floor(btc.quote, tol);
            require(btc.minOut > 0, "quote: BTC row floor rounds to 0 - refusing an unprotected swap");
            uint256 wbtcBefore = IUMPERC20(net.wbtc).balanceOf(address(btc.acc));
            vm.prank(mp);
            btc.acc.buy(btc.amountIn, btc.quote, vm.getBlockTimestamp() + DEADLINE_SECS);
            btc.simOut = IUMPERC20(net.wbtc).balanceOf(address(btc.acc)) - wbtcBefore;
            require(btc.simOut >= btc.minOut, "simulate: BTC buy delivered less than its floor");
            btc.included = true;
        }
        require(vm.revertToState(snap), "simulate: snapshot revert failed");
    }

    function _simulateRow(Net memory net, Row memory r, address mp) internal {
        if (r.amountIn == 0) return;
        IUMPUniboost u = r.uniboost;
        address[] memory p1 = u.primeToPairPath();
        uint256[] memory o1 = IUMPRouter(net.v2Router).getAmountsOut(r.amountIn, p1);
        r.pairQuote = o1[o1.length - 1];
        uint256 half = (IUMPERC20(net.weth).balanceOf(address(u)) + r.pairQuote) / 2;
        if (half > 0) {
            address[] memory p2 = new address[](2);
            p2[0] = net.weth;
            p2[1] = u.targetToken();
            uint256[] memory o2 = IUMPRouter(net.v2Router).getAmountsOut(half, p2);
            r.targetQuote = o2[1];
        }
        if (r.pairQuote == 0 || r.targetQuote == 0) return; // dust: skipped by the caller
        uint256 lpBefore = IUMPERC20(r.lp).balanceOf(address(u));
        vm.prank(mp);
        u.pool(r.amountIn, r.pairQuote, r.targetQuote, 0);
        r.lpQuote = IUMPERC20(r.lp).balanceOf(address(u)) - lpBefore;
    }

    function _buildPoolCalls(Row[] memory rows, uint256 tol)
        internal
        view
        returns (IUMPMultiPoolerV2.PoolCall[] memory calls, uint256[] memory lpBefore)
    {
        uint256 n;
        for (uint256 i; i < rows.length; i++) {
            Row memory r = rows[i];
            if (r.amountIn == 0) {
                console.log(string.concat("  ", r.name, ": SKIPPED (amount 0)"));
            } else if (_floor(r.pairQuote, tol) == 0 || _floor(r.targetQuote, tol) == 0 || _floor(r.lpQuote, tol) == 0)
            {
                console.log(string.concat("  ", r.name, ": SKIPPED (dust - a floor rounds to 0)"), r.amountIn);
            } else {
                r.included = true;
                n++;
            }
        }
        calls = new IUMPMultiPoolerV2.PoolCall[](n);
        lpBefore = new uint256[](n);
        uint256 k;
        for (uint256 i; i < rows.length; i++) {
            Row memory r = rows[i];
            if (!r.included) continue;
            calls[k] = IUMPMultiPoolerV2.PoolCall({
                uniboost: address(r.uniboost),
                amountIn: r.amountIn,
                minPairOut: _floor(r.pairQuote, tol),
                minTargetOut: _floor(r.targetQuote, tol),
                minLP: _floor(r.lpQuote, tol)
            });
            lpBefore[k] = IUMPERC20(r.lp).balanceOf(address(r.uniboost));
            console.log(string.concat("  --- ", r.name, " ---"));
            console.log("  Uniboost           :", address(r.uniboost));
            console.log("  target pair (LP)   :", r.lp);
            console.log("  USDC balance       :", r.balance);
            console.log("  amountIn (USDC)    :", r.amountIn);
            console.log("  quote WETH out     :", r.pairQuote);
            console.log("  quote target out   :", r.targetQuote);
            console.log("  sim LP minted      :", r.lpQuote);
            console.log("  minPairOut         :", calls[k].minPairOut);
            console.log("  minTargetOut       :", calls[k].minTargetOut);
            console.log("  minLP              :", calls[k].minLP);
            k++;
        }
    }

    function _buildBuyCalls(Btc memory btc) internal view returns (IUMPMultiPoolerV2.BuyCall[] memory buys) {
        if (!btc.included) return new IUMPMultiPoolerV2.BuyCall[](0);
        buys = new IUMPMultiPoolerV2.BuyCall[](1);
        buys[0] = IUMPMultiPoolerV2.BuyCall({
            accumulator: address(btc.acc),
            usdcIn: btc.amountIn,
            minWbtcOut: btc.minOut,
            deadline: vm.getBlockTimestamp() + DEADLINE_SECS
        });
        console.log("  --- BTC (Bitcoin Buildup, index 5) ---");
        console.log("  accumulator        :", address(btc.acc));
        console.log("  router / poolFee   :", btc.acc.router(), uint256(btc.acc.poolFee()));
        console.log("  USDC balance       :", btc.balance);
        console.log("  usdcIn             :", btc.amountIn);
        console.log("  QuoterV2 WBTC quote:", btc.quote);
        console.log("  sim WBTC out       :", btc.simOut);
        console.log("  minWbtcOut         :", btc.minOut);
    }

    // ---------------------------------------------------------------------------------------------- checks

    function _before(Net memory net, Btc memory btc) internal view returns (Before memory b) {
        b.ownerUsdc = IUMPERC20(net.usdc).balanceOf(net.owner);
        b.ownerWbtc = IUMPERC20(net.wbtc).balanceOf(net.owner);
        b.ownerEth = net.owner.balance;
        b.accUsdc = IUMPERC20(net.usdc).balanceOf(address(btc.acc));
        b.accWbtc = IUMPERC20(net.wbtc).balanceOf(address(btc.acc));
    }

    /// @notice The per-tx OWNER invariant: OWNER's USDC and WBTC EXACTLY unchanged, and no ETH credited to it (gas
    ///         can only lower it; MultiPoolerV2 has no payable surface).
    function _ownerInvariant(Net memory net, Before memory b) internal view {
        require(IUMPERC20(net.usdc).balanceOf(net.owner) == b.ownerUsdc, "owner invariant: OWNER USDC balance changed");
        require(IUMPERC20(net.wbtc).balanceOf(net.owner) == b.ownerWbtc, "owner invariant: OWNER WBTC balance changed");
        require(net.owner.balance <= b.ownerEth, "owner invariant: OWNER ETH balance rose");
    }

    function _checkPools(
        Net memory net,
        IUMPMultiPoolerV2.PoolCall[] memory calls,
        uint256[] memory lpBefore,
        Row[] memory rows
    ) internal view {
        uint256 k;
        for (uint256 i; i < rows.length; i++) {
            if (!rows[i].included) continue;
            IUMPUniboost u = IUMPUniboost(calls[k].uniboost);
            uint256 lpAfter = IUMPERC20(u.targetPool()).balanceOf(address(u));
            uint256 usdcAfter = IUMPERC20(net.usdc).balanceOf(address(u));
            require(lpAfter >= lpBefore[k] + calls[k].minLP, "post: a Uniboost's LP rose by less than its minLP");
            // `>=` not `==`: an NFT mint dispatching USDC into the Uniboost mid-run would raise the balance.
            require(usdcAfter >= rows[i].balance - calls[k].amountIn, "post: a Uniboost spent more than amountIn USDC");
            console.log("  LP minted          :", address(u), lpAfter - lpBefore[k]);
            k++;
        }
    }

    function _checkBtc(Net memory net, Btc memory btc, Before memory b, address mp) internal {
        require(IUMPERC20(net.usdc).balanceOf(mp) == 0, "post: MultiPoolerV2 holds USDC");
        require(IUMPERC20(net.wbtc).balanceOf(mp) == 0, "post: MultiPoolerV2 holds WBTC");
        if (!btc.included) return;
        uint256 wbtcNow = IUMPERC20(net.wbtc).balanceOf(address(btc.acc));
        uint256 usdcNow = IUMPERC20(net.usdc).balanceOf(address(btc.acc));
        require(wbtcNow >= b.accWbtc + btc.minOut, "post: accumulator WBTC rose by less than the floor");
        require(usdcNow == b.accUsdc - btc.amountIn, "post: accumulator USDC did not fall by exactly usdcIn");
        lastBtcWbtcOut = wbtcNow - b.accWbtc;
        console.log("  WBTC bought (delta):", lastBtcWbtcOut);
        console.log("  accumulator USDC   :", usdcNow);
        console.log("  accumulator WBTC   :", wbtcNow);
    }

    // ---------------------------------------------------------------------------------------------- helpers

    function _quote(Net memory net, IUMPAccumulator acc, uint256 usdcIn) internal returns (uint256 out) {
        (out,,,) = IUMPQuoterV2(net.quoter)
            .quoteExactInputSingle(
                IUMPQuoterV2.QuoteExactInputSingleParams({
                    tokenIn: net.usdc, tokenOut: net.wbtc, amountIn: usdcIn, fee: acc.poolFee(), sqrtPriceLimitX96: 0
                })
            );
    }

    function _floor(uint256 quote, uint256 tol) internal pure returns (uint256) {
        return (quote * (10000 - tol)) / 10000;
    }

    function _requireBook(string memory book, string memory key) internal pure returns (address a) {
        a = _bookAddress(book, key);
        require(a != address(0), string.concat("preflight: address book ", key, " missing or zero"));
    }

    /// @dev The address literal of `key` in the address book, or address(0) when absent. Same reader as
    ///      UniPoolerPool.s.sol (uncommented top-level `\n  <key>: "0x..."` entries only).
    function _bookAddress(string memory book, string memory key) internal pure returns (address) {
        string memory needle = string.concat("\n  ", key, ": \"");
        uint256 at = vm.indexOf(book, needle);
        if (at == type(uint256).max) return address(0);
        bytes memory src = bytes(book);
        uint256 start = at + bytes(needle).length;
        require(src.length >= start + 42, string.concat("address book: truncated entry for ", key));
        bytes memory lit = new bytes(42);
        for (uint256 i; i < 42; i++) {
            lit[i] = src[start + i];
        }
        return vm.parseAddress(string(lit));
    }

    // ------------------------------------------------------------------------------------- I/O seams (virtual)

    /// @dev The ONE resolver of MultiPoolerV2. Refuses the zero placeholder (mainnet, before phStaging2:151 is
    ///      broadcast and patched). `virtual` so a fork harness can point it at a fork-deployed MultiPoolerV2.
    function _resolveMultiPoolerV2(string memory book) internal view virtual returns (address mp) {
        mp = _bookAddress(book, "MultiPoolerV2");
        require(
            mp != address(0),
            "preflight: address book MultiPoolerV2 is the zero placeholder - broadcast phStaging2:151 (btc-batch-multipool) first"
        );
        require(mp.code.length > 0, "preflight: MultiPoolerV2 has no code");
    }

    function _addressBook() internal view virtual returns (string memory) {
        return vm.readFile(ADDRESS_BOOK);
    }

    function _localAddressBook() internal view virtual returns (string memory) {
        return vm.readFile(LOCAL_ADDRESS_BOOK);
    }

    function _toleranceFromEnv() internal view virtual returns (uint256) {
        return vm.envOr("UNIBOOST_POOL_TOLERANCE_BPS", DEFAULT_TOLERANCE_BPS);
    }

    function _amountsFromEnv() internal view virtual returns (uint256 eye, uint256 scx, uint256 flx) {
        eye = vm.envOr("UNIBOOST_POOL_EYE_USDC", ALL);
        scx = vm.envOr("UNIBOOST_POOL_SCX_USDC", ALL);
        flx = vm.envOr("UNIBOOST_POOL_FLX_USDC", ALL);
    }

    function _btcFromEnv() internal view virtual returns (uint256 amount, uint256 minUsdc) {
        amount = vm.envOr("UNIBOOST_POOL_BTC_USDC", ALL);
        minUsdc = vm.envOr("UNIBOOST_POOL_BTC_MIN_USDC", DEFAULT_BTC_MIN_USDC);
    }

    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }
}
