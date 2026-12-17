// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/Script.sol";
import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {ITokenMinterV2} from "@yield-claim-nft/interfaces/ITokenMinterV2.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";

/// @dev The read/write surface of the live Uniboost dispatchers this cutover touches.
interface IBBMUniboost {
    function owner() external view returns (address);
    function paused() external view returns (bool);
    function authVersion() external view returns (uint256);
    function poolerAuthVersion(address pooler) external view returns (uint256);
    function setAuthorizedPooler(address pooler, bool authorized) external;
}

/// @dev The read/write surface of the live index-5 UsdcToWbtcAccumulator.
interface IBBMAccumulator {
    function owner() external view returns (address);
    function primeToken() external view returns (address);
    function targetToken() external view returns (address);
    function authVersion() external view returns (uint256);
    function buyerAuthVersion(address buyer) external view returns (uint256);
    function setAuthorizedBuyer(address buyer, bool authorized) external;
}

/// @dev The read/write surface of the old (V1) MultiPooler.
interface IBBMOldMultiPooler {
    function owner() external view returns (address);
    function pooler() external view returns (address);
    function setPooler(address newPooler) external;
}

/// @dev The NFTMinterV2 views this cutover reads.
interface IBBMNFTMinter {
    function owner() external view returns (address);
    function nextIndex() external view returns (uint256);
    function configs(uint256 index)
        external
        view
        returns (address dispatcher, uint256 price, uint256 growthBasisPoints, bool disabled);
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

/// @dev PauserV2's registration view.
interface IBBMPauserV2 {
    function isRegistered(address c) external view returns (bool);
}

/**
 * @title BtcBatchMultipoolMainnetBase
 * @notice Shared constants, address-book reader and progress reader of the btc-batch-multipool mainnet cutover
 *         (phStaging2:151) and its verifier. Every address is pinned here AND cross-checked against the hand-maintained
 *         book `server/deployments/mainnet-addresses.ts` (CLAUDE.md "Configuration Safety": nothing is defaulted).
 *         Source of each pin: the book at the story-150 head (block 26,645,635 reads recorded in the story).
 */
abstract contract BtcBatchMultipoolMainnetBase is Script {
    uint256 internal constant CHAIN_ID = 1;
    string internal constant NETWORK_NAME = "mainnet";

    /// @dev The Ledger owner (m/44'/60'/46'/0/0). Pays gas and NOTHING ELSE: no asset may ever be credited to it.
    address internal constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;

    // ---- pinned live addresses (book keys in brackets) ----
    address internal constant UNIBOOST_EYE = 0x9cd4E3EB3B519C925a0000239990E27F9019f3B3; // [UniboostEYE]
    address internal constant UNIBOOST_SCX = 0x665919d494b4294C643e4f3FA96EaC729b943585; // [UniboostSCX]
    address internal constant UNIBOOST_FLX = 0xBda3314052Ae46b912F22B6202F2c66641eEd183; // [UniboostFLX]
    address internal constant OLD_MULTI_POOLER = 0xd1E5774159381915f5579dFd68507E2614f67b51; // [MultiPooler]
    address internal constant ACCUMULATOR = 0xFD40Bf58C125078062d8C16dbe078cddBcDE8cf6; // [UsdcToWbtcAccumulator]
    address internal constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F; // [NFTMinter] (NFTMinterV2)
    address internal constant PAUSER_V2 = 0x669Ebfa5309db66683c199Cfe22516DECBe1a154; // [Pauser] (PauserV2)
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // [USDC]
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599; // [WBTC]

    /// @dev Bitcoin Buildup's NFTMinterV2 index (its dispatcher is the accumulator). Source: story 150 / the book.
    uint256 internal constant WBTC_INDEX = 5;
    /// @dev The auth versions read at block 26,645,635 (story 151 Background). The cutover never increments them
    ///      (targeted revocation, the human's choice), so the verifier asserts they are still exactly these.
    uint256 internal constant UNIBOOST_AUTH_VERSION = 1;
    uint256 internal constant ACC_AUTH_VERSION = 1;

    string internal constant BOOK_FILE = "server/deployments/mainnet-addresses.ts";
    string internal constant PROGRESS_FILE = "server/deployments/progress.btc-batch-multipool.1.json";
    string internal constant KEY_MP_V2 = "MultiPoolerV2";
    string internal constant KEY_BATCH_MINTER = "WbtcBatchNFTMinter";

    function _uniboosts() internal pure returns (address[3] memory u) {
        u = [UNIBOOST_EYE, UNIBOOST_SCX, UNIBOOST_FLX];
    }

    function _uniboostName(uint256 i) internal pure returns (string memory) {
        return i == 0 ? "UniboostEYE" : (i == 1 ? "UniboostSCX" : "UniboostFLX");
    }

    // ------------------------------------------------------------------ address book

    /// @dev `virtual` so a fork harness can simulate the book after the patcher ran.
    function _book() internal view virtual returns (string memory) {
        return vm.readFile(BOOK_FILE);
    }

    /// @dev The literal of an uncommented top-level `\n  <key>: "0x..."` entry, or address(0) when absent.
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

    function _requireBookKeyPresent(string memory book, string memory key) internal pure {
        require(
            vm.indexOf(book, string.concat("\n  ", key, ": \"")) != type(uint256).max,
            string.concat("address book: key ", key, " missing (story 150 adds it as a zero placeholder)")
        );
    }

    /// @notice Every pinned constant equals its book entry; both new keys exist (zero or filled).
    function _requireBookMatchesConstants() internal view {
        string memory book = _book();
        require(_bookAddress(book, "UniboostEYE") == UNIBOOST_EYE, "address book UniboostEYE != pinned");
        require(_bookAddress(book, "UniboostSCX") == UNIBOOST_SCX, "address book UniboostSCX != pinned");
        require(_bookAddress(book, "UniboostFLX") == UNIBOOST_FLX, "address book UniboostFLX != pinned");
        require(_bookAddress(book, "MultiPooler") == OLD_MULTI_POOLER, "address book MultiPooler != pinned (old)");
        require(
            _bookAddress(book, "UsdcToWbtcAccumulator") == ACCUMULATOR, "address book UsdcToWbtcAccumulator != pinned"
        );
        require(_bookAddress(book, "NFTMinter") == NFT_MINTER, "address book NFTMinter != pinned NFTMinterV2");
        require(_bookAddress(book, "Pauser") == PAUSER_V2, "address book Pauser != pinned PauserV2");
        require(_bookAddress(book, "USDC") == USDC, "address book USDC != pinned");
        require(_bookAddress(book, "WBTC") == WBTC, "address book WBTC != pinned");
        _requireBookKeyPresent(book, KEY_MP_V2);
        _requireBookKeyPresent(book, KEY_BATCH_MINTER);
    }

    // ------------------------------------------------------------------ progress file

    /// @dev `virtual` so a fork harness can point it at a scratch file.
    function _progressFile() internal view virtual returns (string memory) {
        return PROGRESS_FILE;
    }

    function _progressJson() internal view returns (string memory json) {
        try vm.readFile(_progressFile()) returns (string memory j) {
            json = j;
        } catch {
            json = "";
        }
    }

    function _progressAddr(string memory key) internal view returns (address) {
        string memory json = _progressJson();
        string memory p = string.concat(".contracts.", key, ".address");
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, p)) return address(0);
        return vm.parseJsonAddress(json, p);
    }

    function _progressUint(string memory path) internal view returns (uint256) {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, path)) return 0;
        return vm.parseJsonUint(json, path);
    }

    function _progressString(string memory path) internal view returns (string memory) {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, path)) return "";
        return vm.parseJsonString(json, path);
    }

    function _progressBool(string memory path) internal view returns (bool) {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, path)) return false;
        return vm.parseJsonBool(json, path);
    }

    // ------------------------------------------------------------------ end state (shared with the verifier)

    /// @notice The full post-cutover state. Reverts with the first violation.
    function _requireEndState(address v2, address bm) internal view {
        require(v2 != address(0) && v2.code.length > 0, "end state: MultiPoolerV2 has no code");
        require(bm != address(0) && bm.code.length > 0, "end state: WbtcBatchNFTMinter has no code");

        // 1. MultiPoolerV2
        require(MultiPoolerV2(v2).owner() == OWNER, "end state: MultiPoolerV2.owner() != OWNER");
        require(MultiPoolerV2(v2).pooler() == OWNER, "end state: MultiPoolerV2.pooler() != OWNER");

        // 2. Uniboosts: V2 authorised, old revoked, authVersion untouched.
        address[3] memory u = _uniboosts();
        for (uint256 i; i < 3; i++) {
            IBBMUniboost ub = IBBMUniboost(u[i]);
            string memory n = _uniboostName(i);
            require(ub.authVersion() == UNIBOOST_AUTH_VERSION, string.concat("end state: ", n, " authVersion changed"));
            require(
                ub.poolerAuthVersion(v2) == ub.authVersion(),
                string.concat("end state: ", n, " does not authorise MultiPoolerV2")
            );
            require(
                ub.poolerAuthVersion(OLD_MULTI_POOLER) == 0,
                string.concat("end state: ", n, " still authorises the old MultiPooler")
            );
        }

        // 3. Accumulator: V2 an authorised buyer, OWNER's buyer authorisation kept, authVersion untouched.
        IBBMAccumulator acc = IBBMAccumulator(ACCUMULATOR);
        require(acc.authVersion() == ACC_AUTH_VERSION, "end state: accumulator authVersion changed");
        require(
            acc.buyerAuthVersion(v2) == acc.authVersion(), "end state: accumulator does not authorise MultiPoolerV2"
        );
        require(
            acc.buyerAuthVersion(OWNER) == acc.authVersion(),
            "end state: accumulator no longer authorises OWNER (the standalone fallback must be kept)"
        );

        // 4. Old MultiPooler retired.
        require(IBBMOldMultiPooler(OLD_MULTI_POOLER).pooler() == address(0), "end state: old MultiPooler.pooler() != 0");

        // 5. Bitcoin Buildup batch minter: wired to index 5, nudge OFF, never on PauserV2.
        BatchNFTMinter b = BatchNFTMinter(bm);
        require(b.owner() == OWNER, "end state: WbtcBatchNFTMinter.owner() != OWNER");
        require(address(b.tokenMinter()) == NFT_MINTER, "end state: WbtcBatchNFTMinter.tokenMinter() != NFTMinterV2");
        require(b.dispatcherIndex() == WBTC_INDEX, "end state: WbtcBatchNFTMinter.dispatcherIndex() != 5");
        require(b.nudgeSize() == 0, "end state: WbtcBatchNFTMinter.nudgeSize() != 0 (nudge must stay OFF)");
        require(b.nudgePaymentToken() == address(0), "end state: WbtcBatchNFTMinter.nudgePaymentToken() != 0");
        require(b.pauser() == address(0), "end state: WbtcBatchNFTMinter.pauser() != 0 (must NOT be on PauserV2)");
        require(!b.paused(), "end state: WbtcBatchNFTMinter is paused");
        require(!IBBMPauserV2(PAUSER_V2).isRegistered(bm), "end state: WbtcBatchNFTMinter is registered with PauserV2");
        require(!IBBMPauserV2(PAUSER_V2).isRegistered(v2), "end state: MultiPoolerV2 is registered with PauserV2");
        (address d,,,) = IBBMNFTMinter(NFT_MINTER).configs(WBTC_INDEX);
        require(d == ACCUMULATOR, "end state: NFTMinter.configs(5).dispatcher != UsdcToWbtcAccumulator");
    }
}

/**
 * @title DeployMainnetBtcBatchMultipool  (phStaging2:151, epic btc-batch-multipool)
 * @notice Mainnet cutover from the old MultiPooler to MultiPoolerV2 (pools the three Uniboosts AND runs the Bitcoin
 *         Buildup accumulator's USDC -> WBTC buy in one keeper tx), plus the nudgeless index-5 BatchNFTMinter for
 *         Bitcoin Buildup. Every transaction is sent by OWNER `0xCad1...D0B6` (the Ledger), in this order:
 *
 *  1. `new MultiPoolerV2(OWNER)`; `setPooler(OWNER)`.
 *  2. For each of UniboostEYE, UniboostSCX, UniboostFLX: `setAuthorizedPooler(MultiPoolerV2, true)` THEN
 *     `setAuthorizedPooler(oldMultiPooler, false)`. Targeted revocation (the human's choice over
 *     `incrementAuthVersion`, which would revoke every other pooler too). V2 is authorised before the old one is
 *     revoked on each Uniboost, so there is never a window in which no pooler works.
 *  3. `UsdcToWbtcAccumulator.setAuthorizedBuyer(MultiPoolerV2, true)`. OWNER's own buyer authorisation is KEPT (the
 *     standalone `wbtc-accumulator:buy:*` fallback).
 *  4. `oldMultiPooler.setPooler(address(0))` (retired; stays deployed and booked under `MultiPooler`).
 *  5. `new BatchNFTMinter(OWNER)` (nft-staking f9bfb91), `setTokenMinter(NFTMinterV2)`, `setDispatcherIndex(5)`.
 *     Nudge left OFF (the setters are never called) and asserted off: the nudge token may never equal the USDC
 *     payment token. NOT registered with PauserV2 (the human's decision: a stateless helper; PauserV2.pause() is
 *     permissionless for 1000 EYE, so registering would only add griefing surface). Matches the Eye/Scx/Flx batch
 *     minters (`pauser() == 0`).
 *
 *  PAUSERV2: the old MultiPooler was never registered with PauserV2 (it is not Pausable), so there is nothing to
 *  deregister (repo CLAUDE.md "Cutovers: Deregister Retired Contracts"); MultiPoolerV2 is not Pausable either.
 *
 *  NO FUNDS MOVE. OWNER's USDC, WBTC and every NFTMinterV2 id balance must be EXACTLY unchanged and its ETH must not
 *  rise; asserted after EVERY transaction (`_begin`/`_end`).
 *
 *  IDEMPOTENT / RESUMABLE. Every step is skipped when already done on-chain. Recorded CREATEs are adopted from the
 *  progress file; a book entry with no progress record is refused (double deployment); a recorded CREATE with no
 *  code is refused (pending or lost: see `_requireRecordedLanded`).
 *
 *  PROGRESS: `server/deployments/progress.btc-batch-multipool.1.json`, written ONLY under
 *  BTC_BATCH_MULTIPOOL_BROADCAST=true (the :broadcast key), in forge's LOCAL pass: each CREATE's address + nonce
 *  (`pending`) and the steps emitted. scripts/confirm-btc-batch-multipool-progress.js flips it to `completed` from
 *  receipts + live code; scripts/patch-mainnet-addresses-btc-batch-multipool.js then fills the two zero placeholders.
 *
 * Preview:   npm run btc-batch-multipool:preview     (PREVIEW_MODE=true: OWNER prank on a fork, nothing signed)
 * Broadcast: npm run btc-batch-multipool:broadcast   (THE HUMAN ONLY, Ledger m/44'/60'/46'/0/0; never run by a story)
 * Verify:    npm run btc-batch-multipool:verify      (read-only)
 */
contract DeployMainnetBtcBatchMultipool is BtcBatchMultipoolMainnetBase {
    /// @dev Gas budget of a fresh run: 13 txs (2 CREATEs + 11 calls). Measured on the fork test at block 26,645,635
    ///      (story 151): ~3.5M including harness overhead, `test/BtcBatchMultipool.fork.t.sol::test_fork_gasBudget`; 5M
    ///      leaves ~40% headroom, and `_requiredOwnerEth` adds a further 20%.
    uint256 internal constant CUTOVER_GAS_BUDGET = 5_000_000;
    uint256 internal constant PREVIEW_DEFAULT_GAS_PRICE_WEI = 300_000_000;

    MultiPoolerV2 public v2;
    BatchNFTMinter public batchMinter;

    uint256 public txCount;
    uint256 public ownerInvariantChecks;
    uint256 public deployedThisRun;

    bool internal isPreview;
    string internal currentStep;
    string[] internal stepsSent;
    string[] internal priorSteps;
    mapping(bytes32 => uint256) internal createNonceOf;

    struct OwnerSnapshot {
        uint256 eth;
        uint256 usdc;
        uint256 wbtc;
        uint256[] nftBalances;
    }

    OwnerSnapshot internal ownerBefore;

    error OwnerBalanceChanged(string stage, address asset, uint256 id, uint256 before, uint256 afterBal);

    function run() external {
        console.log("=================================================");
        console.log("  BTC-BATCH-MULTIPOOL CUTOVER - MAINNET (phStaging2:151)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        isPreview = _previewModeFromEnv();
        console.log(
            isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed, no progress written)" : "Mode: BROADCAST (Ledger)"
        );
        if (!isPreview) require(_sender() == OWNER, "broadcast sender must be OWNER (--sender + Ledger)");

        _requireBookMatchesConstants();
        _adoptFromProgress();
        _preflight();
        _snapshotOwnerBalances();
        if (isPreview) _logOwnerEthBudget();
        else _requireBroadcastBudget();

        _step1_deployMultiPoolerV2();
        _step2_swapUniboostPoolers();
        _step3_authoriseBuyer();
        _step4_retireOldMultiPooler();
        _step5_deployBatchMinter();

        _requireEndState(address(v2), address(batchMinter));
        _assertOwnerBalancesUnchanged("final");
        if (!isPreview) _writeProgress();

        console.log("MultiPoolerV2      :", address(v2));
        console.log("WbtcBatchNFTMinter :", address(batchMinter));
        console.log("Transactions sent (or simulated):", txCount);
        console.log("OWNER invariant checks:", ownerInvariantChecks);
        if (txCount == 0) console.log("Nothing to do: cutover complete, no transaction sent (idempotent).");
        if (isPreview) {
            console.log(
                "PREVIEW: nothing broadcast, progress file NOT written (preview CREATE addresses are fork-local)."
            );
        }
    }

    // =====================================================================
    // Adopt recorded contracts
    // =====================================================================

    function _adoptFromProgress() internal {
        _loadPriorSteps();
        v2 = MultiPoolerV2(_adopt(KEY_MP_V2));
        batchMinter = BatchNFTMinter(_adopt(KEY_BATCH_MINTER));
    }

    /// @dev A recorded CREATE must have landed before it is adopted; a book entry with no progress record is refused.
    function _adopt(string memory key) internal view returns (address recorded) {
        recorded = _progressAddr(key);
        address booked = _bookAddress(_book(), key);
        if (recorded != address(0)) {
            require(
                booked == address(0) || booked == recorded,
                string.concat("address book ", key, " != progress file ", key)
            );
            _requireRecordedLanded(key, recorded);
            console.log(string.concat("ADOPTED|", key), recorded);
        } else {
            require(
                booked == address(0),
                string.concat(
                    "address book names a ", key, " but the progress file does not - refusing a double deployment"
                )
            );
        }
    }

    /// @notice A recorded contract with no code is a CREATE still pending or one that never landed; OWNER's confirmed
    ///         nonce tells them apart. Redeploying while it may be in the mempool would make two.
    function _requireRecordedLanded(string memory key, address recorded) internal view {
        if (recorded.code.length > 0) return;
        string memory path = string.concat(".contracts.", key, ".createNonce");
        string memory json = _progressJson();
        require(
            vm.keyExistsJson(json, path),
            string.concat("Progress names a ", key, " with NO CODE and no createNonce: check OWNER's nonce by hand")
        );
        uint256 nonce = vm.parseJsonUint(json, path);
        if (vm.getNonce(OWNER) <= nonce) {
            revert(
                string.concat(
                    "Progress names a ",
                    key,
                    " with NO CODE, but OWNER has not consumed its create nonce ",
                    vm.toString(nonce),
                    ": the deploy may be PENDING. Wait, or replace that nonce. Do NOT delete the progress file."
                )
            );
        }
        revert(
            string.concat(
                "Progress names a ",
                key,
                " with NO CODE although OWNER consumed its create nonce ",
                vm.toString(nonce),
                ": the deploy never landed. Remove that entry from progress.btc-batch-multipool.1.json and re-preview."
            )
        );
    }

    // =====================================================================
    // Preflight: refuse any unexpected state rather than guess
    // =====================================================================

    function _preflight() internal view {
        console.log("\n=== Preflight ===");
        address[3] memory u = _uniboosts();
        for (uint256 i; i < 3; i++) {
            require(u[i].code.length > 0, string.concat("preflight: ", _uniboostName(i), " has no code"));
        }
        require(OLD_MULTI_POOLER.code.length > 0, "preflight: old MultiPooler has no code");
        require(ACCUMULATOR.code.length > 0, "preflight: UsdcToWbtcAccumulator has no code");
        require(NFT_MINTER.code.length > 0, "preflight: NFTMinterV2 has no code");
        require(PAUSER_V2.code.length > 0, "preflight: PauserV2 has no code");

        // Adopted contracts must be OWNER's.
        if (address(v2) != address(0)) require(v2.owner() == OWNER, "preflight: adopted MultiPoolerV2 owner != OWNER");
        if (address(batchMinter) != address(0)) {
            require(batchMinter.owner() == OWNER, "preflight: adopted WbtcBatchNFTMinter owner != OWNER");
        }

        // Uniboosts: owner OWNER, authVersion as read (1), unpaused; the old MultiPooler authorised, unless a resumed
        // run already completed step 2 on that Uniboost (V2 recorded and authorised).
        for (uint256 i; i < 3; i++) {
            IBBMUniboost ub = IBBMUniboost(u[i]);
            string memory n = _uniboostName(i);
            require(ub.owner() == OWNER, string.concat("preflight: ", n, " owner != OWNER"));
            require(ub.authVersion() == UNIBOOST_AUTH_VERSION, string.concat("preflight: ", n, " authVersion != 1"));
            require(!ub.paused(), string.concat("preflight: ", n, " is paused"));
            if (ub.poolerAuthVersion(OLD_MULTI_POOLER) != ub.authVersion()) {
                require(
                    ub.poolerAuthVersion(OLD_MULTI_POOLER) == 0 && address(v2) != address(0)
                        && ub.poolerAuthVersion(address(v2)) == ub.authVersion(),
                    string.concat(
                        "preflight: ", n, " neither authorises the old MultiPooler nor (resume) MultiPoolerV2"
                    )
                );
            }
        }

        // Accumulator: owner OWNER, authVersion 1, OWNER an authorised buyer (kept), index-5 dispatcher, USDC -> WBTC.
        IBBMAccumulator acc = IBBMAccumulator(ACCUMULATOR);
        require(acc.owner() == OWNER, "preflight: accumulator owner != OWNER");
        require(acc.authVersion() == ACC_AUTH_VERSION, "preflight: accumulator authVersion != 1");
        require(acc.buyerAuthVersion(OWNER) == acc.authVersion(), "preflight: accumulator does not authorise OWNER");
        require(acc.primeToken() == USDC, "preflight: accumulator primeToken != USDC");
        require(acc.targetToken() == WBTC, "preflight: accumulator targetToken != WBTC");
        (address d,,,) = IBBMNFTMinter(NFT_MINTER).configs(WBTC_INDEX);
        require(d == ACCUMULATOR, "preflight: NFTMinter.configs(5).dispatcher != UsdcToWbtcAccumulator");
        require(IBBMNFTMinter(NFT_MINTER).owner() == OWNER, "preflight: NFTMinterV2 owner != OWNER");

        // Old MultiPooler: owner OWNER; pooler OWNER (live) or 0 (a resumed run already retired it).
        IBBMOldMultiPooler old = IBBMOldMultiPooler(OLD_MULTI_POOLER);
        require(old.owner() == OWNER, "preflight: old MultiPooler owner != OWNER");
        address p = old.pooler();
        require(p == OWNER || p == address(0), "preflight: old MultiPooler.pooler() is neither OWNER nor 0");
        require(!IBBMPauserV2(PAUSER_V2).isRegistered(OLD_MULTI_POOLER), "preflight: old MultiPooler is on PauserV2");
        console.log("Preflight OK: book == pins; Uniboosts/accumulator/old MultiPooler in the expected state");
    }

    // =====================================================================
    // Steps
    // =====================================================================

    function _step1_deployMultiPoolerV2() internal {
        console.log("\n=== Step 1: MultiPoolerV2 ===");
        if (address(v2) == address(0)) {
            uint256 nonce = vm.getNonce(OWNER);
            _begin("1.deploy MultiPoolerV2");
            v2 = new MultiPoolerV2(OWNER);
            _end();
            _recordCreate(KEY_MP_V2, nonce);
            console.log("MultiPoolerV2 deployed:", address(v2));
        }
        require(v2.owner() == OWNER, "step 1: MultiPoolerV2 owner != OWNER");
        if (v2.pooler() != OWNER) {
            _begin("1.MultiPoolerV2.setPooler(OWNER)");
            v2.setPooler(OWNER);
            _end();
        }
        require(v2.pooler() == OWNER, "step 1: MultiPoolerV2.pooler() != OWNER");
    }

    function _step2_swapUniboostPoolers() internal {
        console.log("\n=== Step 2: Uniboost pooler swap (authorise V2, THEN revoke old) ===");
        address[3] memory u = _uniboosts();
        for (uint256 i; i < 3; i++) {
            IBBMUniboost ub = IBBMUniboost(u[i]);
            string memory n = _uniboostName(i);
            if (ub.poolerAuthVersion(address(v2)) != ub.authVersion()) {
                _begin(string.concat("2.", n, ".setAuthorizedPooler(V2,true)"));
                ub.setAuthorizedPooler(address(v2), true);
                _end();
            }
            require(
                ub.poolerAuthVersion(address(v2)) == ub.authVersion(),
                string.concat("step 2: ", n, " V2 not authorised")
            );
            if (ub.poolerAuthVersion(OLD_MULTI_POOLER) != 0) {
                _begin(string.concat("2.", n, ".setAuthorizedPooler(old,false)"));
                ub.setAuthorizedPooler(OLD_MULTI_POOLER, false);
                _end();
            }
            require(ub.poolerAuthVersion(OLD_MULTI_POOLER) == 0, string.concat("step 2: ", n, " old not revoked"));
            require(ub.authVersion() == UNIBOOST_AUTH_VERSION, string.concat("step 2: ", n, " authVersion changed"));
        }
    }

    function _step3_authoriseBuyer() internal {
        console.log("\n=== Step 3: accumulator buyer (MultiPoolerV2; OWNER kept) ===");
        IBBMAccumulator acc = IBBMAccumulator(ACCUMULATOR);
        if (acc.buyerAuthVersion(address(v2)) != acc.authVersion()) {
            _begin("3.UsdcToWbtcAccumulator.setAuthorizedBuyer(V2,true)");
            acc.setAuthorizedBuyer(address(v2), true);
            _end();
        }
        require(acc.buyerAuthVersion(address(v2)) == acc.authVersion(), "step 3: V2 not an authorised buyer");
        require(acc.buyerAuthVersion(OWNER) == acc.authVersion(), "step 3: OWNER buyer authorisation lost");
    }

    function _step4_retireOldMultiPooler() internal {
        console.log("\n=== Step 4: retire the old MultiPooler (setPooler(0)) ===");
        IBBMOldMultiPooler old = IBBMOldMultiPooler(OLD_MULTI_POOLER);
        if (old.pooler() != address(0)) {
            _begin("4.oldMultiPooler.setPooler(0)");
            old.setPooler(address(0));
            _end();
        }
        require(old.pooler() == address(0), "step 4: old MultiPooler.pooler() != 0");
    }

    function _step5_deployBatchMinter() internal {
        console.log("\n=== Step 5: WbtcBatchNFTMinter (index 5, nudge OFF, NOT on PauserV2) ===");
        if (address(batchMinter) == address(0)) {
            uint256 nonce = vm.getNonce(OWNER);
            _begin("5.deploy WbtcBatchNFTMinter");
            batchMinter = new BatchNFTMinter(OWNER);
            _end();
            _recordCreate(KEY_BATCH_MINTER, nonce);
            console.log("WbtcBatchNFTMinter deployed:", address(batchMinter));
        }
        require(batchMinter.owner() == OWNER, "step 5: WbtcBatchNFTMinter owner != OWNER");
        if (address(batchMinter.tokenMinter()) != NFT_MINTER) {
            _begin("5.WbtcBatchNFTMinter.setTokenMinter(NFTMinterV2)");
            batchMinter.setTokenMinter(ITokenMinterV2(NFT_MINTER));
            _end();
        }
        if (batchMinter.dispatcherIndex() != WBTC_INDEX) {
            _begin("5.WbtcBatchNFTMinter.setDispatcherIndex(5)");
            batchMinter.setDispatcherIndex(WBTC_INDEX);
            _end();
        }
        // Nudge OFF: the nudge setters are never called. Asserted, never configured.
        require(batchMinter.nudgeSize() == 0, "step 5: nudgeSize != 0");
        require(batchMinter.nudgePaymentToken() == address(0), "step 5: nudgePaymentToken != 0");
        require(batchMinter.pauser() == address(0), "step 5: pauser != 0 (must not be wired to PauserV2)");
    }

    // =====================================================================
    // OWNER invariant: nothing credited to the Ledger, after EVERY tx
    // =====================================================================

    function _watchedIds() internal view returns (uint256 n) {
        n = IBBMNFTMinter(NFT_MINTER).nextIndex();
        require(n > 1 && n < 1000, "NFTMinterV2.nextIndex() out of range - cannot enumerate ids");
    }

    function _snapshotOwnerBalances() internal {
        ownerBefore.eth = OWNER.balance;
        ownerBefore.usdc = IERC20(USDC).balanceOf(OWNER);
        ownerBefore.wbtc = IERC20(WBTC).balanceOf(OWNER);
        delete ownerBefore.nftBalances;
        uint256 n = _watchedIds();
        for (uint256 id; id <= n; id++) {
            ownerBefore.nftBalances.push(IBBMNFTMinter(NFT_MINTER).balanceOf(OWNER, id));
        }
        console.log("OWNER snapshot: ETH wei / USDC / WBTC", ownerBefore.eth, ownerBefore.usdc, ownerBefore.wbtc);
    }

    /// @notice USDC, WBTC and every NFTMinterV2 id EXACTLY unchanged (no funds move at all); ETH non-increasing.
    function _assertOwnerBalancesUnchanged(string memory stage) internal view {
        if (OWNER.balance > ownerBefore.eth) {
            revert OwnerBalanceChanged(stage, address(0), 0, ownerBefore.eth, OWNER.balance);
        }
        uint256 b = IERC20(USDC).balanceOf(OWNER);
        if (b != ownerBefore.usdc) revert OwnerBalanceChanged(stage, USDC, 0, ownerBefore.usdc, b);
        b = IERC20(WBTC).balanceOf(OWNER);
        if (b != ownerBefore.wbtc) revert OwnerBalanceChanged(stage, WBTC, 0, ownerBefore.wbtc, b);
        for (uint256 id; id < ownerBefore.nftBalances.length; id++) {
            b = IBBMNFTMinter(NFT_MINTER).balanceOf(OWNER, id);
            if (b != ownerBefore.nftBalances[id]) {
                revert OwnerBalanceChanged(stage, NFT_MINTER, id, ownerBefore.nftBalances[id], b);
            }
        }
        console.log(string.concat(stage, ": OWNER invariant OK (nothing credited to or taken from the Ledger)"));
    }

    // =====================================================================
    // Broadcast plumbing
    // =====================================================================

    function _begin(string memory step) internal {
        txCount++;
        stepsSent.push(step);
        currentStep = step;
        _startTx();
    }

    function _end() internal {
        _stopTx();
        ownerInvariantChecks++;
        _assertOwnerBalancesUnchanged(currentStep);
    }

    function _startTx() internal virtual {
        if (isPreview) vm.startPrank(OWNER);
        else vm.startBroadcast();
    }

    function _stopTx() internal virtual {
        if (isPreview) vm.stopPrank();
        else vm.stopBroadcast();
    }

    function _sender() internal view virtual returns (address) {
        return msg.sender;
    }

    function _gasPriceFromEnv() internal view virtual returns (uint256) {
        return vm.envOr("BTC_BATCH_MULTIPOOL_GAS_PRICE_WEI", uint256(0));
    }

    function _ownerEthOnChain() internal virtual returns (uint256) {
        bytes memory raw = vm.rpc("eth_getBalance", string.concat('["', vm.toString(OWNER), '","latest"]'));
        require(raw.length <= 32, "eth_getBalance returned an unusable response");
        if (raw.length == 0) return 0;
        return uint256(bytes32(raw)) >> (8 * (32 - raw.length));
    }

    function _requiredOwnerEth(uint256 price) internal pure returns (uint256) {
        return (CUTOVER_GAS_BUDGET * price * 12) / 10;
    }

    function _logOwnerEthBudget() internal {
        uint256 price = _gasPriceFromEnv();
        if (price == 0) price = PREVIEW_DEFAULT_GAS_PRICE_WEI;
        uint256 required = _requiredOwnerEth(price);
        uint256 bal = _ownerEthOnChain();
        console.log("ETH_BUDGET|gasBudget / gasPriceWei / requiredWei:", CUTOVER_GAS_BUDGET, price, required);
        if (bal >= required) {
            console.log("ETH_BUDGET|OK|OWNER balance / surplus wei:", bal, bal - required);
        } else {
            console.log(
                "ETH_BUDGET|SHORTFALL|OWNER balance / shortfall wei (TOP UP BEFORE :broadcast):", bal, required - bal
            );
        }
    }

    function _requireBroadcastBudget() internal {
        uint256 price = _gasPriceFromEnv();
        require(price > 0, "BTC_BATCH_MULTIPOOL_GAS_PRICE_WEI unset or 0");
        require(price >= block.basefee * 2, "BTC_BATCH_MULTIPOOL_GAS_PRICE_WEI < 2 x block.basefee: raise it");
        uint256 required = _requiredOwnerEth(price);
        uint256 bal = _ownerEthOnChain();
        console.log("ETH_BUDGET|gasBudget / gasPriceWei / requiredWei:", CUTOVER_GAS_BUDGET, price, required);
        require(bal >= required, "OWNER ETH below the cutover gas budget - top up before signing");
    }

    // =====================================================================
    // Progress file (broadcast only)
    // =====================================================================

    function _recordCreate(string memory key, uint256 nonce) internal {
        deployedThisRun++;
        createNonceOf[keccak256(bytes(key))] = nonce;
        if (!isPreview) _writeProgress();
    }

    function _loadPriorSteps() internal {
        string memory json = _progressJson();
        if (bytes(json).length == 0 || !vm.keyExistsJson(json, ".configSteps")) return;
        string[] memory prev = vm.parseJsonStringArray(json, ".configSteps");
        for (uint256 i = 0; i < prev.length; i++) {
            priorSteps.push(prev[i]);
        }
    }

    function _allSteps() internal view returns (string[] memory all) {
        all = new string[](priorSteps.length + stepsSent.length);
        for (uint256 i = 0; i < priorSteps.length; i++) {
            all[i] = priorSteps[i];
        }
        for (uint256 i = 0; i < stepsSent.length; i++) {
            all[priorSteps.length + i] = stepsSent[i];
        }
    }

    function _contractEntry(string memory key, address addr, string memory name) internal returns (string memory) {
        string memory obj = string.concat("bbm.", key);
        uint256 nonce = createNonceOf[keccak256(bytes(key))];
        bool deployed;
        if (nonce == 0 && _progressAddr(key) == addr) {
            nonce = _progressUint(string.concat(".contracts.", key, ".createNonce"));
            deployed = _progressBool(string.concat(".contracts.", key, ".deployed"));
        }
        vm.serializeAddress(obj, "address", addr);
        vm.serializeString(obj, "contractName", name);
        vm.serializeUint(obj, "createNonce", nonce);
        return vm.serializeBool(obj, "deployed", deployed);
    }

    /// @notice Rewrite the progress file. Status `pending` when this run deployed anything (the confirmer must see
    ///         it), otherwise the status already on file. Written only under BTC_BATCH_MULTIPOOL_BROADCAST=true.
    function _writeProgress() internal {
        if (!_progressWriteEnabledFromEnv()) {
            console.log("BTC_BATCH_MULTIPOOL_BROADCAST unset: dry run, progress file NOT written.");
            return;
        }
        string memory contracts;
        if (address(v2) != address(0)) {
            contracts =
                vm.serializeString("bbm.contracts", KEY_MP_V2, _contractEntry(KEY_MP_V2, address(v2), "MultiPoolerV2"));
        }
        if (address(batchMinter) != address(0)) {
            contracts = vm.serializeString(
                "bbm.contracts",
                KEY_BATCH_MINTER,
                _contractEntry(KEY_BATCH_MINTER, address(batchMinter), "BatchNFTMinter")
            );
        }
        string memory status = _progressString(".deploymentStatus");
        if (deployedThisRun > 0 || bytes(status).length == 0) status = "pending";
        bool done = address(batchMinter) != address(0) && batchMinter.dispatcherIndex() == WBTC_INDEX
            && IBBMOldMultiPooler(OLD_MULTI_POOLER).pooler() == address(0);

        vm.serializeUint("bbm.root", "chainId", CHAIN_ID);
        vm.serializeString("bbm.root", "networkName", NETWORK_NAME);
        vm.serializeString("bbm.root", "deploymentStatus", status);
        vm.serializeString("bbm.root", "stage", done ? "complete" : "in_progress");
        vm.serializeUint("bbm.root", "localPassBlock", vm.getBlockNumber());
        vm.serializeString("bbm.root", "configSteps", _allSteps());
        string memory json = vm.serializeString("bbm.root", "contracts", contracts);
        vm.writeFile(_progressFile(), json);
    }

    /// @dev Set only by the :broadcast key. `virtual` so tests can pin it.
    function _progressWriteEnabledFromEnv() internal view virtual returns (bool) {
        return vm.envOr("BTC_BATCH_MULTIPOOL_BROADCAST", false);
    }

    /// @dev The ONE reader of PREVIEW_MODE; `virtual` only so fork-test harnesses can pin it.
    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }
}
