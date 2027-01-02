// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ProtocolNftV2MainnetBase, IPNV2ViewRouter} from "./DeployMainnetProtocolNftV2.s.sol";

/**
 * @title VerifyProtocolNftV2Mainnet  (phStaging2:156, epic protocol-nft-v2)
 * @notice READ-ONLY end-state check of the protocol-nft-v2 cutover. Sends nothing, writes nothing. Chained in
 *         `protocol-nft-v2:broadcast` after the confirmer and the patcher; runnable alone as
 *         `npm run protocol-nft-v2:verify`.
 *
 *         Resolves UniboostEYEV2 / UniboostSCXV2 / UniboostFLXV2 / RatchetTreasurySplit / RatchetV2BatchNFTMinter from
 *         the address book; while a book key is still the zero placeholder it falls back to the progress file (which
 *         must then be `completed`). When both are set they must agree. The MintPageView is whatever
 *         `ViewRouter.pages(keccak256("mint"))` resolves to (it must not be the pre-cutover view; when the progress
 *         file records one they must agree). Then asserts (`_requireEndState`):
 *           - each V2 Uniboost: owner OWNER, minter NFTMinterV2 (storage read), recipient lockable minter, streamer
 *             NudgeStreamerV2, donationSplit 50, hook codehash == DefaultDispatchHook (D11 guard 1), MultiPoolerV2
 *             authorised, unpaused;
 *           - Ratchet V2, the RatchetTreasurySplit: the same owner, minter, recipient, streamer and hook, prime USDC,
 *             unpaused, treasury == the pinned Safe and not OWNER, nudgeSplit == 60 (guard 4). A later retune (split
 *             1-99) turns this red until the pinned constants in the cutover's CONFIG BLOCK are updated; a kill switch
 *             (split 100 or treasury 0) keeps it red until the pinned values are restored on chain. The failure message
 *             says which. Stray USDC on it only logs a WARN;
 *           - the (lockable minter, USDC) stream is registered on NudgeStreamerV2 and USDC is whitelisted on the
 *             lockable minter (without either, every index-11 mint reverts);
 *           - NFTMinterV2: configs 8-11 == those dispatchers, growth 2/2/2/1 bp, enabled, sane price; nextIndex 12;
 *             configs(1/2/3/7).disabled (D11 guard 2);
 *           - StepLockGate: accepts exactly 1,2,3,8,9,10,11 among 1..11; enabled; maxPriceSpreadBps / maxReservedSteps
 *             / relockCooldownHours unchanged;
 *           - batch minters: Eye/Scx/Flx at 8/9/10, RatchetV2BatchNFTMinter at 11, all OWNER's, nudgeless, unpaused;
 *             RatchetV2BatchNFTMinter not on PauserV2;
 *           - ViewRouter mint page == new view, getData() has 73 fields, rows 8-11 read non-zero prices, and the
 *             disabled flags (offsets 63-72) show 1/2/3/7 as disabled and 8-11 as not;
 *           - index-4 hook ratio <= lockable minter discountPercent (D11 guard 3);
 *           - OWNER holds no id 8..11.
 *         And (`_requireTreasurySafe`, the preflight's own check): the pinned treasury is still a Safe with a threshold of at
 *         least 2, OWNER is not a signer, and USDC has not blacklisted it (which would make every index-11 mint revert).
 *         Also logs the V1 Uniboosts' unpooled USDC (D3: the final V1 pool is a separate `uniboost:multipool` run).
 */
contract VerifyProtocolNftV2Mainnet is ProtocolNftV2MainnetBase {
    address[3] public verifiedV2;
    address public verifiedRatchetSplitter;
    address public verifiedRatchetV2BatchMinter;
    address public verifiedMintPageView;

    function run() external {
        console.log("=================================================");
        console.log("  VERIFY protocol-nft-v2 cutover (phStaging2:156) - READ ONLY");
        console.log("=================================================");
        require(block.chainid == CHAIN_ID, "Wrong chain ID - expected Mainnet (1)");
        _requireConfig();
        _requireBookMatchesConstants();

        address[3] memory v2;
        for (uint256 i; i < 3; i++) {
            v2[i] = _resolve(_v2Key(i));
        }
        address r = _resolve(KEY_RATCHET_SPLIT);
        address rbm = _resolve(KEY_RATCHET_V2_BM);
        address view_ = IPNV2ViewRouter(VIEW_ROUTER).pages(MINT_PAGE);
        address recordedView = _progressAddr(KEY_MINT_PAGE_VIEW);
        if (recordedView != address(0)) {
            require(recordedView == view_, "verify: ViewRouter mint page != progress view");
        }

        _requireEndState(v2, r, rbm, view_);
        _requireTreasurySafe("verify");
        verifiedV2 = v2;
        verifiedRatchetSplitter = r;
        verifiedRatchetV2BatchMinter = rbm;
        verifiedMintPageView = view_;

        console.log("UniboostEYEV2           :", v2[0]);
        console.log("UniboostSCXV2           :", v2[1]);
        console.log("UniboostFLXV2           :", v2[2]);
        console.log("RatchetTreasurySplit    :", r);
        console.log("RatchetV2BatchNFTMinter :", rbm);
        console.log("MintPageView            :", view_);
        address[3] memory v1 = _v1();
        for (uint256 i; i < 3; i++) {
            console.log(
                string.concat("V1_RESIDUAL|", _v1Name(i), " unpooled USDC (6dp; D3, pool via uniboost:multipool):"),
                IERC20(USDC).balanceOf(v1[i])
            );
        }
        console.log(
            "OWNER USDC / phUSD (no change expected):", IERC20(USDC).balanceOf(OWNER), IERC20(PHUSD).balanceOf(OWNER)
        );
        console.log("VERIFIED: protocol-nft-v2 end state holds (incl. D11 inflation guards).");
    }

    /// @dev Book first; the progress file (completed) while the book key is still a zero placeholder.
    function _resolve(string memory key) internal view returns (address a) {
        address booked = _bookAddress(_book(), key);
        address recorded = _progressAddr(key);
        if (booked != address(0) && recorded != address(0)) {
            require(booked == recorded, string.concat("verify: book ", key, " != progress ", key));
        }
        if (booked != address(0)) return booked;
        require(recorded != address(0), string.concat("verify: ", key, " is neither in the book nor in progress"));
        require(
            keccak256(bytes(_progressString(".deploymentStatus"))) == keccak256("completed"),
            "verify: progress not completed - run scripts/confirm-protocol-nft-v2-progress.js first"
        );
        return recorded;
    }
}
