// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {DeployMainnetStepLock} from "../../script/DeployMainnetStepLock.s.sol";
import {VerifyStepLockMainnet} from "../../script/VerifyStepLockMainnet.s.sol";
import {NudgeDiscountBuyAndBurn} from "../../script/NudgeDiscountBuyAndBurn.s.sol";
import {VerifyPauserV2Migration} from "../../script/VerifyPauserV2Migration.s.sol";
import {SetRelockCooldownMainnet} from "../../script/SetRelockCooldownMainnet.s.sol";
import {StepLockMainnetBase} from "../../script/helpers/StepLockMainnetBase.sol";
import {BatchNFTMinterNudgeDiscount} from "nft-staking/BatchNFTMinterNudgeDiscount.sol";

interface IOldNdRescueSL {
    function rescueERC20(address token, address to, uint256 amount) external;
}

/// @dev Story 142 test harness. Pins the mode, the progress path, the book's step-lock keys and the sender (never the
///      process-wide env, never the real progress file). "Broadcast" mode sends as an OWNER prank: a forge test cannot
///      sign with the Ledger; what is under test is the state gating, the progress file and the per-tx invariant.
contract DeployStepLockHarness is DeployMainnetStepLock {
    bool internal immutable preview;
    string internal progressPath;
    mapping(bytes32 => address) internal booked;

    bool public skipEqualisation;
    uint256 public index5PriceOffset;
    bool public previewDrain = true;

    // ---- the test's own per-tx OWNER watch + gas tally ----
    bool public ownerWatch;
    uint256 public stepsWatched;
    address[] internal watchTokens;
    uint256[] internal watchBalances;
    uint256 internal watchEth;
    uint256 internal gasMark;
    uint256 public gasExecTotal;

    constructor(bool preview_, string memory progressPath_) {
        preview = preview_;
        progressPath = progressPath_;
    }

    // ---- story 147: the test's own OWNER NFT watch, run at EVERY `_ownerInvariant` (txs and smoke calls) ----
    bool public nftWatch;
    uint256 public nftWatchChecks;
    uint256[] internal nftWatchIds;
    uint256[] internal nftWatchBalances;

    function setBooked(string memory key, address a) external {
        booked[keccak256(bytes(key))] = a;
    }

    // ---- story 149: drive the smoke's own helpers on a (non-reverted) cutover state ----

    /// @dev A protocol NFT for `who` (pays USDC at the live price; its Uniboost donation streams into the pot).
    function mintNftForTest(address who, uint256 index) external {
        _mintProtocolNFT(who, index);
    }

    /// @dev On a cutover state with the gate enabled: `holder` locks 2 of id 1 (1 burned, 1 escrowed, reserved 2),
    ///      the pot is metered to 1 step and the holder's batch claims it early, which ENDS the lock and stamps
    ///      `lockEndedAt` (the relock cooldown starts at the returned timestamp). Throwaway actors, never OWNER.
    function claimForTest(address holder, address stranger, address donor) external returns (uint256 endedAt) {
        require(holder != OWNER && stranger != OWNER && donor != OWNER, "TEST: actor is OWNER");
        _mintProtocolNFT(holder, 1);
        _mintProtocolNFT(holder, 1);
        _smokeDrainPot(stranger);
        _escrowLock(holder, 1, 2);
        (address h, uint256 reserved, bool live) = gate.lockInfo();
        require(h == holder && reserved == 2 && live, "TEST: lock not live");
        _fundSteps(donor, 1);
        _smokeBatch(holder);
        (h,,) = gate.lockInfo();
        endedAt = vm.getBlockTimestamp();
        require(h == address(0) && gate.lockEndedAt() == endedAt, "TEST: the claim did not end the lock");
    }

    /// @dev Snapshot OWNER's balance of every NFTMinterV2 id 0..nextIndex()+1; each later `_ownerInvariant` then
    ///      requires them UNCHANGED (stricter than the script's not-increased), independently of the script's check.
    function watchOwnerNfts() external {
        nftWatch = true;
        uint256 next = _nft().nextIndex();
        for (uint256 id = 0; id <= next + 1; id++) {
            nftWatchIds.push(id);
            nftWatchBalances.push(_nft().balanceOf(OWNER, id));
        }
    }

    function _ownerInvariant(string memory stage) internal override {
        super._ownerInvariant(stage);
        if (!nftWatch) return;
        nftWatchChecks++;
        for (uint256 i = 0; i < nftWatchIds.length; i++) {
            require(
                _nft().balanceOf(OWNER, nftWatchIds[i]) == nftWatchBalances[i],
                string.concat("TEST: OWNER NFT balance changed at: ", stage, " id ", vm.toString(nftWatchIds[i]))
            );
        }
    }

    function setSkipEqualisation(bool v) external {
        skipEqualisation = v;
    }

    function setIndex5PriceOffset(uint256 v) external {
        index5PriceOffset = v;
    }

    function setPreviewDrain(bool v) external {
        previewDrain = v;
    }

    function watchOwner(address[] calldata tokens) external {
        ownerWatch = true;
        watchEth = OWNER.balance;
        for (uint256 i = 0; i < tokens.length; i++) {
            watchTokens.push(tokens[i]);
            watchBalances.push(IERC20(tokens[i]).balanceOf(OWNER));
        }
    }

    function _bookStepLock(string memory key) internal view override returns (address) {
        return booked[keccak256(bytes(key))];
    }

    function _previewModeFromEnv() internal view override returns (bool) {
        return preview;
    }

    function _progressFile() internal view override returns (string memory) {
        return progressPath;
    }

    function _sender() internal pure override returns (address) {
        return OWNER;
    }

    function _progressWriteEnabledFromEnv() internal pure override returns (bool) {
        return true;
    }

    function _gasPriceFromEnv() internal pure override returns (uint256) {
        return 300_000_000;
    }

    function _requireBroadcastGasPriceHeadroom() internal view override {}

    function _ownerEthOnChain() internal view override returns (uint256) {
        return OWNER.balance;
    }

    function _simulateDrainInPreview() internal view override returns (bool) {
        return previewDrain;
    }

    function _skipEqualisation() internal view override returns (bool) {
        return skipEqualisation;
    }

    function _index5TargetPrice(uint256 e) internal view override returns (uint256) {
        return e + index5PriceOffset;
    }

    function _startTx() internal override {
        gasMark = gasleft();
        vm.startPrank(OWNER);
    }

    function _stopTx() internal override {
        vm.stopPrank();
        gasExecTotal += gasMark - gasleft();
        if (!ownerWatch) return;
        stepsWatched++;
        require(OWNER.balance <= watchEth, string.concat("TEST: step credited OWNER ETH: ", currentStep));
        for (uint256 i = 0; i < watchTokens.length; i++) {
            require(
                IERC20(watchTokens[i]).balanceOf(OWNER) <= watchBalances[i],
                string.concat("TEST: step credited OWNER: ", currentStep)
            );
        }
    }
}

/// @dev NEGATIVE-TEST ONLY: the REJECTED pot-migration design - rescue the old pot to OWNER, then collectNudge it from
///      OWNER in the next tx. Net zero by the end of the run, but OWNER is credited for one transaction. The per-tx
///      invariant must refuse it at the step that credited OWNER.
contract DeployStepLockOwnerTransitHarness is DeployStepLockHarness {
    constructor(bool preview_, string memory progressPath_) DeployStepLockHarness(preview_, progressPath_) {}

    function _step7_migratePot() internal override {
        address[3] memory toks = _nudgeTokens();
        for (uint256 i = 0; i < 3; i++) {
            _releaseOldBuffer(toks[i]);
            uint256 bal = IERC20(toks[i]).balanceOf(OLD_ND_MINTER);
            uint256 reserved = i == 0 ? BatchNFTMinterNudgeDiscount(OLD_ND_MINTER).pendingBuyUSDC() : 0;
            if (bal == reserved) continue;
            _begin("REJECTED_old_rescueToOwner");
            IOldNdRescueSL(OLD_ND_MINTER).rescueERC20(toks[i], OWNER, bal - reserved);
            _end();
        }
    }
}

contract VerifyStepLockHarness is VerifyStepLockMainnet {
    string internal progressPath;
    mapping(bytes32 => address) internal booked;

    constructor(string memory progressPath_) {
        progressPath = progressPath_;
    }

    function setBooked(string memory key, address a) external {
        booked[keccak256(bytes(key))] = a;
    }

    function _bookStepLock(string memory key) internal view override returns (address) {
        return booked[keccak256(bytes(key))];
    }

    function _progressFile() internal view override returns (string memory) {
        return progressPath;
    }

    /// @dev A fork test cannot eth_call a historical block of its own fork: read the live (= cutover-block) prices.
    function _pricesAtCutover(StepLockAddrs memory)
        internal
        view
        override
        returns (uint256[4] memory p, uint256 stepPrice, uint256 blockNo)
    {
        blockNo = _progressUint(".cutover.enableBlock");
        require(blockNo != 0, "verify: no cutover.enableBlock in the progress file - run the confirm step");
        p = [_price(1), _price(2), _price(3), _price(WBTC_INDEX)];
        stepPrice = _price(STEP_INDEX);
    }
}

/// @dev The buy-and-burn script resolving an injected book key over the real book (the production script always uses
///      NudgeDiscountLockableBatchMinter; the step-lock drain rehearsal needs the old NudgeDiscountBatchMinter key),
///      with injected inputs and optionally the lockable key filled in, as the step-lock patcher would.
contract BuyAndBurnTargetHarness is NudgeDiscountBuyAndBurn {
    string internal bookKey;
    uint256 internal usdcIn;
    uint256 internal minOut;
    bool internal immutable preview;
    address internal lockableBooked;

    constructor(string memory bookKey_, bool preview_) {
        bookKey = bookKey_;
        preview = preview_;
    }

    function setInputs(uint256 usdcIn_, uint256 minOut_) external {
        usdcIn = usdcIn_;
        minOut = minOut_;
    }

    function setLockableBooked(address a) external {
        lockableBooked = a;
    }

    function resolved() external view returns (address) {
        return _resolveMinter();
    }

    function quote(address m, uint256 usdcIn_) external view returns (uint256) {
        return _quoteRoute(BatchNFTMinterNudgeDiscount(m), usdcIn_);
    }

    /// @dev The real book reader, except that the lockable key may be pointed at a fork-deployed minter (the patched book).
    function _resolveMinter() internal view override returns (address m) {
        if (lockableBooked != address(0) && keccak256(bytes(bookKey)) == keccak256(bytes(MINTER_BOOK_KEY))) {
            return lockableBooked;
        }
        return _resolveMinterFromBook(bookKey);
    }

    function _inputsFromEnv() internal view override returns (uint256, uint256, uint256) {
        return (usdcIn, minOut, 1800);
    }

    function _sender() internal pure override returns (address) {
        return OWNER;
    }

    function _previewModeFromEnv() internal view override returns (bool) {
        return preview;
    }
}

/// @dev `pauser-v2-verify` with the registry entries the step-lock patcher commits at broadcast time appended to the
///      lists as they were BEFORE the 142 cutover (the fork block is after every earlier committed change, the 0x0683
///      re-addition included).
contract VerifyPauserV2WithStepLock is VerifyPauserV2Migration {
    address[] internal extraAdd;
    address[] internal extraRemove;

    /// @dev Story 158: the append-only registry as committed BEFORE the 142 cutover. The gate, lockable and 0xD412
    ///      removal its patcher committed are appended by the test from its own fork deploy; the committed mainnet ones
    ///      have no code at the pre-142 FORK_BLOCK.
    uint256 internal constant ADDITIONS_BEFORE = 4;
    uint256 internal constant REMOVALS_BEFORE = 2;

    /// @dev First `n` entries of an append-only registry list: the list as committed before a later cutover.
    function _prefix(address[] memory x, uint256 n) internal pure returns (address[] memory a) {
        a = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            a[i] = x[i];
        }
    }

    function add(address a) external {
        extraAdd.push(a);
    }

    function remove(address a) external {
        extraRemove.push(a);
    }

    function postMigrationAdditions() public view override returns (address[] memory a) {
        a = _concat(_prefix(super.postMigrationAdditions(), ADDITIONS_BEFORE), extraAdd);
    }

    function postMigrationRemovals() public view override returns (address[] memory a) {
        a = _concat(_prefix(super.postMigrationRemovals(), REMOVALS_BEFORE), extraRemove);
    }

    function _concat(address[] memory x, address[] memory y) internal pure returns (address[] memory z) {
        z = new address[](x.length + y.length);
        for (uint256 i = 0; i < x.length; i++) {
            z[i] = x[i];
        }
        for (uint256 i = 0; i < y.length; i++) {
            z[x.length + i] = y[i];
        }
    }
}

/// @dev Exposes the step-lock base's constants and book reader to the no-RPC tests.
contract StepLockConstants is StepLockMainnetBase {
    function checkBook() external view {
        _requireBookMatchesConstants();
        _requireStepLockBookConstants();
    }

    function bookKey(string memory key) external view returns (address) {
        return _bookStepLock(key);
    }

    function watched() external view returns (address[] memory) {
        return _watchedErc20s();
    }

    function forwarderAddress(address v2, address lockable) external pure returns (address) {
        return _slForwarderAddress(v2, lockable);
    }
}

/// @dev Story 149: `SetRelockCooldownMainnet` with an injected gate (the cutover-simulated one, or the real book when
///      `useRealBook`), an injected RELOCK_COOLDOWN_HOURS (or "unset"), mode and sender.
contract SetRelockCooldownHarness is SetRelockCooldownMainnet {
    address internal gateBooked;
    bool internal useRealBook;
    bool internal zeroBook;
    bool internal hoursSet;
    uint256 internal hoursValue;
    bool internal immutable preview;
    address internal sender = OWNER;

    constructor(bool preview_) {
        preview = preview_;
    }

    function setGate(address g) external {
        gateBooked = g;
    }

    function setUseRealBook(bool v) external {
        useRealBook = v;
    }

    /// @dev Story 158: the production resolver on a book whose step-lock keys are still zero placeholders.
    function setZeroBook(bool v) external {
        zeroBook = v;
    }

    function setHours(uint256 h) external {
        hoursSet = true;
        hoursValue = h;
    }

    function unsetHours() external {
        hoursSet = false;
        hoursValue = 0;
    }

    function setSender(address s) external {
        sender = s;
    }

    function _resolveGate() internal view override returns (address) {
        if (useRealBook || zeroBook) return super._resolveGate();
        return gateBooked;
    }

    function _bookStepLock(string memory key) internal view override returns (address) {
        if (zeroBook) return address(0);
        return super._bookStepLock(key);
    }

    function _hoursFromEnv() internal view override returns (bool, uint256) {
        return (hoursSet, hoursValue);
    }

    function _sender() internal view override returns (address) {
        return sender;
    }

    function _previewModeFromEnv() internal view override returns (bool) {
        return preview;
    }
}

/// @dev Story 149: exposes `_requireGateEnabled` (the cutover's and the verifier's gate check) on a given gate.
contract GateEnabledChecker is StepLockMainnetBase {
    function check(address v2, address minter, address gate, address acc) external view {
        _requireGateEnabled(StepLockAddrs(v2, minter, gate, acc));
    }

    function checkFresh(address v2, address minter, address gate, address acc) external view {
        _requireGateFresh(StepLockAddrs(v2, minter, gate, acc));
    }
}
