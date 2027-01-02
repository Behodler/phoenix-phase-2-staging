// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/Script.sol";
import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {RatchetTreasurySplit} from "@yield-claim-nft/dispatchers/RatchetTreasurySplit.sol";
import {DefaultDispatchHook} from "@yield-claim-nft/hooks/DefaultDispatchHook.sol";
import {ITokenMinterV2} from "@yield-claim-nft/interfaces/ITokenMinterV2.sol";
import {INFTMinterV2} from "@yield-claim-nft/interfaces/INFTMinterV2.sol";
import {BurnRecorder} from "@yield-claim-nft/BurnRecorder.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {MintPageView} from "../src/views/MintPageView.sol";
import {IPageView} from "../src/views/IPageView.sol";
import {BroadcastResumeGuard} from "./helpers/BroadcastResumeGuard.sol";

/// @dev The NFTMinterV2 surface this cutover reads and writes.
interface IPNV2NFTMinter {
    function owner() external view returns (address);
    function nextIndex() external view returns (uint256);
    function configs(uint256 index)
        external
        view
        returns (address dispatcher, uint256 price, uint256 growthBasisPoints, bool disabled);
    function dispatcherToIndex(address dispatcher) external view returns (uint256);
    function balanceOf(address account, uint256 id) external view returns (uint256);
    function registerDispatcher(address dispatcher, uint256 initialPrice, uint256 growthBasisPoints) external;
    function setDispatcherDisabled(uint256 index, bool disabled) external;
}

/// @dev The StepLockGate surface this cutover reads and writes. `enable()` / `disable()` are deliberately ABSENT.
interface IPNV2Gate {
    function owner() external view returns (address);
    function enabled() external view returns (bool);
    function minter() external view returns (address);
    function maxPriceSpreadBps() external view returns (uint256);
    function maxReservedSteps() external view returns (uint256);
    function relockCooldownHours() external view returns (uint256);
    function acceptedIndex(uint256 index) external view returns (bool);
    function acceptedIndices() external view returns (uint256[] memory);
    function setAcceptedIndex(uint256 index, bool accepted) external;
}

/// @dev NudgeStreamerV2's stream view (D5: read only, `registerStream` is never called).
interface IPNV2Streamer {
    function streams(address batchMinter, address token)
        external
        view
        returns (uint256 duration, uint256 a, uint256 b, uint256 c);
}

/// @dev The NudgeDiscountLockableBatchMinter views this cutover reads (D5 whitelist, D11 index-4 ratio guard).
interface IPNV2Lockable {
    function isNudgeToken(address token) external view returns (bool);
    function discountPercent() external view returns (uint256);
    function mintDebtHook() external view returns (address);
}

/// @dev The index-4 mint-debt hook's ratio (D11).
interface IPNV2RatioHook {
    function ratio() external view returns (uint8);
}

/// @dev The ViewRouter surface this cutover reads and writes.
interface IPNV2ViewRouter {
    function owner() external view returns (address);
    function pages(bytes32 page) external view returns (address);
    function setPage(bytes32 page, IPageView impl) external;
}

/// @dev The live MintPageView's constructor immutables (re-used verbatim for the new view).
interface IPNV2MintPageView {
    function nftMinter() external view returns (address);
    function burnRecorder() external view returns (address);
    function eye() external view returns (address);
    function scx() external view returns (address);
    function flax() external view returns (address);
    function usds() external view returns (address);
    function wbtc() external view returns (address);
    function usdc() external view returns (address);
    function getData(address user) external view returns (uint256[] memory);
}

/// @dev ATokenDispatcherV2 metadata (D9).
interface IPNV2Metadata {
    function name() external view returns (string memory);
    function image() external view returns (string memory);
    function description() external view returns (string memory);
    function setMetadata(string calldata name_, string calldata image_, string calldata description_) external;
}

/// @dev What the preflight and the verifier read to prove the treasury is a multi-signature Safe (phStaging2:161).
interface IPNV2Safe {
    function getThreshold() external view returns (uint256);
    function isOwner(address owner) external view returns (bool);
}

/// @dev USDC's blacklist view: a blacklisted treasury would make every index-11 mint revert.
interface IPNV2Blacklist {
    function isBlacklisted(address account) external view returns (bool);
}

/// @dev PauserV2's registration view.
interface IPNV2PauserV2 {
    function isRegistered(address c) external view returns (bool);
}

/**
 * @title ProtocolNftV2MainnetBase
 * @notice Shared constants, CONFIG BLOCK, address-book reader, progress reader and end-state assertions of the
 *         protocol-nft-v2 mainnet cutover (phStaging2:156) and its verifier. Every address is pinned here AND
 *         cross-checked against the hand-maintained book `server/deployments/mainnet-addresses.ts` (CLAUDE.md
 *         "Configuration Safety": nothing is defaulted). Source of each pin: the book at the story-155 head, and
 *         `cast call` reads against mainnet at block 26,663,926 recorded in story 156.
 */
abstract contract ProtocolNftV2MainnetBase is Script {
    uint256 internal constant CHAIN_ID = 1;
    string internal constant NETWORK_NAME = "mainnet";

    /// @dev The Ledger owner (m/44'/60'/46'/0/0). Pays gas and NOTHING ELSE: no asset may ever be credited to it.
    address internal constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;

    // ---- pinned live addresses (book keys in brackets) ----
    address internal constant NFT_MINTER = 0x39Af088408e815844c567037C157B31d48d2E10F; // [NFTMinter] (NFTMinterV2)
    address internal constant UNIBOOST_EYE = 0x9cd4E3EB3B519C925a0000239990E27F9019f3B3; // [UniboostEYE] idx 1
    address internal constant UNIBOOST_SCX = 0x665919d494b4294C643e4f3FA96EaC729b943585; // [UniboostSCX] idx 2
    address internal constant UNIBOOST_FLX = 0xBda3314052Ae46b912F22B6202F2c66641eEd183; // [UniboostFLX] idx 3
    address internal constant NUDGE_RATCHET = 0x7E3fB41FD3E99312FBa8bfc71E79e635d526AA40; // [NudgeRatchet] idx 7
    address internal constant UNI_POOLER = 0x56997ea45091CBc01DB8a09E60DEDB8b3706a3D2; // [UniPooler] idx 4
    address internal constant STEP_LOCK_GATE = 0x469D20a316bE3Ff01EE01b590211392B07fd98fB; // [StepLockGate]
    address internal constant LOCKABLE_MINTER = 0x67Ea62610B035EdfA767a7d55a99432A48D6E50f; // [NudgeDiscountLockableBatchMinter]
    address internal constant NUDGE_STREAMER_V2 = 0xF54fD70F4767d675FB7dBb932132465db23213bc; // [NudgeStreamerV2]
    address internal constant MULTI_POOLER_V2 = 0x6a9E95F8ceA268584a3571BAA98241323DE38fbE; // [MultiPoolerV2]
    address internal constant EYE_BATCH_MINTER = 0xbbE6c8D4b31E1507376B7c34b4a82C48158F2811; // [EyeBatchNFTMinter]
    address internal constant SCX_BATCH_MINTER = 0x2a1a8fd7ba06A6D1B91385A3c56d2f2cD261e4d4; // [ScxBatchNFTMinter]
    address internal constant FLX_BATCH_MINTER = 0x4695fd1067Fb402DCD4551d5C87B84021BEd0629; // [FlxBatchNFTMinter]
    address internal constant RATCHET_BATCH_MINTER = 0x81896F48a95AbeA255cd38a3010E985b6051A1C7; // [RatchetBatchNFTMinter] (V1, untouched)
    address internal constant VIEW_ROUTER = 0xC17Ce1cE5ebB43fc0cfda9Fe8BbC849c0894631a; // [ViewRouter]
    address internal constant PAUSER_V2 = 0x669Ebfa5309db66683c199Cfe22516DECBe1a154; // [Pauser] (PauserV2)
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // [USDC]
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599; // [WBTC]
    address internal constant PHUSD = 0xf3B5B661b92B75C71fA5Aba8Fd95D7514A9CD605; // [PhUSD]

    /// @dev The MintPageView `ViewRouter.pages(keccak256("mint"))` resolves to before the cutover (story 069/153
    ///      predecessor; no book key since story 078). Read at block 26,663,926.
    address internal constant OLD_MINT_PAGE_VIEW = 0x9b3ec09C14ec49FE2AC0981cDf43f3a2f69f8FB7;
    /// @dev The live view's constructor immutables, re-used verbatim by the new view. Each is read off
    ///      OLD_MINT_PAGE_VIEW at block 26,663,926 and re-asserted against it in preflight.
    address internal constant BURN_RECORDER = 0x2A2c4186C906d3b347c86882ad4Bd1f2bE05579F;
    address internal constant EYE = 0x155ff1A85F440EE0A382eA949f24CE4E0b751c65;
    address internal constant SCX = 0x1B8568FbB47708E9E9D31Ff303254f748805bF21;
    address internal constant FLAX = 0x0cf758D4303295C43CD95e1232f0101ADb3DA9E8;
    address internal constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;
    bytes32 internal constant MINT_PAGE = keccak256("mint");

    // ---- NFTMinterV2 indices (epic decision D6) ----
    uint256 internal constant EYE_V1_INDEX = 1;
    uint256 internal constant SCX_V1_INDEX = 2;
    uint256 internal constant FLX_V1_INDEX = 3;
    uint256 internal constant LOCK_INDEX = 4; // the lockable minter's own index (never a lock currency)
    uint256 internal constant RATCHET_V1_INDEX = 7;
    uint256 internal constant EYE_V2_INDEX = 8;
    uint256 internal constant SCX_V2_INDEX = 9;
    uint256 internal constant FLX_V2_INDEX = 10;
    uint256 internal constant RATCHET_V2_INDEX = 11;
    uint256 internal constant NEXT_INDEX_BEFORE = 8;
    uint256 internal constant NEXT_INDEX_AFTER = 12;

    // =====================================================================================================
    // CONFIG BLOCK  (the human signs off on every value here before :broadcast)
    //
    // Source: epic decision D2, confirmed by phStaging2:152's recommendation, `docs/protocol-nft-v2-lock-pricing-model.md`
    // §4 ("Start prices and growth: confirm D2"; it does not deviate from D2, so no extra sign-off is needed).
    //   - EYE V2 / SCX V2 / FLX V2 start price = their V1 counterpart's LIVE `configs(1/2/3).price`, read at run time
    //     (11.027061 / 11.040297 / 11.160141 USDC at block 26,663,926), growth 2 bp (today's protocol-token curve).
    //   - Ratchet V2 start price = the LOWEST of the live index-1/2/3 prices (11.027061 USDC at that block), growth 1 bp
    //     (matches the index-4 step's own growth, so the lock margin erodes no faster than the step price rises).
    //   - donationSplit: 50 for the three V2 Uniboosts (as V1: half to the nudge pot, half retained for
    //     MultiPoolerV2 to pool).
    //   - Ratchet V2 is a `RatchetTreasurySplit`, not a Uniboost: of each mint, RATCHET_V2_NUDGE_SPLIT percent goes to
    //     the nudge pot and the rest to TREASURY_SAFE. Source: owner decision, 60% pot / 40% treasury (phStaging2:161).
    //     Nothing is retained on the dispatcher. After a deliberate retune on chain (split 1-99, non-zero treasury),
    //     update these two constants so the verifier matches.
    // A price that differs from D2 is an OVERRIDE: set PRICES_FROM_LIVE_V1 = false AND every PRICE_OVERRIDE_* below,
    // and record the human's sign-off in the story. With PRICES_FROM_LIVE_V1 = false any zero override is refused.
    // =====================================================================================================
    bool internal constant PRICES_FROM_LIVE_V1 = true;
    uint256 internal constant PRICE_OVERRIDE_EYE_V2 = 0;
    uint256 internal constant PRICE_OVERRIDE_SCX_V2 = 0;
    uint256 internal constant PRICE_OVERRIDE_FLX_V2 = 0;
    uint256 internal constant PRICE_OVERRIDE_RATCHET_V2 = 0;
    uint256 internal constant V2_GROWTH_BPS = 2;
    uint256 internal constant RATCHET_V2_GROWTH_BPS = 1;
    uint256 internal constant V2_DONATION_SPLIT = 50;
    /// @dev The Phoenix Treasury Safe (2-of-3, OWNER is not a signer). Checked on chain by `_requireTreasurySafe`.
    address internal constant TREASURY_SAFE = 0xB6B021c0df82Fb07E33bc58E2f844B04D1cB478D;
    /// @dev Percent of each Ratchet V2 mint sent to the nudge POT; the other 40 go to TREASURY_SAFE.
    uint256 internal constant RATCHET_V2_NUDGE_SPLIT = 60;
    /// @dev Sanity band for every start price (6-dp USDC): a live V1 price outside [5, 50] USDC is refused rather
    ///      than copied (it would mean a misread or an unexpected repricing). Live prices are ~11.0-11.2 USDC.
    uint256 internal constant MIN_SANE_PRICE = 5e6;
    uint256 internal constant MAX_SANE_PRICE = 50e6;
    /// @dev V1 protocol-token growth expected at preflight (live 2 bp at block 26,663,926).
    uint256 internal constant V1_GROWTH_BPS = 2;
    // ---- StepLockGate parameters this cutover must leave untouched (live at block 26,663,926; D7) ----
    uint256 internal constant GATE_MAX_PRICE_SPREAD_BPS = 10;
    uint256 internal constant GATE_MAX_RESERVED_STEPS = 10;
    uint256 internal constant GATE_RELOCK_COOLDOWN_HOURS = 1;
    // =====================================================================================================

    /// @dev Storage slot of ATokenDispatcherV2's `_minter` (no public getter). Slot 0 packs Pausable `_paused` with
    ///      Ownable `_owner`; slot 1 is `_minter`. Pinned by reading the live V1 Uniboosts (slot 1 == NFTMinterV2),
    ///      re-checked in preflight, and asserted by test/ProtocolNftV2.fork.t.sol.
    bytes32 internal constant DISPATCHER_MINTER_SLOT = bytes32(uint256(1));

    string internal constant BOOK_FILE = "server/deployments/mainnet-addresses.ts";
    string internal constant PROGRESS_FILE = "server/deployments/progress.protocol-nft-v2.1.json";
    string internal constant KEY_EYE_V2 = "UniboostEYEV2";
    string internal constant KEY_SCX_V2 = "UniboostSCXV2";
    string internal constant KEY_FLX_V2 = "UniboostFLXV2";
    /// @dev Ratchet V2's dispatcher at index 11. The book key `UniboostRatchetV2` (a stock Uniboost, local and Sepolia
    ///      only) stays zero on mainnet: that contract is never deployed there.
    string internal constant KEY_RATCHET_SPLIT = "RatchetTreasurySplit";
    string internal constant KEY_RATCHET_V2_BM = "RatchetV2BatchNFTMinter";
    /// @dev Progress-only key: the view has no book key (ViewRouter is the sole resolution path, story 078).
    string internal constant KEY_MINT_PAGE_VIEW = "MintPageView";

    function _v1() internal pure returns (address[3] memory u) {
        u = [UNIBOOST_EYE, UNIBOOST_SCX, UNIBOOST_FLX];
    }

    function _batchMinters() internal pure returns (address[3] memory b) {
        b = [EYE_BATCH_MINTER, SCX_BATCH_MINTER, FLX_BATCH_MINTER];
    }

    function _v2Key(uint256 i) internal pure returns (string memory) {
        return i == 0 ? KEY_EYE_V2 : (i == 1 ? KEY_SCX_V2 : KEY_FLX_V2);
    }

    function _v1Name(uint256 i) internal pure returns (string memory) {
        return i == 0 ? "UniboostEYE" : (i == 1 ? "UniboostSCX" : "UniboostFLX");
    }

    function _bmName(uint256 i) internal pure returns (string memory) {
        return i == 0 ? "EyeBatchNFTMinter" : (i == 1 ? "ScxBatchNFTMinter" : "FlxBatchNFTMinter");
    }

    /// @notice The config block refuses unset / zero / out-of-range values (Configuration Safety gate).
    function _requireConfig() internal pure {
        require(V2_GROWTH_BPS > 0 && V2_GROWTH_BPS <= 100, "config: V2_GROWTH_BPS unset or out of range");
        require(
            RATCHET_V2_GROWTH_BPS > 0 && RATCHET_V2_GROWTH_BPS <= 100,
            "config: RATCHET_V2_GROWTH_BPS unset or out of range"
        );
        require(V2_DONATION_SPLIT > 0 && V2_DONATION_SPLIT < 100, "config: V2_DONATION_SPLIT must be in (0,100)");
        _requireTreasuryConfig(TREASURY_SAFE, RATCHET_V2_NUDGE_SPLIT);
        require(MIN_SANE_PRICE > 0 && MIN_SANE_PRICE < MAX_SANE_PRICE, "config: price sanity band unset");
        if (!PRICES_FROM_LIVE_V1) {
            require(
                PRICE_OVERRIDE_EYE_V2 > 0 && PRICE_OVERRIDE_SCX_V2 > 0 && PRICE_OVERRIDE_FLX_V2 > 0
                    && PRICE_OVERRIDE_RATCHET_V2 > 0,
                "config: PRICES_FROM_LIVE_V1 is false but a PRICE_OVERRIDE_* is unset (zero)"
            );
        }
    }

    /// @dev Takes its inputs as arguments so a test can prove each refusal (the constants themselves are valid).
    function _requireTreasuryConfig(address treasury, uint256 nudgeSplit) internal pure {
        require(treasury != address(0), "config: TREASURY_SAFE is unset (zero)");
        require(treasury != OWNER, "config: TREASURY_SAFE is the OWNER Ledger - never");
        require(nudgeSplit > 0 && nudgeSplit < 100, "config: RATCHET_V2_NUDGE_SPLIT must be in (0,100)");
    }

    function _requireSanePrice(uint256 p, string memory what) internal pure {
        require(
            p >= MIN_SANE_PRICE && p <= MAX_SANE_PRICE,
            string.concat("price sanity: ", what, " outside [MIN_SANE_PRICE, MAX_SANE_PRICE]")
        );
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
            string.concat("address book: key ", key, " missing (stories 154 and 157 added it as a zero placeholder)")
        );
    }

    function _requireBooked(string memory book, string memory key, address pinned) internal pure {
        require(_bookAddress(book, key) == pinned, string.concat("address book ", key, " != pinned"));
    }

    /// @notice Every pinned constant equals its book entry; the five new keys exist (zero or filled).
    function _requireBookMatchesConstants() internal view {
        string memory book = _book();
        _requireBooked(book, "NFTMinter", NFT_MINTER);
        _requireBooked(book, "UniboostEYE", UNIBOOST_EYE);
        _requireBooked(book, "UniboostSCX", UNIBOOST_SCX);
        _requireBooked(book, "UniboostFLX", UNIBOOST_FLX);
        _requireBooked(book, "NudgeRatchet", NUDGE_RATCHET);
        _requireBooked(book, "UniPooler", UNI_POOLER);
        _requireBooked(book, "StepLockGate", STEP_LOCK_GATE);
        _requireBooked(book, "NudgeDiscountLockableBatchMinter", LOCKABLE_MINTER);
        _requireBooked(book, "NudgeStreamerV2", NUDGE_STREAMER_V2);
        _requireBooked(book, "MultiPoolerV2", MULTI_POOLER_V2);
        _requireBooked(book, "EyeBatchNFTMinter", EYE_BATCH_MINTER);
        _requireBooked(book, "ScxBatchNFTMinter", SCX_BATCH_MINTER);
        _requireBooked(book, "FlxBatchNFTMinter", FLX_BATCH_MINTER);
        _requireBooked(book, "RatchetBatchNFTMinter", RATCHET_BATCH_MINTER);
        _requireBooked(book, "ViewRouter", VIEW_ROUTER);
        _requireBooked(book, "Pauser", PAUSER_V2);
        _requireBooked(book, "USDC", USDC);
        _requireBooked(book, "WBTC", WBTC);
        _requireBooked(book, "PhUSD", PHUSD);
        _requireBookKeyPresent(book, KEY_EYE_V2);
        _requireBookKeyPresent(book, KEY_SCX_V2);
        _requireBookKeyPresent(book, KEY_FLX_V2);
        _requireBookKeyPresent(book, KEY_RATCHET_SPLIT);
        _requireBookKeyPresent(book, KEY_RATCHET_V2_BM);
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

    // ------------------------------------------------------------------ shared reads

    /// @notice A dispatcher's `_minter` (ATokenDispatcherV2 has no getter): a raw storage read, never a call.
    function _dispatcherMinter(address d) internal view returns (address) {
        return address(uint160(uint256(vm.load(d, DISPATCHER_MINTER_SLOT))));
    }

    function _price(uint256 index) internal view returns (uint256 p) {
        (, p,,) = IPNV2NFTMinter(NFT_MINTER).configs(index);
    }

    function _disabled(uint256 index) internal view returns (bool d) {
        (,,, d) = IPNV2NFTMinter(NFT_MINTER).configs(index);
    }

    function _dispatcherAt(uint256 index) internal view returns (address d) {
        (d,,,) = IPNV2NFTMinter(NFT_MINTER).configs(index);
    }

    /// @notice D11 guard 1: the codehash a fresh `DefaultDispatchHook` has in THIS build.
    function _defaultHookCodehash() internal pure returns (bytes32) {
        return keccak256(type(DefaultDispatchHook).runtimeCode);
    }

    /// @notice D5: the (lockable minter, USDC) stream exists and USDC is whitelisted. The splitter's setters check
    ///         neither, and without them every index-11 mint reverts. Shared by the preflight and the end state
    ///         (`stage` prefixes the message). The stream is never registered here: that resets its live window.
    function _requireStreamReady(string memory stage) internal view {
        (uint256 duration,,,) = IPNV2Streamer(NUDGE_STREAMER_V2).streams(LOCKABLE_MINTER, USDC);
        require(
            duration > 0, string.concat(stage, ": (lockable minter, USDC) stream is not registered on NudgeStreamerV2")
        );
        require(
            IPNV2Lockable(LOCKABLE_MINTER).isNudgeToken(USDC),
            string.concat(stage, ": USDC not whitelisted on lockable minter")
        );
    }

    /// @notice A positive check of what the treasury IS: a Safe that needs at least two signatures, that OWNER cannot
    ///         sign for, and that can receive USDC. Shared by the preflight and the verifier (`stage` prefixes the message).
    function _requireTreasurySafe(string memory stage) internal view {
        require(TREASURY_SAFE.code.length > 0, string.concat(stage, ": TREASURY_SAFE has no code (not a deployed Safe)"));
        (bool ok, uint256 threshold) = _readWord(TREASURY_SAFE, abi.encodeCall(IPNV2Safe.getThreshold, ()));
        require(ok, string.concat(stage, ": TREASURY_SAFE does not answer getThreshold() (not a Safe)"));
        require(threshold >= 2, string.concat(stage, ": TREASURY_SAFE threshold < 2 (one signer could empty it)"));
        uint256 ownerSigns;
        (ok, ownerSigns) = _readWord(TREASURY_SAFE, abi.encodeCall(IPNV2Safe.isOwner, (OWNER)));
        require(ok, string.concat(stage, ": TREASURY_SAFE does not answer isOwner() (not a Safe)"));
        require(ownerSigns == 0, string.concat(stage, ": OWNER is a signer of TREASURY_SAFE"));
        require(
            !IPNV2Blacklist(USDC).isBlacklisted(TREASURY_SAFE),
            string.concat(stage, ": TREASURY_SAFE is blacklisted by USDC (every index-11 mint would revert)")
        );
        console.log("TREASURY|Safe / threshold:", TREASURY_SAFE, threshold);
    }

    /// @dev One returned word, or ok = false when the call fails or returns less (so the caller can say why).
    function _readWord(address target, bytes memory data) internal view returns (bool ok, uint256 word) {
        bytes memory ret;
        (ok, ret) = target.staticcall(data);
        ok = ok && ret.length >= 32;
        if (ok) word = abi.decode(ret, (uint256));
    }

    // ------------------------------------------------------------------ end state (shared with the verifier)

    /// @notice The full post-cutover state, including the D11 inflation guards. Reverts with the first violation.
    /// @param v2 EYE V2, SCX V2, FLX V2 (indices 8/9/10). @param r Ratchet V2, the RatchetTreasurySplit (index 11).
    /// @param rbm RatchetV2BatchNFTMinter. @param view_ the MintPageView the ViewRouter must route "mint" to.
    function _requireEndState(address[3] memory v2, address r, address rbm, address view_) internal view {
        IPNV2NFTMinter nft = IPNV2NFTMinter(NFT_MINTER);
        bytes32 noOp = _defaultHookCodehash();
        address[3] memory v1 = _v1();

        // 1. The three V2 Uniboosts.
        for (uint256 i; i < 3; i++) {
            Uniboost u = Uniboost(v2[i]);
            string memory n = _v2Key(i);
            require(v2[i] != address(0) && v2[i].code.length > 0, string.concat("end state: ", n, " has no code"));
            require(u.owner() == OWNER, string.concat("end state: ", n, " owner != OWNER"));
            require(_dispatcherMinter(v2[i]) == NFT_MINTER, string.concat("end state: ", n, " minter != NFTMinterV2"));
            require(u.recipient() == LOCKABLE_MINTER, string.concat("end state: ", n, " recipient != lockable minter"));
            require(
                u.nudgeStreamer() == NUDGE_STREAMER_V2, string.concat("end state: ", n, " streamer != NudgeStreamerV2")
            );
            require(u.donationSplit() == V2_DONATION_SPLIT, string.concat("end state: ", n, " donationSplit != 50"));
            require(u.primeToken() == USDC, string.concat("end state: ", n, " prime != USDC"));
            require(
                u.targetToken() == Uniboost(v1[i]).targetToken() && u.targetPool() == Uniboost(v1[i]).targetPool(),
                string.concat("end state: ", n, " does not mirror its V1 target")
            );
            require(
                address(u.hook()).codehash == noOp,
                string.concat("end state: ", n, " hook is not DefaultDispatchHook (D11 guard 1)")
            );
            require(
                u.poolerAuthVersion(MULTI_POOLER_V2) == u.authVersion(),
                string.concat("end state: ", n, " does not authorise MultiPoolerV2")
            );
            require(!u.paused(), string.concat("end state: ", n, " is paused"));
            _requireIndex(v2[i], EYE_V2_INDEX + i, V2_GROWTH_BPS, n);
        }

        // 2. Ratchet V2: the RatchetTreasurySplit, wired and split as pinned, no-op hook; its stream is live.
        _requireSplitterEndState(r);
        _requireStreamReady("end state");
        require(nft.nextIndex() == NEXT_INDEX_AFTER, "end state: NFTMinterV2.nextIndex() != 12");

        // 3. D11 guard 2: V1 minting disabled for good (1/2/3 by this cutover, 7 since story 120).
        require(_disabled(EYE_V1_INDEX), "end state: index 1 (EYE V1) still mintable (D11 guard 2)");
        require(_disabled(SCX_V1_INDEX), "end state: index 2 (SCX V1) still mintable (D11 guard 2)");
        require(_disabled(FLX_V1_INDEX), "end state: index 3 (FLX V1) still mintable (D11 guard 2)");
        require(_disabled(RATCHET_V1_INDEX), "end state: index 7 (Ratchet V1) mintable (D11 guard 2)");

        // 4. StepLockGate (D7): accepts exactly 1,2,3,8,9,10,11; still enabled; parameters untouched.
        IPNV2Gate g = IPNV2Gate(STEP_LOCK_GATE);
        require(g.enabled(), "end state: StepLockGate is not enabled");
        require(g.maxPriceSpreadBps() == GATE_MAX_PRICE_SPREAD_BPS, "end state: gate maxPriceSpreadBps changed");
        require(g.maxReservedSteps() == GATE_MAX_RESERVED_STEPS, "end state: gate maxReservedSteps changed");
        require(g.relockCooldownHours() == GATE_RELOCK_COOLDOWN_HOURS, "end state: gate relockCooldownHours changed");
        for (uint256 i = 1; i <= RATCHET_V2_INDEX; i++) {
            bool want = i <= FLX_V1_INDEX || i >= EYE_V2_INDEX;
            require(
                g.acceptedIndex(i) == want,
                string.concat("end state: StepLockGate.acceptedIndex(", vm.toString(i), ") wrong")
            );
        }
        require(g.acceptedIndices().length == 7, "end state: StepLockGate accepted set is not exactly 1/2/3/8/9/10/11");

        // 5. Batch minters: Eye/Scx/Flx repointed to 8/9/10; RatchetV2BatchNFTMinter at 11. All nudgeless, OWNER's.
        address[3] memory bms = _batchMinters();
        for (uint256 i; i < 3; i++) {
            _requireBatchMinter(bms[i], EYE_V2_INDEX + i, _bmName(i));
        }
        require(rbm != address(0) && rbm.code.length > 0, "end state: RatchetV2BatchNFTMinter has no code");
        _requireBatchMinter(rbm, RATCHET_V2_INDEX, KEY_RATCHET_V2_BM);
        require(BatchNFTMinter(rbm).pauser() == address(0), "end state: RatchetV2BatchNFTMinter pauser != 0");
        require(
            !IPNV2PauserV2(PAUSER_V2).isRegistered(rbm),
            "end state: RatchetV2BatchNFTMinter is registered with PauserV2"
        );

        // 6. ViewRouter "mint" -> the new view; rows 8-11 (offsets 39/45/51/57, price at +1) read non-zero prices; the
        //    disabled flags (offsets 63-72, one per row) show V1 EYE/SCX/FLX/Ratchet closed and rows 8-11 open. The flags
        //    of indices 4 and 5 (66, 67) are not this cutover's business.
        require(view_ != address(0) && view_.code.length > 0, "end state: MintPageView has no code");
        require(view_ != OLD_MINT_PAGE_VIEW, "end state: MintPageView is still the pre-cutover view");
        require(IPNV2ViewRouter(VIEW_ROUTER).pages(MINT_PAGE) == view_, "end state: ViewRouter mint page != new view");
        require(IPNV2MintPageView(view_).nftMinter() == NFT_MINTER, "end state: MintPageView.nftMinter != NFTMinterV2");
        // Probe with an address that holds USDC, so row 11's balance field proves the row resolves the splitter's
        // primeToken() to USDC.
        uint256[] memory data = IPNV2MintPageView(view_).getData(NUDGE_STREAMER_V2);
        require(data.length == 73, "end state: MintPageView.getData length != 73");
        for (uint256 k; k < 4; k++) {
            uint256 off = 39 + 6 * k;
            require(data[off + 1] > 0, "end state: MintPageView row 8-11 price is zero");
            require(data[off + 5] == EYE_V2_INDEX + k, "end state: MintPageView row 8-11 index mismatch");
            require(data[69 + k] == 0, "end state: MintPageView shows a V2 row (8-11) as disabled");
        }
        require(
            data[63] == 1 && data[64] == 1 && data[65] == 1 && data[68] == 1,
            "end state: MintPageView does not show V1 rows 1/2/3/7 as disabled"
        );
        require(
            data[57 + 3] == IERC20(USDC).balanceOf(NUDGE_STREAMER_V2),
            "end state: MintPageView row 11 does not read the splitter's prime token (USDC)"
        );

        // 7. D11 guard 3: index-4 hook ratio <= the lockable minter's discountPercent.
        _requireIndex4RatioGuard();

        // 8. OWNER holds nothing of the new ids (they did not exist before this cutover).
        for (uint256 id = EYE_V2_INDEX; id <= RATCHET_V2_INDEX; id++) {
            require(nft.balanceOf(OWNER, id) == 0, "end state: OWNER holds a V2 / Ratchet V2 NFT");
        }
    }

    /// @notice Ratchet V2 (index 11). Never reads a Uniboost-only function: the splitter has no donationSplit, pool or
    ///         pooler authorisation.
    function _requireSplitterEndState(address r) internal view {
        require(r != address(0) && r.code.length > 0, "end state: RatchetTreasurySplit has no code");
        RatchetTreasurySplit u = RatchetTreasurySplit(r);
        require(u.owner() == OWNER, "end state: RatchetTreasurySplit owner != OWNER");
        require(_dispatcherMinter(r) == NFT_MINTER, "end state: RatchetTreasurySplit minter != NFTMinterV2");
        require(u.recipient() == LOCKABLE_MINTER, "end state: RatchetTreasurySplit recipient != lockable minter");
        require(u.nudgeStreamer() == NUDGE_STREAMER_V2, "end state: RatchetTreasurySplit streamer != NudgeStreamerV2");
        require(u.primeToken() == USDC, "end state: RatchetTreasurySplit prime != USDC");
        require(u.treasury() != OWNER, "end state: RatchetTreasurySplit treasury is OWNER");
        _requireSplitterTuning(u.treasury(), u.nudgeSplit());
        require(
            address(u.hook()).codehash == _defaultHookCodehash(),
            "end state: RatchetTreasurySplit hook is not DefaultDispatchHook (D11 guard 1)"
        );
        require(!u.paused(), "end state: RatchetTreasurySplit is paused");
        _requireIndex(r, RATCHET_V2_INDEX, RATCHET_V2_GROWTH_BPS, KEY_RATCHET_SPLIT);

        // Never a revert: anyone can send the splitter dust, and that must not block the cutover or the verifier.
        uint256 stray = IERC20(USDC).balanceOf(r);
        if (stray > 0) {
            console.log("WARN|stray USDC on RatchetTreasurySplit (6dp), harmless; clear it per the runbook:", stray);
        }
    }

    /// @dev Treasury and split equal the pins, or a message telling a retune from a kill switch (D11 guard 4).
    function _requireSplitterTuning(address treasury, uint256 nudgeSplit) internal pure {
        if (treasury == TREASURY_SAFE && nudgeSplit == RATCHET_V2_NUDGE_SPLIT) return;
        string memory what = treasury != TREASURY_SAFE
            ? string.concat("treasury ", vm.toString(treasury), " != pinned TREASURY_SAFE")
            : string.concat("nudgeSplit ", vm.toString(nudgeSplit), " != pinned ", vm.toString(RATCHET_V2_NUDGE_SPLIT));
        string memory why = treasury == address(0) || nudgeSplit == 100
            ? "KILL SWITCH (100% to the pot): red is expected, and the constants cannot be changed to match. To resume a partly broadcast cutover, restore the pinned values on chain."
            : nudgeSplit == 0
                ? "Split 0 sends nothing to the pot and cannot be pinned: set a split of 1-99 on chain."
                : "RETUNE: if it was deliberate, update TREASURY_SAFE / RATCHET_V2_NUDGE_SPLIT in the CONFIG BLOCK to match.";
        revert(string.concat("end state: RatchetTreasurySplit ", what, ". ", why));
    }

    function _requireIndex(address d, uint256 index, uint256 growth, string memory n) internal view {
        IPNV2NFTMinter nft = IPNV2NFTMinter(NFT_MINTER);
        require(nft.dispatcherToIndex(d) == index, string.concat("end state: ", n, " is not at its NFTMinterV2 index"));
        (address at, uint256 p, uint256 gb, bool dis) = nft.configs(index);
        require(at == d, string.concat("end state: configs(index).dispatcher != ", n));
        require(gb == growth, string.concat("end state: ", n, " growth bps wrong"));
        require(!dis, string.concat("end state: ", n, " index is disabled"));
        _requireSanePrice(p, n);
    }

    function _requireBatchMinter(address bm, uint256 index, string memory n) internal view {
        BatchNFTMinter b = BatchNFTMinter(bm);
        require(b.owner() == OWNER, string.concat("end state: ", n, " owner != OWNER"));
        require(address(b.tokenMinter()) == NFT_MINTER, string.concat("end state: ", n, " tokenMinter != NFTMinterV2"));
        require(b.dispatcherIndex() == index, string.concat("end state: ", n, " dispatcherIndex wrong"));
        require(b.nudgeSize() == 0, string.concat("end state: ", n, " nudgeSize != 0"));
        require(b.nudgePaymentToken() == address(0), string.concat("end state: ", n, " nudgePaymentToken != 0"));
        require(!b.paused(), string.concat("end state: ", n, " is paused"));
    }

    /// @notice D11 guard 3 (docs/protocol-nft-v2-lock-pricing-model.md §5.3): the lockable minter's mint-debt hook
    ///         (also index 4's UniPooler hook) has `ratio() <= discountPercent()`.
    function _requireIndex4RatioGuard() internal view {
        IPNV2Lockable l = IPNV2Lockable(LOCKABLE_MINTER);
        uint256 disc = l.discountPercent();
        address h = l.mintDebtHook();
        require(h != address(0), "inflation guard: lockable minter has no mintDebtHook");
        require(uint256(IPNV2RatioHook(h).ratio()) <= disc, "inflation guard: index-4 hook ratio > discountPercent");
        address h4 = address(Uniboost(UNI_POOLER).hook());
        if (h4 != h) {
            require(
                uint256(IPNV2RatioHook(h4).ratio()) <= disc, "inflation guard: UniPooler hook ratio > discountPercent"
            );
        }
    }
}

/**
 * @title DeployMainnetProtocolNftV2  (phStaging2:156, epic protocol-nft-v2)
 * @notice Mainnet cutover to the V2 protocol NFTs. Design: `docs/2026-12-19-protocol-nft-v2-and-ratchet-v2-plan.md`;
 *         pricing and inflation guards: `docs/protocol-nft-v2-lock-pricing-model.md` (phStaging2:152). Runbook:
 *         `docs/runbooks/protocol-nft-v2-cutover.md`. Every transaction is sent by OWNER `0xCad1...D0B6` (the
 *         Ledger), in this order:
 *
 *  1. Preflight (no tx): book == pins; nextIndex 8; V1 configs (1/2/3 enabled at 2 bp, 6/7 disabled); (lockable,
 *     USDC) stream registered and USDC whitelisted; StepLockGate enabled and accepting exactly 1/2/3 among 1..11;
 *     MultiPoolerV2 live and authorised on V1; batch minters OWNER's at 1/2/3, nudgeless; live prices read and
 *     logged; config block refuses unset values; the treasury is a Safe (code, threshold >= 2, OWNER not a signer,
 *     not blacklisted by USDC); ETH budget; the five new book keys zero OR adopted from progress.
 *  2. Deploy + wire EYE V2 / SCX V2 / FLX V2 (stock `Uniboost`, constructed from the V1 counterpart's prime, router,
 *     target pool and target token): `setMinter(NFTMinterV2)`, `setRecipient(lockable minter)`,
 *     `setNudgeStreamer(NudgeStreamerV2)`, `setDonationSplit(50)`, and metadata copied from the V1 counterpart (D9:
 *     only sent when it differs; V1 metadata is empty on mainnet, so no `setMetadata` tx is expected).
 *     Then Ratchet V2, a `RatchetTreasurySplit(USDC, OWNER)` (phStaging2:161): the same minter, recipient and streamer,
 *     then `setTreasury(TREASURY_SAFE)` and `setNudgeSplit(60)`, and metadata copied from the NudgeRatchet. Each mint
 *     sends 60% to the nudge pot and 40% to the treasury Safe. All of it is asserted again immediately before index 11
 *     is registered, so 11 is never mintable at another split. ONCE INDEX 11 IS REGISTERED A RE-RUN SENDS NOTHING TO
 *     THE SPLITTER: that would undo a later retune or kill switch. The end-state check reports any mismatch instead.
 *     NO `setHook`: every dispatcher keeps its constructor's `DefaultDispatchHook`.
 *  3. `setAuthorizedPooler(MultiPoolerV2, true)` on the three V2 Uniboosts only (Ratchet V2 has no pooler).
 *  4. `registerDispatcher` 8 (EYE V2), 9 (SCX V2), 10 (FLX V2), 11 (Ratchet V2), in that order, each index read back.
 *  5. `StepLockGate.setAcceptedIndex(8..11, true)`. NEVER `disable()` / `enable()` (D7: the live spread is ~120 bp
 *     against maxPriceSpreadBps 10, so `enable()` would revert).
 *  6. Batch minters (D8): Eye/Scx/Flx batch minters `setDispatcherIndex(8/9/10)` (addresses and UI keys stable);
 *     a NEW nudgeless `BatchNFTMinter` for Ratchet V2 (`RatchetV2BatchNFTMinter`, index 11; story 154 Decision 3:
 *     repointing the old nudge-40 RatchetBatchNFTMinter is not provably safe). The old RatchetBatchNFTMinter (index 7)
 *     is left untouched.
 *  7. Deploy the new `MintPageView` (rows 8-11, disabled flags) with the live view's constructor arguments, then
 *     `ViewRouter.setPage(keccak256("mint"), view)`.
 *  8. `setDispatcherDisabled(1/2/3, true)` LAST among the mint-affecting steps: 8-11 are mintable, accepted on the
 *     gate, and the UI's batch minters already point at them before V1 closes, so there is never a window with no
 *     mintable protocol token.
 *
 *  V1 STAKERS AND HOOKS STAY LIVE: the V1 Uniboost stakers (UniboostStakerEYE/SCX/FLX) and the V1 mint-debt hooks are
 *  untouched and stay registered on PauserV2, so V1 holders still claim and exit. `burn` ignores `disabled`, so V1
 *  holders keep Bonfire and the lock.
 *
 *  PAUSERV2 (D4): design §5.2 does NOT apply. Uniboosts have no `pauser()` / `setPauser` (their `pause()` is
 *  onlyMinter, via NFTMinterV2's own pause), and none of the V1 Uniboosts, V1 hooks or the ratchet dispatcher are in
 *  `PauserV2.getPausableContracts()`. So there is nothing to unregister and the new dispatchers cannot register; the
 *  new batch minter is not registered either (as the Eye/Scx/Flx/Wbtc batch minters, `pauser() == 0`). No PauserV2
 *  call is made.
 *
 *  V1 LP (D3): the LP each V1 Uniboost has pooled stays on that V1 dispatcher. It is never rescued here, and never to
 *  OWNER; it is recoverable later only contract-to-contract. Whatever USDC the V1 Uniboosts still hold unpooled
 *  (`V1_RESIDUAL|` in the verifier) is pooled by a separate human-run `uniboost:multipool` (story 155), documented in
 *  the runbook, NOT inside this script.
 *
 *  STREAMS (D5): `registerStream` is NEVER called (it resets the live stream window); preflight asserts the
 *  (lockable minter, USDC) stream exists and USDC is whitelisted on the lockable minter instead.
 *
 *  PRICES (D2): see the CONFIG BLOCK in ProtocolNftV2MainnetBase (source and values).
 *
 *  NO FUNDS MOVE. OWNER's ETH (must not rise), USDC, WBTC, phUSD and every NFTMinterV2 id 0..11 balance are asserted
 *  EXACTLY unchanged after EVERY transaction (`_begin`/`_end`), in forge's local pass before signing. The treasury
 *  Safe's USDC is asserted unchanged over the whole run (here only, not in the shared verifier: real mints raise it).
 *
 *  RESUMABLE. Every step is skipped when already done on-chain, so re-running the same key finishes a partial broadcast
 *  from any stopping point. Recorded CREATEs are adopted from the progress file, each after an identity check
 *  (`_isOurs`); a book entry with no progress record is refused (double deployment). A broadcast refuses to start while
 *  OWNER has any transaction in flight (`_requireNothingInFlight`). With nothing in flight, a recorded CREATE with no
 *  code, or whose address another contract took, never landed: it is ignored and redeployed, and the next progress write
 *  replaces its entry (`_recordedLanded` lists the cases still refused). The progress file is never edited or deleted by
 *  hand (phStaging2:159, 162). A resume RE-APPLIES every setter whose live value differs from the plan, so it prints all
 *  the transactions it is about to send (`RESUME_TX|`). Resume from the commit that was broadcast.
 *
 *  A RE-RUN OF A FINISHED CUTOVER SENDS NOTHING AND WRITES NOTHING (`_finished`, phStaging2:162): it must not undo a kill
 *  switch or a retune. It only checks the end state, so it reverts, by design, while the live state differs from the plan.
 *
 *  PROGRESS: `server/deployments/progress.protocol-nft-v2.1.json`, written ONLY under PROTOCOL_NFT_V2_BROADCAST=true
 *  (the :broadcast key), in forge's LOCAL pass, before anything is signed: each PLANNED CREATE's address + nonce
 *  (`pending`), the start prices used, and the planned steps. `configSteps` and `stage` describe that plan; neither is
 *  proof that a transaction was sent or landed. scripts/confirm-protocol-nft-v2-progress.js flips it to `completed`
 *  from receipts + live code; scripts/patch-mainnet-addresses-protocol-nft-v2.js then fills the five zero placeholders.
 *
 * Preview:   npm run protocol-nft-v2:preview     (PREVIEW_MODE=true: OWNER prank on a fork, nothing signed)
 * Broadcast: npm run protocol-nft-v2:broadcast   (THE HUMAN ONLY, Ledger m/44'/60'/46'/0/0; never run by a story)
 * Verify:    npm run protocol-nft-v2:verify      (read-only)
 */
contract DeployMainnetProtocolNftV2 is ProtocolNftV2MainnetBase {
    /// @dev Gas budget of a fresh run: 43 txs (6 CREATEs: 3 Uniboosts and the RatchetTreasurySplit, each also creating its
    ///      DefaultDispatchHook, the batch minter and the view; 37 calls). Measured on the fork test at block 26,663,926
    ///      (story 162): ~21.4M including harness overhead, `test/ProtocolNftV2.fork.t.sol::test_fork_gasBudget`; 25M
    ///      leaves ~17% headroom, and `_requiredOwnerEth` adds a further 20% (0.009 ETH at 0.3 gwei).
    uint256 internal constant CUTOVER_GAS_BUDGET = 25_000_000;
    uint256 internal constant PREVIEW_DEFAULT_GAS_PRICE_WEI = 300_000_000;

    Uniboost[3] public v2;
    /// @dev Ratchet V2's dispatcher (index 11). Not to be confused with `ratchetV2BatchMinter`, the batch minter.
    RatchetTreasurySplit public ratchetSplitter;
    BatchNFTMinter public ratchetV2BatchMinter;
    MintPageView public mintPageView;

    /// @dev Start prices this run registered (or found registered): EYE V2, SCX V2, FLX V2, Ratchet V2.
    uint256[4] public startPrices;

    uint256 public txCount;
    uint256 public ownerInvariantChecks;
    uint256 public deployedThisRun;
    uint256 public adoptedCount;

    bool internal isPreview;
    string internal currentStep;
    string[] internal stepsSent;
    string[] internal priorSteps;
    mapping(bytes32 => uint256) internal createNonceOf;
    bool internal nothingInFlight;

    struct OwnerSnapshot {
        uint256 eth;
        uint256 usdc;
        uint256 wbtc;
        uint256 phusd;
        uint256[] nftBalances;
    }

    OwnerSnapshot internal ownerBefore;
    uint256 internal safeUsdcBefore;

    error OwnerBalanceChanged(string stage, address asset, uint256 id, uint256 before, uint256 afterBal);
    error TreasuryBalanceChanged(uint256 before, uint256 afterBal);

    function v2At(uint256 i) external view returns (address) {
        return address(v2[i]);
    }

    function run() external {
        console.log("=================================================");
        console.log("  PROTOCOL-NFT-V2 CUTOVER - MAINNET (phStaging2:156)");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        isPreview = _previewModeFromEnv();
        console.log(
            isPreview ? "Mode: PREVIEW (OWNER prank, nothing signed, no progress written)" : "Mode: BROADCAST (Ledger)"
        );
        if (!isPreview) require(_sender() == OWNER, "broadcast sender must be OWNER (--sender + Ledger)");

        _requireConfig();
        _requireBookMatchesConstants();
        // Every broadcast, not only a resume with a codeless entry: a pending CALL must stop a re-run too.
        if (!isPreview) _requireNothingInFlight();
        _adoptFromProgress();
        // Before the preflight and the budget: a finished cutover must not fail on messages about a broadcast.
        if (_finished()) {
            _checkFinished();
            return;
        }
        _preflight();
        _snapshotOwnerBalances();
        safeUsdcBefore = IERC20(USDC).balanceOf(TREASURY_SAFE);
        if (isPreview) _logOwnerEthBudget();
        else _requireBroadcastBudget();

        _step2_deployAndWire();
        _step3_authorisePooler();
        _step4_register();
        _step5_acceptOnGate();
        _step6_batchMinters();
        _step7_mintPageView();
        _step8_disableV1();

        if (adoptedCount > 0) _printResumeList();
        _requireRecordedEndState();
        _assertOwnerBalancesUnchanged("final");
        _assertSafeUsdcUnchanged();
        if (!isPreview) _writeProgress();

        _logAddresses();
        console.log("Transactions sent (or simulated):", txCount);
        console.log("OWNER invariant checks:", ownerInvariantChecks);
        if (isPreview) {
            console.log(
                "PREVIEW: nothing broadcast, progress file NOT written (preview CREATE addresses are fork-local)."
            );
        }
    }

    function _logAddresses() internal view {
        console.log("UniboostEYEV2           :", address(v2[0]));
        console.log("UniboostSCXV2           :", address(v2[1]));
        console.log("UniboostFLXV2           :", address(v2[2]));
        console.log("RatchetTreasurySplit    :", address(ratchetSplitter));
        console.log("RatchetV2BatchNFTMinter :", address(ratchetV2BatchMinter));
        console.log("MintPageView (new)      :", address(mintPageView));
    }

    function _requireRecordedEndState() internal view {
        _requireEndState(
            [address(v2[0]), address(v2[1]), address(v2[2])],
            address(ratchetSplitter),
            address(ratchetV2BatchMinter),
            address(mintPageView)
        );
    }

    // =====================================================================
    // Re-run of a finished cutover (phStaging2:162, audit pps79l1)
    // =====================================================================

    /// @notice Whether there is nothing left to send. The setters would otherwise be re-sent wherever the owner has used a
    ///         kill switch or retuned since. Read from the confirmer's status and the chain only: `configSteps` and `stage`
    ///         are the plan, so they say "complete" for a broadcast that stopped after its first transaction.
    function _finished() internal view returns (bool) {
        return BroadcastResumeGuard.finished(
            keccak256(bytes(_progressString(".deploymentStatus"))) == keccak256("completed"), _completeOnChain()
        );
    }

    /// @dev V1 is disabled last, so it marks completion. An adopted address is non-zero only after its identity check.
    function _completeOnChain() internal view returns (bool) {
        for (uint256 i; i < 3; i++) {
            if (address(v2[i]) == address(0) || !_disabled(EYE_V1_INDEX + i)) return false;
        }
        return address(ratchetSplitter) != address(0) && address(ratchetV2BatchMinter) != address(0)
            && address(mintPageView) != address(0)
            && IPNV2NFTMinter(NFT_MINTER).nextIndex() == NEXT_INDEX_AFTER;
    }

    /// @dev Sends nothing and leaves the progress file alone: only the confirmer sets `completed`.
    function _checkFinished() internal view {
        console.log("\n=== The cutover is already complete: NO TRANSACTION WILL BE SENT ===");
        console.log("Checking the end state. If this reverts, nothing is broken and nothing was sent: the live state");
        console.log("differs from the plan, e.g. a kill switch is on or the owner retuned a value since.");
        _requireRecordedEndState();
        _logAddresses();
        console.log("Nothing to do: the end state holds, no transaction sent, progress file not written.");
    }

    /// @notice A resume re-applies every setter whose live value differs from the plan, so the human must see the list. A
    ///         fresh run prints none.
    function _printResumeList() internal {
        console.log("\n=== THIS IS A RESUME: THE TRANSACTIONS ABOUT TO BE SENT ===");
        console.log("Any setter listed here OVERWRITES a value the owner changed since the first run. Read the list.");
        for (uint256 i; i < stepsSent.length; i++) {
            _logResumeStep(stepsSent[i]);
        }
    }

    /// @dev `virtual` so a test can read the list.
    function _logResumeStep(string memory step) internal virtual {
        console.log(string.concat("RESUME_TX|", step));
    }

    // =====================================================================
    // Adopt recorded contracts
    // =====================================================================

    function _adoptFromProgress() internal {
        _loadPriorSteps();
        for (uint256 i; i < 3; i++) {
            v2[i] = Uniboost(_adopt(_v2Key(i), true));
        }
        ratchetSplitter = RatchetTreasurySplit(_adopt(KEY_RATCHET_SPLIT, true));
        ratchetV2BatchMinter = BatchNFTMinter(_adopt(KEY_RATCHET_V2_BM, true));
        mintPageView = MintPageView(_adopt(KEY_MINT_PAGE_VIEW, false));
    }

    /// @dev A recorded CREATE is adopted when it is on-chain, and ignored (address 0, so its step redeploys it) when it never
    ///      landed. A book entry with no progress record is refused.
    function _adopt(string memory key, bool booked_) internal returns (address recorded) {
        recorded = _progressAddr(key);
        address booked = booked_ ? _bookAddress(_book(), key) : address(0);
        if (recorded != address(0)) {
            require(
                booked == address(0) || booked == recorded,
                string.concat("address book ", key, " != progress file ", key)
            );
            if (!_recordedLanded(key, recorded, booked != address(0))) return address(0);
            adoptedCount++;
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

    /// @notice Whether a recorded CREATE is on-chain. The progress file lists PLANNED CREATEs, so one with no code was
    ///         never sent, or its nonce was consumed without creating it, provided OWNER has nothing in flight. One whose
    ///         address holds ANOTHER contract never landed either: an unrelated OWNER deployment took its nonce (audit
    ///         pps79l2). Refused even then: an entry that was live before (in the book, or confirmed), and one this script
    ///         did not write (no create nonce, or an address that nonce does not give).
    function _recordedLanded(string memory key, address recorded, bool booked) internal returns (bool) {
        bool hasCode = recorded.code.length > 0;
        BroadcastResumeGuard.Occupant o = BroadcastResumeGuard.occupant(hasCode, hasCode && _isOurs(key, recorded));
        if (o == BroadcastResumeGuard.Occupant.Ours) return true;
        bool foreign = o == BroadcastResumeGuard.Occupant.Foreign;
        _requireNothingInFlight();

        string memory path = string.concat(".contracts.", key);
        string memory noncePath = string.concat(path, ".createNonce");
        bool hasNonce = vm.keyExistsJson(_progressJson(), noncePath);
        BroadcastResumeGuard.Codeless c = BroadcastResumeGuard.codeless(
            booked,
            _progressBool(string.concat(path, ".deployed")),
            hasNonce,
            recorded,
            hasNonce ? vm.computeCreateAddress(OWNER, _progressUint(noncePath)) : address(0)
        );
        if (c != BroadcastResumeGuard.Codeless.NeverLanded) {
            revert(
                string.concat(
                    "Progress names a ",
                    key,
                    foreign ? " at an address that holds ANOTHER contract, and " : " with NO CODE, but ",
                    _whyNotRedeployed(c, foreign),
                    " Do NOT delete the progress file."
                )
            );
        }
        console.log(
            foreign
                ? string.concat("FOREIGN|", key, " (another contract took the recorded address, will be redeployed)")
                : string.concat("IGNORED|", key, " (recorded but never landed, will be redeployed)"),
            recorded
        );
        return false;
    }

    function _whyNotRedeployed(BroadcastResumeGuard.Codeless c, bool foreign) internal pure returns (string memory) {
        // Code that is there is no RPC fault. Our own contract can look foreign only to another build of this script.
        string memory advice = foreign
            ? " Refusing a double deployment: resume from the commit that deployed it, or stop and investigate."
            : " Refusing a double deployment: retry, or use another RPC.";
        if (c == BroadcastResumeGuard.Codeless.Booked) {
            return string.concat("the address book already holds it, so it was live.", advice);
        }
        if (c == BroadcastResumeGuard.Codeless.Confirmed) {
            return string.concat("the confirmer saw it live (deployed = true).", advice);
        }
        if (c == BroadcastResumeGuard.Codeless.NoCreateNonce) {
            return "it has no createNonce, which this script always writes. Restore the file as the script wrote it.";
        }
        return "its address is not the one OWNER's createNonce gives. Restore the file as the script wrote it.";
    }

    /// @notice Whether `a` is the contract this cutover deploys under `key`. Only what cannot change after deployment
    ///         counts. `owner()` proves nothing (an `InvoicePaymentHelper` from the same Ledger has the same owner), and if a
    ///         changed value meant "foreign" the script would deploy a second copy of our own contract. Wrong owners and a
    ///         wrong splitter prime are refused by the preflight instead. Low-level reads: a typed getter on a foreign
    ///         contract reverts with no message.
    function _isOurs(string memory key, address a) internal view returns (bool) {
        bytes32 k = keccak256(bytes(key));
        for (uint256 i; i < 3; i++) {
            if (k != keccak256(bytes(_v2Key(i)))) continue;
            Uniboost src = Uniboost(_v1()[i]);
            return _answers(a, "primeToken()", src.primeToken()) && _answers(a, "router()", src.router())
                && _answers(a, "targetToken()", src.targetToken()); // tells the three apart
        }
        if (k == keccak256(bytes(KEY_RATCHET_SPLIT))) {
            (bool prime,) = _readWord(a, abi.encodeWithSignature("primeToken()"));
            (bool treasury,) = _readWord(a, abi.encodeWithSignature("treasury()"));
            (bool split,) = _readWord(a, abi.encodeWithSignature("nudgeSplit()"));
            return prime && treasury && split;
        }
        // No immutables, so the runtime code of this build is the deployed code.
        if (k == keccak256(bytes(KEY_RATCHET_V2_BM))) return a.codehash == keccak256(type(BatchNFTMinter).runtimeCode);
        return _answers(a, "nftMinter()", NFT_MINTER) && _answers(a, "burnRecorder()", BURN_RECORDER)
            && _answers(a, "eye()", EYE) && _answers(a, "scx()", SCX) && _answers(a, "flax()", FLAX)
            && _answers(a, "usds()", USDS) && _answers(a, "wbtc()", WBTC) && _answers(a, "usdc()", USDC);
    }

    /// @dev `target` answers `getter` with exactly the address `want`.
    function _answers(address target, string memory getter, address want) internal view returns (bool) {
        (bool ok, uint256 word) = _readWord(target, abi.encodeWithSignature(getter));
        return ok && word == uint256(uint160(want));
    }

    /// @notice Refuse unless OWNER's pending nonce equals the FORK's nonce (not an RPC "latest" count: see
    ///         BroadcastResumeGuard). A broadcast checks on every run; a preview only when a recorded entry has no
    ///         code or holds another contract.
    function _requireNothingInFlight() internal {
        if (nothingInFlight) return;
        uint256 confirmed = vm.getNonce(OWNER);
        uint256 pending = _ownerPendingNonce();
        console.log("NONCE_GUARD|OWNER confirmed / pending nonce:", confirmed, pending);
        BroadcastResumeGuard.Nonces n = BroadcastResumeGuard.nonces(pending, confirmed);
        require(
            n != BroadcastResumeGuard.Nonces.InFlight,
            string.concat(
                "OWNER has a transaction in flight at nonce ",
                vm.toString(confirmed),
                " (pending nonce ",
                vm.toString(pending),
                "). Wait for it to be mined, or replace it, then re-run. Do NOT delete the progress file."
            )
        );
        require(
            n != BroadcastResumeGuard.Nonces.RpcLagging,
            string.concat(
                "The RPC is lagging: it reports OWNER's pending nonce as ",
                vm.toString(pending),
                ", below the confirmed nonce ",
                vm.toString(confirmed),
                ". Retry, or use another RPC. Do NOT delete the progress file."
            )
        );
        nothingInFlight = true;
    }

    /// @dev The dispatcher this cutover registers (or registered) at `index` (8..11), or 0 if not adopted.
    function _ours(uint256 index) internal view returns (address) {
        if (index == RATCHET_V2_INDEX) return address(ratchetSplitter);
        return address(v2[index - EYE_V2_INDEX]);
    }

    // =====================================================================
    // Preflight: refuse any unexpected state rather than guess
    // =====================================================================

    function _preflight() internal view {
        console.log("\n=== Step 1: Preflight ===");
        IPNV2NFTMinter nft = IPNV2NFTMinter(NFT_MINTER);
        address[3] memory v1 = _v1();

        // Code everywhere.
        require(NFT_MINTER.code.length > 0, "preflight: NFTMinterV2 has no code");
        for (uint256 i; i < 3; i++) {
            require(v1[i].code.length > 0, string.concat("preflight: ", _v1Name(i), " has no code"));
        }
        require(STEP_LOCK_GATE.code.length > 0, "preflight: StepLockGate has no code");
        require(LOCKABLE_MINTER.code.length > 0, "preflight: lockable minter has no code");
        require(NUDGE_STREAMER_V2.code.length > 0, "preflight: NudgeStreamerV2 has no code");
        require(MULTI_POOLER_V2.code.length > 0, "preflight: MultiPoolerV2 has no code");
        require(VIEW_ROUTER.code.length > 0, "preflight: ViewRouter has no code");
        require(OLD_MINT_PAGE_VIEW.code.length > 0, "preflight: the live MintPageView has no code");

        // Ownership of everything this cutover writes to.
        require(nft.owner() == OWNER, "preflight: NFTMinterV2 owner != OWNER");
        require(IPNV2Gate(STEP_LOCK_GATE).owner() == OWNER, "preflight: StepLockGate owner != OWNER");
        require(IPNV2ViewRouter(VIEW_ROUTER).owner() == OWNER, "preflight: ViewRouter owner != OWNER");
        require(Uniboost(MULTI_POOLER_V2).owner() == OWNER, "preflight: MultiPoolerV2 owner != OWNER");

        // Index layout: fresh run = nextIndex 8; a resume may have registered some of 8..11, each must be ours.
        uint256 next = nft.nextIndex();
        require(
            next >= NEXT_INDEX_BEFORE && next <= NEXT_INDEX_AFTER, "preflight: NFTMinterV2.nextIndex() not in 8..12"
        );
        if (next == NEXT_INDEX_BEFORE) console.log("NFTMinterV2.nextIndex() == 8 (fresh run)");
        for (uint256 idx = NEXT_INDEX_BEFORE; idx < next; idx++) {
            require(
                _ours(idx) != address(0) && _dispatcherAt(idx) == _ours(idx),
                string.concat(
                    "preflight: index ",
                    vm.toString(idx),
                    " is registered but is not this cutover's recorded dispatcher"
                )
            );
        }
        bool allRegistered = next == NEXT_INDEX_AFTER;

        // V1 Uniboosts at 1/2/3: wiring as planned; enabled at 2 bp (or disabled only by a resumed run of THIS script,
        // which disables them last, after all four new indices exist).
        for (uint256 i; i < 3; i++) {
            Uniboost u = Uniboost(v1[i]);
            string memory n = _v1Name(i);
            (address d, uint256 p, uint256 gb, bool dis) = nft.configs(EYE_V1_INDEX + i);
            require(d == v1[i], string.concat("preflight: configs(1/2/3).dispatcher != ", n));
            require(gb == V1_GROWTH_BPS, string.concat("preflight: ", n, " growth != 2 bp"));
            require(!dis || allRegistered, string.concat("preflight: ", n, " disabled before the V2 indices exist"));
            _requireSanePrice(p, n);
            require(u.owner() == OWNER, string.concat("preflight: ", n, " owner != OWNER"));
            require(u.primeToken() == USDC, string.concat("preflight: ", n, " prime != USDC"));
            require(u.recipient() == LOCKABLE_MINTER, string.concat("preflight: ", n, " recipient != lockable minter"));
            require(u.nudgeStreamer() == NUDGE_STREAMER_V2, string.concat("preflight: ", n, " streamer != V2"));
            require(u.donationSplit() == V2_DONATION_SPLIT, string.concat("preflight: ", n, " donationSplit != 50"));
            require(
                u.poolerAuthVersion(MULTI_POOLER_V2) == u.authVersion(),
                string.concat("preflight: ", n, " does not authorise MultiPoolerV2")
            );
            require(
                _dispatcherMinter(v1[i]) == NFT_MINTER,
                string.concat("preflight: ", n, " minter slot != NFTMinterV2 (storage layout assumption broken)")
            );
            console.log(string.concat("LIVE_PRICE|", n, " (6dp USDC):"), p);
        }
        // 6 and 7 disabled; 7 is the NudgeRatchet.
        require(_disabled(6), "preflight: index 6 is not disabled");
        require(_dispatcherAt(RATCHET_V1_INDEX) == NUDGE_RATCHET, "preflight: configs(7).dispatcher != NudgeRatchet");
        require(_disabled(RATCHET_V1_INDEX), "preflight: index 7 is not disabled");

        // D5: the (lockable, USDC) stream exists and USDC is whitelisted.
        _requireStreamReady("preflight");

        // phStaging2:161: 40% of every index-11 mint goes here.
        _requireTreasurySafe("preflight");

        // D7: gate enabled, parameters as read, accepting exactly 1/2/3 among 1..11 (8..11 only if a resume did it).
        IPNV2Gate g = IPNV2Gate(STEP_LOCK_GATE);
        require(g.enabled(), "preflight: StepLockGate is not enabled");
        require(g.minter() == LOCKABLE_MINTER, "preflight: StepLockGate minter != lockable minter");
        require(g.maxPriceSpreadBps() == GATE_MAX_PRICE_SPREAD_BPS, "preflight: gate maxPriceSpreadBps != 10");
        require(g.maxReservedSteps() == GATE_MAX_RESERVED_STEPS, "preflight: gate maxReservedSteps != 10");
        require(g.relockCooldownHours() == GATE_RELOCK_COOLDOWN_HOURS, "preflight: gate relockCooldownHours != 1");
        for (uint256 i = 1; i <= RATCHET_V2_INDEX; i++) {
            bool accepted = g.acceptedIndex(i);
            if (i <= FLX_V1_INDEX) {
                require(accepted, "preflight: StepLockGate does not accept V1 index 1/2/3");
            } else if (i < EYE_V2_INDEX) {
                require(!accepted, "preflight: StepLockGate accepts an index in 4..7");
            } else if (accepted) {
                require(i < next, "preflight: StepLockGate accepts an unregistered index in 8..11");
            }
        }

        // D11 guard 3 already holds (this cutover does not touch it, but refuses to run on a broken guard).
        _requireIndex4RatioGuard();

        // Batch minters: OWNER's, NFTMinterV2, nudgeless, at their V1 index (or the V2 one after a resume).
        address[3] memory bms = _batchMinters();
        for (uint256 i; i < 3; i++) {
            BatchNFTMinter b = BatchNFTMinter(bms[i]);
            string memory n = _bmName(i);
            require(b.owner() == OWNER, string.concat("preflight: ", n, " owner != OWNER"));
            require(address(b.tokenMinter()) == NFT_MINTER, string.concat("preflight: ", n, " tokenMinter"));
            require(
                b.nudgeSize() == 0 && b.nudgePaymentToken() == address(0),
                string.concat("preflight: ", n, " has a nudge")
            );
            uint256 bi = b.dispatcherIndex();
            require(
                bi == EYE_V1_INDEX + i || (bi == EYE_V2_INDEX + i && EYE_V2_INDEX + i < next),
                string.concat("preflight: ", n, " dispatcherIndex is neither its V1 index nor (resume) its V2 index")
            );
        }

        // MintPageView: the live view's immutables are the pins the new view is constructed with.
        IPNV2MintPageView lv = IPNV2MintPageView(OLD_MINT_PAGE_VIEW);
        require(lv.nftMinter() == NFT_MINTER, "preflight: live MintPageView nftMinter != pin");
        require(lv.burnRecorder() == BURN_RECORDER, "preflight: live MintPageView burnRecorder != pin");
        require(
            lv.eye() == EYE && lv.scx() == SCX && lv.flax() == FLAX, "preflight: live MintPageView EYE/SCX/FLAX != pin"
        );
        require(
            lv.usds() == USDS && lv.wbtc() == WBTC && lv.usdc() == USDC, "preflight: live MintPageView USDS/WBTC/USDC"
        );
        address page = IPNV2ViewRouter(VIEW_ROUTER).pages(MINT_PAGE);
        require(
            page == OLD_MINT_PAGE_VIEW || (page == address(mintPageView) && page != address(0)),
            "preflight: ViewRouter mint page is neither the live view nor (resume) this cutover's recorded view"
        );

        // Adopted contracts must be OWNER's.
        for (uint256 i; i < 3; i++) {
            if (address(v2[i]) != address(0)) {
                require(v2[i].owner() == OWNER, string.concat("preflight: adopted ", _v2Key(i), " owner != OWNER"));
            }
        }
        if (address(ratchetSplitter) != address(0)) {
            require(ratchetSplitter.owner() == OWNER, "preflight: adopted RatchetTreasurySplit owner != OWNER");
            require(ratchetSplitter.primeToken() == USDC, "preflight: adopted RatchetTreasurySplit prime != USDC");
        }
        if (address(ratchetV2BatchMinter) != address(0)) {
            require(ratchetV2BatchMinter.owner() == OWNER, "preflight: adopted RatchetV2BatchNFTMinter owner != OWNER");
        }

        require(
            !IPNV2PauserV2(PAUSER_V2).isRegistered(RATCHET_BATCH_MINTER), "preflight: RatchetBatchNFTMinter on PauserV2"
        );
        console.log("Preflight OK: book == pins; V1/gate/stream/treasury/batch minters/view in the expected state");
    }

    // =====================================================================
    // Steps
    // =====================================================================

    function _step2_deployAndWire() internal {
        console.log("\n=== Step 2: deploy + wire V2 Uniboosts and the Ratchet V2 splitter (no setHook) ===");
        address[3] memory v1 = _v1();
        for (uint256 i; i < 3; i++) {
            Uniboost src = Uniboost(v1[i]);
            if (address(v2[i]) == address(0)) {
                uint256 nonce = vm.getNonce(OWNER);
                _begin(string.concat("2.deploy ", _v2Key(i)));
                v2[i] = new Uniboost(src.primeToken(), src.router(), src.targetPool(), src.targetToken(), OWNER);
                _end();
                _recordCreate(_v2Key(i), nonce);
                console.log(string.concat(_v2Key(i), " deployed:"), address(v2[i]));
            }
            _wire(v2[i], _v2Key(i), V2_DONATION_SPLIT);
            // A custom prime -> pair route on V1 is carried over; the default 2-hop path needs nothing.
            address[] memory path = src.primeToPairPath();
            if (path.length > 2 && keccak256(abi.encode(v2[i].primeToPairPath())) != keccak256(abi.encode(path))) {
                _begin(string.concat("2.", _v2Key(i), ".setPrimeToPairPath"));
                v2[i].setPrimeToPairPath(path);
                _end();
            }
            _copyMetadata(address(v2[i]), v1[i], _v2Key(i));
            require(
                v2[i].targetToken() == src.targetToken() && v2[i].targetPool() == src.targetPool()
                    && v2[i].router() == src.router() && v2[i].primeToken() == src.primeToken(),
                string.concat("step 2: ", _v2Key(i), " does not mirror its V1 counterpart")
            );
        }

        _deployAndWireSplitter();
    }

    /// @notice Ratchet V2 (phStaging2:161). Nothing is sent once index 11 is registered with it: re-sending a setter
    ///         would undo a later retune or kill switch. Before that, a resume sends whichever setters are missing.
    function _deployAndWireSplitter() internal {
        if (address(ratchetSplitter) == address(0)) {
            uint256 nonce = vm.getNonce(OWNER);
            _begin("2.deploy RatchetTreasurySplit");
            ratchetSplitter = new RatchetTreasurySplit(USDC, OWNER);
            _end();
            _recordCreate(KEY_RATCHET_SPLIT, nonce);
            console.log("RatchetTreasurySplit deployed:", address(ratchetSplitter));
        }
        RatchetTreasurySplit r = ratchetSplitter;
        if (_dispatcherAt(RATCHET_V2_INDEX) == address(r)) {
            console.log(
                "RatchetTreasurySplit already registered at 11: nothing is sent to it (the end state checks it)"
            );
            return;
        }
        if (_dispatcherMinter(address(r)) != NFT_MINTER) {
            _begin("2.RatchetTreasurySplit.setMinter(NFTMinterV2)");
            r.setMinter(NFT_MINTER);
            _end();
        }
        if (r.recipient() != LOCKABLE_MINTER) {
            _begin("2.RatchetTreasurySplit.setRecipient(lockable minter)");
            r.setRecipient(LOCKABLE_MINTER);
            _end();
        }
        if (r.nudgeStreamer() != NUDGE_STREAMER_V2) {
            _begin("2.RatchetTreasurySplit.setNudgeStreamer(NudgeStreamerV2)");
            r.setNudgeStreamer(NUDGE_STREAMER_V2);
            _end();
        }
        if (r.treasury() != TREASURY_SAFE) {
            _begin("2.RatchetTreasurySplit.setTreasury(TREASURY_SAFE)");
            r.setTreasury(TREASURY_SAFE);
            _end();
        }
        if (r.nudgeSplit() != RATCHET_V2_NUDGE_SPLIT) {
            _begin(string.concat("2.RatchetTreasurySplit.setNudgeSplit(", vm.toString(RATCHET_V2_NUDGE_SPLIT), ")"));
            r.setNudgeSplit(RATCHET_V2_NUDGE_SPLIT);
            _end();
        }
        _copyMetadata(address(r), NUDGE_RATCHET, KEY_RATCHET_SPLIT);
        _requireSplitterReady();
    }

    /// @dev Everything index 11 needs BEFORE it is mintable. Called after wiring and again right before registration.
    function _requireSplitterReady() internal view {
        RatchetTreasurySplit r = ratchetSplitter;
        require(r.owner() == OWNER, "splitter: owner != OWNER");
        require(r.primeToken() == USDC, "splitter: prime != USDC");
        require(r.treasury() == TREASURY_SAFE, "splitter: treasury not set before index 11 is registered");
        require(r.nudgeSplit() == RATCHET_V2_NUDGE_SPLIT, "splitter: nudgeSplit not set before index 11 is registered");
        require(_dispatcherMinter(address(r)) == NFT_MINTER, "splitter: minter not set");
        require(r.recipient() == LOCKABLE_MINTER, "splitter: recipient not set");
        require(r.nudgeStreamer() == NUDGE_STREAMER_V2, "splitter: streamer not set");
        require(address(r.hook()).codehash == _defaultHookCodehash(), "splitter: hook not default");
    }

    /// @dev Uniboosts only: setMinter / setRecipient / setNudgeStreamer / setDonationSplit, each only when not already in place.
    function _wire(Uniboost u, string memory n, uint256 split) internal {
        require(u.owner() == OWNER, string.concat("step 2: ", n, " owner != OWNER"));
        require(u.primeToken() == USDC, string.concat("step 2: ", n, " prime != USDC"));
        if (_dispatcherMinter(address(u)) != NFT_MINTER) {
            _begin(string.concat("2.", n, ".setMinter(NFTMinterV2)"));
            u.setMinter(NFT_MINTER);
            _end();
        }
        if (u.recipient() != LOCKABLE_MINTER) {
            _begin(string.concat("2.", n, ".setRecipient(lockable minter)"));
            u.setRecipient(LOCKABLE_MINTER);
            _end();
        }
        if (u.nudgeStreamer() != NUDGE_STREAMER_V2) {
            _begin(string.concat("2.", n, ".setNudgeStreamer(NudgeStreamerV2)"));
            u.setNudgeStreamer(NUDGE_STREAMER_V2);
            _end();
        }
        if (u.donationSplit() != split) {
            _begin(string.concat("2.", n, ".setDonationSplit(", vm.toString(split), ")"));
            u.setDonationSplit(split);
            _end();
        }
        require(_dispatcherMinter(address(u)) == NFT_MINTER, string.concat("step 2: ", n, " minter not set"));
        require(u.recipient() == LOCKABLE_MINTER, string.concat("step 2: ", n, " recipient not set"));
        require(u.nudgeStreamer() == NUDGE_STREAMER_V2, string.concat("step 2: ", n, " streamer not set"));
        require(u.donationSplit() == split, string.concat("step 2: ", n, " donationSplit not set"));
        require(address(u.hook()).codehash == _defaultHookCodehash(), string.concat("step 2: ", n, " hook not default"));
    }

    /// @dev D9: an exact copy of the source dispatcher's metadata; sent only when it differs (empty on mainnet today).
    function _copyMetadata(address dst, address src, string memory n) internal {
        IPNV2Metadata s = IPNV2Metadata(src);
        IPNV2Metadata d = IPNV2Metadata(dst);
        string memory nm = s.name();
        string memory im = s.image();
        string memory de = s.description();
        if (
            keccak256(bytes(d.name())) == keccak256(bytes(nm)) && keccak256(bytes(d.image())) == keccak256(bytes(im))
                && keccak256(bytes(d.description())) == keccak256(bytes(de))
        ) {
            console.log(string.concat("D9: ", n, " metadata already equals its source (no setMetadata tx)"));
            return;
        }
        _begin(string.concat("2.", n, ".setMetadata(copy)"));
        d.setMetadata(nm, im, de);
        _end();
    }

    function _step3_authorisePooler() internal {
        console.log("\n=== Step 3: MultiPoolerV2 authorised on the three V2 Uniboosts (Ratchet V2 has none) ===");
        for (uint256 i; i < 3; i++) {
            if (v2[i].poolerAuthVersion(MULTI_POOLER_V2) != v2[i].authVersion()) {
                _begin(string.concat("3.", _v2Key(i), ".setAuthorizedPooler(MultiPoolerV2,true)"));
                v2[i].setAuthorizedPooler(MULTI_POOLER_V2, true);
                _end();
            }
            require(
                v2[i].poolerAuthVersion(MULTI_POOLER_V2) == v2[i].authVersion(),
                string.concat("step 3: ", _v2Key(i), " does not authorise MultiPoolerV2")
            );
        }
    }

    /// @notice D2 start prices. Read from the LIVE V1 configs at registration time (the V1 indices are still enabled
    ///         here, so these are the prices a V1 buyer pays this block), unless the config block overrides them.
    function _startPrices() internal view returns (uint256[4] memory p) {
        if (PRICES_FROM_LIVE_V1) {
            p[0] = _price(EYE_V1_INDEX);
            p[1] = _price(SCX_V1_INDEX);
            p[2] = _price(FLX_V1_INDEX);
            p[3] = p[0];
            if (p[1] < p[3]) p[3] = p[1];
            if (p[2] < p[3]) p[3] = p[2];
        } else {
            p = [PRICE_OVERRIDE_EYE_V2, PRICE_OVERRIDE_SCX_V2, PRICE_OVERRIDE_FLX_V2, PRICE_OVERRIDE_RATCHET_V2];
        }
        for (uint256 i; i < 4; i++) {
            _requireSanePrice(p[i], "start price");
        }
    }

    function _step4_register() internal {
        console.log("\n=== Step 4: registerDispatcher 8, 9, 10, 11 (in order) ===");
        IPNV2NFTMinter nft = IPNV2NFTMinter(NFT_MINTER);
        uint256[4] memory p = _startPrices();
        for (uint256 k; k < 4; k++) {
            uint256 idx = EYE_V2_INDEX + k;
            address d = _ours(idx);
            uint256 growth = k == 3 ? RATCHET_V2_GROWTH_BPS : V2_GROWTH_BPS;
            if (nft.dispatcherToIndex(d) == 0) {
                require(nft.nextIndex() == idx, "step 4: NFTMinterV2.nextIndex() is not the expected next index");
                if (idx == RATCHET_V2_INDEX) _requireSplitterReady();
                _begin(string.concat("4.registerDispatcher(", vm.toString(idx), ")"));
                nft.registerDispatcher(d, p[k], growth);
                _end();
                startPrices[k] = p[k];
                console.log(string.concat("START_PRICE|index ", vm.toString(idx), " (6dp USDC):"), p[k]);
            } else {
                startPrices[k] = _progressUint(string.concat(".startPrices.i", vm.toString(idx)));
                console.log(string.concat("index ", vm.toString(idx), " already registered (resume)"));
            }
            require(nft.dispatcherToIndex(d) == idx, "step 4: dispatcher landed on the wrong index");
            (address at,, uint256 g, bool dis) = nft.configs(idx);
            require(at == d && g == growth && !dis, "step 4: index config did not read back");
        }
        require(nft.nextIndex() == NEXT_INDEX_AFTER, "step 4: nextIndex != 12");
    }

    function _step5_acceptOnGate() internal {
        console.log("\n=== Step 5: StepLockGate.setAcceptedIndex(8..11, true) (never disable/enable) ===");
        IPNV2Gate g = IPNV2Gate(STEP_LOCK_GATE);
        for (uint256 idx = EYE_V2_INDEX; idx <= RATCHET_V2_INDEX; idx++) {
            if (!g.acceptedIndex(idx)) {
                _begin(string.concat("5.StepLockGate.setAcceptedIndex(", vm.toString(idx), ",true)"));
                g.setAcceptedIndex(idx, true);
                _end();
            }
            require(g.acceptedIndex(idx), "step 5: index not accepted");
        }
        require(g.enabled(), "step 5: StepLockGate enabled flag moved");
    }

    function _step6_batchMinters() internal {
        console.log("\n=== Step 6: batch minters (Eye/Scx/Flx -> 8/9/10; new RatchetV2BatchNFTMinter at 11) ===");
        address[3] memory bms = _batchMinters();
        for (uint256 i; i < 3; i++) {
            BatchNFTMinter b = BatchNFTMinter(bms[i]);
            if (b.dispatcherIndex() != EYE_V2_INDEX + i) {
                _begin(string.concat("6.", _bmName(i), ".setDispatcherIndex(", vm.toString(EYE_V2_INDEX + i), ")"));
                b.setDispatcherIndex(EYE_V2_INDEX + i);
                _end();
            }
            require(b.dispatcherIndex() == EYE_V2_INDEX + i, "step 6: batch minter index did not read back");
        }
        if (address(ratchetV2BatchMinter) == address(0)) {
            uint256 nonce = vm.getNonce(OWNER);
            _begin("6.deploy RatchetV2BatchNFTMinter");
            ratchetV2BatchMinter = new BatchNFTMinter(OWNER);
            _end();
            _recordCreate(KEY_RATCHET_V2_BM, nonce);
            console.log("RatchetV2BatchNFTMinter deployed:", address(ratchetV2BatchMinter));
        }
        require(ratchetV2BatchMinter.owner() == OWNER, "step 6: RatchetV2BatchNFTMinter owner != OWNER");
        if (address(ratchetV2BatchMinter.tokenMinter()) != NFT_MINTER) {
            _begin("6.RatchetV2BatchNFTMinter.setTokenMinter(NFTMinterV2)");
            ratchetV2BatchMinter.setTokenMinter(ITokenMinterV2(NFT_MINTER));
            _end();
        }
        if (ratchetV2BatchMinter.dispatcherIndex() != RATCHET_V2_INDEX) {
            _begin("6.RatchetV2BatchNFTMinter.setDispatcherIndex(11)");
            ratchetV2BatchMinter.setDispatcherIndex(RATCHET_V2_INDEX);
            _end();
        }
        // Nudge OFF and not on a pauser: the setters are never called. Asserted, never configured.
        require(ratchetV2BatchMinter.nudgeSize() == 0, "step 6: RatchetV2BatchNFTMinter nudgeSize != 0");
        require(ratchetV2BatchMinter.nudgePaymentToken() == address(0), "step 6: RatchetV2BatchNFTMinter nudge token");
        require(ratchetV2BatchMinter.pauser() == address(0), "step 6: RatchetV2BatchNFTMinter pauser != 0");
    }

    function _step7_mintPageView() internal {
        console.log("\n=== Step 7: MintPageView (rows 8-11) + ViewRouter.setPage(mint) ===");
        if (address(mintPageView) == address(0)) {
            uint256 nonce = vm.getNonce(OWNER);
            _begin("7.deploy MintPageView");
            mintPageView = new MintPageView(
                INFTMinterV2(NFT_MINTER), BurnRecorder(BURN_RECORDER), EYE, SCX, FLAX, USDS, WBTC, USDC
            );
            _end();
            _recordCreate(KEY_MINT_PAGE_VIEW, nonce);
            console.log("MintPageView deployed:", address(mintPageView));
        }
        if (IPNV2ViewRouter(VIEW_ROUTER).pages(MINT_PAGE) != address(mintPageView)) {
            _begin("7.ViewRouter.setPage(mint, MintPageView)");
            IPNV2ViewRouter(VIEW_ROUTER).setPage(MINT_PAGE, IPageView(address(mintPageView)));
            _end();
        }
        require(IPNV2ViewRouter(VIEW_ROUTER).pages(MINT_PAGE) == address(mintPageView), "step 7: mint page not set");
    }

    function _step8_disableV1() internal {
        console.log("\n=== Step 8: setDispatcherDisabled(1/2/3, true) - LAST mint-affecting step ===");
        IPNV2NFTMinter nft = IPNV2NFTMinter(NFT_MINTER);
        // Never close V1 before every replacement is mintable, accepted and batch-mintable.
        for (uint256 idx = EYE_V2_INDEX; idx <= RATCHET_V2_INDEX; idx++) {
            require(!_disabled(idx), "step 8: a V2 index is disabled - refusing to close V1");
            require(IPNV2Gate(STEP_LOCK_GATE).acceptedIndex(idx), "step 8: a V2 index is not accepted");
        }
        for (uint256 idx = EYE_V1_INDEX; idx <= FLX_V1_INDEX; idx++) {
            if (!_disabled(idx)) {
                _begin(string.concat("8.setDispatcherDisabled(", vm.toString(idx), ",true)"));
                nft.setDispatcherDisabled(idx, true);
                _end();
            }
            require(_disabled(idx), "step 8: V1 index still mintable");
        }
    }

    // =====================================================================
    // OWNER invariant: nothing credited to the Ledger, after EVERY tx
    // =====================================================================

    function _snapshotOwnerBalances() internal {
        ownerBefore.eth = OWNER.balance;
        ownerBefore.usdc = IERC20(USDC).balanceOf(OWNER);
        ownerBefore.wbtc = IERC20(WBTC).balanceOf(OWNER);
        ownerBefore.phusd = IERC20(PHUSD).balanceOf(OWNER);
        delete ownerBefore.nftBalances;
        // Ids 0..11 cover every id that exists or that this cutover creates (8..11).
        for (uint256 id; id <= RATCHET_V2_INDEX; id++) {
            ownerBefore.nftBalances.push(IPNV2NFTMinter(NFT_MINTER).balanceOf(OWNER, id));
        }
        console.log("OWNER snapshot: ETH wei / USDC / WBTC", ownerBefore.eth, ownerBefore.usdc, ownerBefore.wbtc);
        console.log("OWNER snapshot: phUSD", ownerBefore.phusd);
    }

    /// @notice USDC, WBTC, phUSD and every NFTMinterV2 id 0..11 EXACTLY unchanged (no funds move); ETH non-increasing.
    function _assertOwnerBalancesUnchanged(string memory stage) internal view {
        if (OWNER.balance > ownerBefore.eth) {
            revert OwnerBalanceChanged(stage, address(0), 0, ownerBefore.eth, OWNER.balance);
        }
        uint256 b = IERC20(USDC).balanceOf(OWNER);
        if (b != ownerBefore.usdc) revert OwnerBalanceChanged(stage, USDC, 0, ownerBefore.usdc, b);
        b = IERC20(WBTC).balanceOf(OWNER);
        if (b != ownerBefore.wbtc) revert OwnerBalanceChanged(stage, WBTC, 0, ownerBefore.wbtc, b);
        b = IERC20(PHUSD).balanceOf(OWNER);
        if (b != ownerBefore.phusd) revert OwnerBalanceChanged(stage, PHUSD, 0, ownerBefore.phusd, b);
        for (uint256 id; id < ownerBefore.nftBalances.length; id++) {
            b = IPNV2NFTMinter(NFT_MINTER).balanceOf(OWNER, id);
            if (b != ownerBefore.nftBalances[id]) {
                revert OwnerBalanceChanged(stage, NFT_MINTER, id, ownerBefore.nftBalances[id], b);
            }
        }
        console.log(string.concat(stage, ": OWNER invariant OK (nothing credited to or taken from the Ledger)"));
    }

    /// @notice No mint happens during the cutover, so the treasury Safe's USDC must not move either.
    function _assertSafeUsdcUnchanged() internal view {
        uint256 b = IERC20(USDC).balanceOf(TREASURY_SAFE);
        if (b != safeUsdcBefore) revert TreasuryBalanceChanged(safeUsdcBefore, b);
        console.log("final: treasury Safe USDC unchanged (6dp):", b);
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
        return vm.envOr("PROTOCOL_NFT_V2_GAS_PRICE_WEI", uint256(0));
    }

    function _ownerEthOnChain() internal virtual returns (uint256) {
        bytes memory raw = vm.rpc("eth_getBalance", string.concat('["', vm.toString(OWNER), '","latest"]'));
        require(raw.length <= 32, "eth_getBalance returned an unusable response");
        if (raw.length == 0) return 0;
        return uint256(bytes32(raw)) >> (8 * (32 - raw.length));
    }

    /// @dev OWNER's next nonce counting the mempool, read from the live RPC. `virtual` so a pinned fork can replace it.
    function _ownerPendingNonce() internal virtual returns (uint256) {
        return BroadcastResumeGuard.quantity(
            vm.rpc("eth_getTransactionCount", string.concat('["', vm.toString(OWNER), '","pending"]'))
        );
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
        require(price > 0, "PROTOCOL_NFT_V2_GAS_PRICE_WEI unset or 0");
        require(price >= block.basefee * 2, "PROTOCOL_NFT_V2_GAS_PRICE_WEI < 2 x block.basefee: raise it");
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
        string memory obj = string.concat("pnv2.", key);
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

    function _addContract(string memory key, address addr, string memory name) internal returns (string memory c) {
        if (addr != address(0)) c = vm.serializeString("pnv2.contracts", key, _contractEntry(key, addr, name));
    }

    /// @notice Rewrite the progress file with the contracts this run uses, so an ignored entry is replaced by its
    ///         redeployed CREATE. Runs in forge's local pass: `configSteps` and `stage` are the PLAN, not proof that
    ///         anything landed. Status `pending` when this run deployed anything (the confirmer must see it),
    ///         otherwise the status already on file. Written only under PROTOCOL_NFT_V2_BROADCAST=true.
    function _writeProgress() internal {
        if (!_progressWriteEnabledFromEnv()) {
            console.log("PROTOCOL_NFT_V2_BROADCAST unset: dry run, progress file NOT written.");
            return;
        }
        string memory contracts = "{}";
        string memory c;
        for (uint256 i; i < 3; i++) {
            c = _addContract(_v2Key(i), address(v2[i]), "Uniboost");
            if (bytes(c).length > 0) contracts = c;
        }
        c = _addContract(KEY_RATCHET_SPLIT, address(ratchetSplitter), "RatchetTreasurySplit");
        if (bytes(c).length > 0) contracts = c;
        c = _addContract(KEY_RATCHET_V2_BM, address(ratchetV2BatchMinter), "BatchNFTMinter");
        if (bytes(c).length > 0) contracts = c;
        c = _addContract(KEY_MINT_PAGE_VIEW, address(mintPageView), "MintPageView");
        if (bytes(c).length > 0) contracts = c;

        vm.serializeUint("pnv2.prices", "i8", startPrices[0]);
        vm.serializeUint("pnv2.prices", "i9", startPrices[1]);
        vm.serializeUint("pnv2.prices", "i10", startPrices[2]);
        string memory prices = vm.serializeUint("pnv2.prices", "i11", startPrices[3]);

        string memory status = _progressString(".deploymentStatus");
        if (deployedThisRun > 0 || bytes(status).length == 0) status = "pending";
        bool done = address(mintPageView) != address(0) && _disabled(EYE_V1_INDEX) && _disabled(SCX_V1_INDEX)
            && _disabled(FLX_V1_INDEX);

        vm.serializeUint("pnv2.root", "chainId", CHAIN_ID);
        vm.serializeString("pnv2.root", "networkName", NETWORK_NAME);
        vm.serializeString("pnv2.root", "deploymentStatus", status);
        vm.serializeString("pnv2.root", "stage", done ? "complete" : "in_progress");
        vm.serializeUint("pnv2.root", "localPassBlock", vm.getBlockNumber());
        vm.serializeString("pnv2.root", "configSteps", _allSteps());
        vm.serializeString("pnv2.root", "startPrices", prices);
        string memory json = vm.serializeString("pnv2.root", "contracts", contracts);
        vm.writeFile(_progressFile(), json);
    }

    /// @dev Set only by the :broadcast key. `virtual` so tests can pin it.
    function _progressWriteEnabledFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PROTOCOL_NFT_V2_BROADCAST", false);
    }

    /// @dev The ONE reader of PREVIEW_MODE; `virtual` only so fork-test harnesses can pin it.
    function _previewModeFromEnv() internal view virtual returns (bool) {
        return vm.envOr("PREVIEW_MODE", false);
    }
}
