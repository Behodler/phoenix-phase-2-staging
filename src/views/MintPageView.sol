// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./IPageView.sol";
// yield-claim-nft story-039 removed the V1 INFTMinter interface (V1 decommissioned). The view
// only reads `configs(index)`, which INFTMinterV2 exposes with the identical tuple shape.
import {INFTMinterV2 as INFTMinter} from "@yield-claim-nft/interfaces/INFTMinterV2.sol";
import {ITokenDispatcherV2} from "@yield-claim-nft/interfaces/ITokenDispatcherV2.sol";
import "@yield-claim-nft/BurnRecorder.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";

/// @title MintPageView
/// @notice IPageView implementation exposing NFT minting data for the mint page.
/// @dev Aggregates data for 10 NFT rows (6 original + 4 protocol-nft-v2 rows), plus burn totals and one disabled flag
///      per row.
///
///      NFT Configuration (dispatcher index -> boosted/label token):
///        Index 1: EYE     - Uniboost (story-070; replaced the EYE Burner)
///        Index 2: SCX     - Uniboost (story-070; replaced the SCX Burner)
///        Index 3: Flax    - Uniboost (story-070; replaced the Flax Burner)
///        Index 4: USDS    - UniPoolerV2 (Balancexit cutover; the retired Balancer pooler before it)
///        Index 5: WBTC    - UsdcToWbtcAccumulator (story-141 step-lock; pays USDC, the
///                           dispatcher later buys WBTC). Was Gather (paid WBTC). The
///                           "WBTC-*" field names are kept; allowance/balance follow primeToken().
///        Index 6: (skipped) - disabled "bugged pooler" slot on mainnet (story-048); a
///                             disabled placeholder dispatcher mirrors it on Anvil so that
///                             dispatcher indices line up across networks. Not user-facing.
///        Index 7: USDC    - NudgeRatchet (story-068; underlying token is 6-decimal USDC)
///        Index 8: EYE V2     - Uniboost V2, USDC prime (protocol-nft-v2, phStaging2 story 153)
///        Index 9: SCX V2     - Uniboost V2, USDC prime (protocol-nft-v2)
///        Index 10: FLX V2    - Uniboost V2, USDC prime (protocol-nft-v2)
///        Index 11: Ratchet V2 - RatchetTreasurySplit, USDC prime (phStaging2 stories 157 and 161; mainnet: 60% of
///                             each mint to the nudge pot, 40% to the treasury). Local and Sepolia first deploy a
///                             stock Uniboost with donationSplit = 100 there, then swap the splitter in.
///
///      APPEND-ONLY FIELD RULE (load-bearing): `getNames()` is the wire contract, and consumers may cache
///      offsets instead of resolving them by name. Never reorder, rename or repurpose an existing index: that
///      is a silent breaking change, with no compile failure and no revert. New fields go at the end and the
///      length grows.
///
///      FULL OFFSET MAP (73 fields). Each row is 6 fields in this order:
///        +0 allowance, +1 price, +2 growthBasisPoints, +3 balance, +4 nftBalance, +5 dispatcherIndex
///
///        Offset  Row          Dispatcher index   Name prefix
///        ------  -----------  ----------------   -----------
///         0- 5   EYE (V1)      1                 "EYE-"
///         6-11   SCX (V1)      2                 "SCX-"
///        12-17   Flax (V1)     3                 "Flax-"
///        18-23   USDS          4                 "USDS-"
///        24-29   WBTC          5                 "WBTC-"
///        30-35   Ratchet (V1)  7                 "Ratchet-"
///        36-38   burn totals   -                 "EYE-totalBurnt", "SCX-totalBurnt", "Flax-totalBurnt"
///        39-44   EYE V2        8                 "EYEV2-"
///        45-50   SCX V2        9                 "SCXV2-"
///        51-56   Flax V2      10                 "FlaxV2-"
///        57-62   Ratchet V2   11                 "RatchetV2-"
///        63-72   disabled flags, one per row, in row order ("<prefix>disabled"):
///                63 EYE (1), 64 SCX (2), 65 Flax (3), 66 USDS (4), 67 WBTC (5), 68 Ratchet (7),
///                69 EYE V2 (8), 70 SCX V2 (9), 71 Flax V2 (10), 72 Ratchet V2 (11)
///
///      DISABLED FLAGS (story 162): 1 = disabled on NFTMinterV2 (minting reverts), 0 = not disabled. An
///      UNREGISTERED V2 row also reads 0, so check that the row's `dispatcherIndex` is non-zero before
///      trusting its flag. A disabled row keeps its price, dispatcherIndex and every other field: V1 holders'
///      staking and Step Lock screens still read them.
///
///      Offsets 0-38 are byte-for-byte the pre-story-153 layout, so a consumer built against the
///      39-field view keeps working against this one. The four V2 rows are APPENDED after the
///      burn totals for that reason (not interleaved with their V1 counterparts).
///
///      UNREGISTERED INDEX SENTINEL: NFTMinterV2.configs(i) is a public mapping getter, so for an
///      index that was never registered (i >= nextIndex) it returns the zero struct rather than
///      reverting. The view treats `dispatcher == address(0)` as "not registered" and leaves the
///      WHOLE row zero — including `dispatcherIndex`, so 0 is the "row not live" sentinel (real
///      indices start at 1). This lets one bytecode serve every network before and after the
///      protocol-nft-v2 cutover registers indices 8-11. (Without the guard the row would revert
///      calling primeToken() on address(0).) A registered dispatcher can never return to
///      address(0): replaceDispatcher rejects the zero address.
///
///      The V2 rows do NOT feed the burn totals (36-38): Uniboost does not burn, and the burn
///      totals are keyed per token in BurnRecorder, not summed across rows.
///
///      MINT-TOKEN SOURCING: the per-token `allowance` and `balance` fields report the
///      user's position in each dispatcher's ACTUAL mint token, read live from
///      `dispatcher.primeToken()` — never a hardcoded label token. This is what keeps the
///      view correct across dispatcher reconfigurations. Post-story-070 the Uniboost
///      dispatchers at indices 1/2/3 charge USDC (their primeToken), not EYE/SCX/Flax, so
///      the "EYE/SCX/Flax" allowance/balance fields now report the user's USDC — which is
///      what actually gates the mint. Field NAMES are retained verbatim for ABI/consumer
///      stability; only the sourced values changed. Indices 4/7 are unaffected because
///      their primeToken already equals the label token (USDS/USDC). Story 141 moved index 5
///      from WBTC to USDC payment, so its "WBTC" allowance/balance fields now report USDC.
///
///      Burn totals (EYE/SCX/Flax) are read from BurnRecorder and retained for ABI
///      compatibility; because Uniboost does not burn, these now read 0 on Anvil.
///
///      Returns 73 fields total (39 original: 6 rows x 6 + 3 burn totals; then 4 V2 rows x 6; then 10
///      disabled flags).
///      The ratchet entry reads
///      dispatcher index 7 to stay consistent with mainnet, where the disabled bugged
///      pooler permanently occupies index 6.
contract MintPageView is IPageView {
    INFTMinter public immutable nftMinter;
    BurnRecorder public immutable burnRecorder;

    /// @notice EYE/SCX/Flax token addresses. Still used to key the BurnRecorder burn-total
    ///         lookups (fields 36-38). No longer used for allowance/balance, which are now
    ///         sourced from each dispatcher's live `primeToken()` (see `_fillTokenData`).
    IERC20 public immutable eye;
    IERC20 public immutable scx;
    IERC20 public immutable flax;
    /// @notice Retained for constructor-ABI stability with the existing mainnet deploy
    ///         scripts. These no longer drive any field — allowance/balance for every slot
    ///         come from `dispatcher.primeToken()` — but removing them would change the
    ///         constructor signature callers rely on.
    IERC20 public immutable usds;
    IERC20 public immutable wbtc;
    /// @notice The NudgeRatchet's underlying token (6-decimal USDC). Maps to dispatcher index 7.
    IERC20 public immutable usdc;

    /// @notice Number of original (pre-protocol-nft-v2) NFT rows, laid out before the burn totals.
    uint256 private constant NUM_TOKENS = 6;
    /// @notice Fields per token: allowance, price, growthBasisPoints, balance, nftBalance, dispatcherIndex.
    uint256 private constant FIELDS_PER_TOKEN = 6;
    /// @notice Number of burn total fields (EYE, SCX, Flax only).
    uint256 private constant BURN_FIELDS = 3;
    /// @notice Number of protocol-nft-v2 rows appended after the burn totals.
    uint256 private constant NUM_V2_TOKENS = 4;
    /// @notice Number of rows, and so of disabled flags.
    uint256 private constant NUM_ROWS = NUM_TOKENS + NUM_V2_TOKENS;
    /// @notice Offset of the first disabled flag (EYE-disabled).
    uint256 private constant DISABLED_OFFSET = NUM_ROWS * FIELDS_PER_TOKEN + BURN_FIELDS; // 63
    /// @notice Total fields returned (73).
    uint256 private constant TOTAL_FIELDS = DISABLED_OFFSET + NUM_ROWS;

    /// @notice Offset of the first burn-total field (EYE-totalBurnt).
    uint256 private constant BURN_OFFSET = NUM_TOKENS * FIELDS_PER_TOKEN; // 36

    /// @notice NFTMinterV2 dispatcher indices of the protocol-nft-v2 rows (all USDC prime).
    uint256 private constant EYE_V2_INDEX = 8;
    uint256 private constant SCX_V2_INDEX = 9;
    uint256 private constant FLAX_V2_INDEX = 10;
    uint256 private constant RATCHET_V2_INDEX = 11;

    /// @notice Field offsets of the protocol-nft-v2 rows (appended after the burn totals).
    uint256 private constant EYE_V2_OFFSET = BURN_OFFSET + BURN_FIELDS; // 39
    uint256 private constant SCX_V2_OFFSET = EYE_V2_OFFSET + FIELDS_PER_TOKEN; // 45
    uint256 private constant FLAX_V2_OFFSET = SCX_V2_OFFSET + FIELDS_PER_TOKEN; // 51
    uint256 private constant RATCHET_V2_OFFSET = FLAX_V2_OFFSET + FIELDS_PER_TOKEN; // 57

    constructor(
        INFTMinter _nftMinter,
        BurnRecorder _burnRecorder,
        address _eye,
        address _scx,
        address _flax,
        address _usds,
        address _wbtc,
        address _usdc
    ) {
        nftMinter = _nftMinter;
        burnRecorder = _burnRecorder;
        eye = IERC20(_eye);
        scx = IERC20(_scx);
        flax = IERC20(_flax);
        usds = IERC20(_usds);
        wbtc = IERC20(_wbtc);
        usdc = IERC20(_usdc);
    }

    function getNames() external pure returns (string[] memory names) {
        names = new string[](TOTAL_FIELDS);

        // EYE fields (index 0-5)
        names[0] = "EYE-allowance";
        names[1] = "EYE-price";
        names[2] = "EYE-growthBasisPoints";
        names[3] = "EYE-balance";
        names[4] = "EYE-nftBalance";
        names[5] = "EYE-dispatcherIndex";

        // SCX fields (index 6-11)
        names[6] = "SCX-allowance";
        names[7] = "SCX-price";
        names[8] = "SCX-growthBasisPoints";
        names[9] = "SCX-balance";
        names[10] = "SCX-nftBalance";
        names[11] = "SCX-dispatcherIndex";

        // Flax fields (index 12-17)
        names[12] = "Flax-allowance";
        names[13] = "Flax-price";
        names[14] = "Flax-growthBasisPoints";
        names[15] = "Flax-balance";
        names[16] = "Flax-nftBalance";
        names[17] = "Flax-dispatcherIndex";

        // USDS fields (index 18-23)
        names[18] = "USDS-allowance";
        names[19] = "USDS-price";
        names[20] = "USDS-growthBasisPoints";
        names[21] = "USDS-balance";
        names[22] = "USDS-nftBalance";
        names[23] = "USDS-dispatcherIndex";

        // WBTC fields (index 24-29)
        names[24] = "WBTC-allowance";
        names[25] = "WBTC-price";
        names[26] = "WBTC-growthBasisPoints";
        names[27] = "WBTC-balance";
        names[28] = "WBTC-nftBalance";
        names[29] = "WBTC-dispatcherIndex";

        // Ratchet fields (index 30-35) — NudgeRatchet dispatcher, USDC-denominated, index 7
        names[30] = "Ratchet-allowance";
        names[31] = "Ratchet-price";
        names[32] = "Ratchet-growthBasisPoints";
        names[33] = "Ratchet-balance";
        names[34] = "Ratchet-nftBalance";
        names[35] = "Ratchet-dispatcherIndex";

        // Burn totals (index 36-38)
        names[36] = "EYE-totalBurnt";
        names[37] = "SCX-totalBurnt";
        names[38] = "Flax-totalBurnt";

        // protocol-nft-v2 rows (appended; offsets 39-62)
        _fillNames(names, EYE_V2_OFFSET, "EYEV2-");
        _fillNames(names, SCX_V2_OFFSET, "SCXV2-");
        _fillNames(names, FLAX_V2_OFFSET, "FlaxV2-");
        _fillNames(names, RATCHET_V2_OFFSET, "RatchetV2-");

        // Disabled flags, one per row (appended; offsets 63-72)
        names[63] = "EYE-disabled";
        names[64] = "SCX-disabled";
        names[65] = "Flax-disabled";
        names[66] = "USDS-disabled";
        names[67] = "WBTC-disabled";
        names[68] = "Ratchet-disabled";
        names[69] = "EYEV2-disabled";
        names[70] = "SCXV2-disabled";
        names[71] = "FlaxV2-disabled";
        names[72] = "RatchetV2-disabled";
    }

    function getData(address user) external view returns (uint256[] memory data) {
        data = new uint256[](TOTAL_FIELDS);

        // EYE (dispatcher index 1 — Uniboost; mint token USDC via primeToken())
        _fillTokenData(data, 0, 1, user);

        // SCX (dispatcher index 2 — Uniboost; mint token USDC via primeToken())
        _fillTokenData(data, 6, 2, user);

        // Flax (dispatcher index 3 — Uniboost; mint token USDC via primeToken())
        _fillTokenData(data, 12, 3, user);

        // USDS (dispatcher index 4 — UniPoolerV2 since the Balancexit cutover, the retired
        //                          Balancer pooler before it; the bugged index-6 pooler is disabled).
        _fillTokenData(data, 18, 4, user);

        // WBTC NFT (dispatcher index 5 — UsdcToWbtcAccumulator since story 141; mint token USDC
        //          via primeToken(), the label stays "WBTC")
        _fillTokenData(data, 24, 5, user);

        // Ratchet (dispatcher index 7 — NudgeRatchet. Index 6 is skipped because on
        //                          mainnet it is the permanently-disabled bugged pooler;
        //                          a disabled placeholder occupies index 6 on Anvil so the
        //                          ratchet lands at the same index 7 on every network).
        _fillTokenData(data, 30, 7, user);

        // Burn totals
        data[36] = burnRecorder.getTotalBurnt(address(eye));
        data[37] = burnRecorder.getTotalBurnt(address(scx));
        data[38] = burnRecorder.getTotalBurnt(address(flax));

        // protocol-nft-v2 rows (all USDC prime via primeToken()). Each row is all zeros until
        // its index is registered on NFTMinterV2 (see the unregistered-index sentinel above).
        _fillTokenDataIfRegistered(data, EYE_V2_OFFSET, EYE_V2_INDEX, user);
        _fillTokenDataIfRegistered(data, SCX_V2_OFFSET, SCX_V2_INDEX, user);
        _fillTokenDataIfRegistered(data, FLAX_V2_OFFSET, FLAX_V2_INDEX, user);
        _fillTokenDataIfRegistered(data, RATCHET_V2_OFFSET, RATCHET_V2_INDEX, user);

        // Disabled flags, in row order (index 6 has no row). An unregistered index reads 0.
        uint8[NUM_ROWS] memory rowIndices = [1, 2, 3, 4, 5, 7, 8, 9, 10, 11];
        for (uint256 r = 0; r < NUM_ROWS; r++) {
            (,,, bool disabled) = nftMinter.configs(rowIndices[r]);
            if (disabled) data[DISABLED_OFFSET + r] = 1;
        }
    }

    /// @dev Writes the six row field names `<prefix>allowance` ... `<prefix>dispatcherIndex`.
    function _fillNames(string[] memory names, uint256 offset, string memory prefix) internal pure {
        names[offset] = string.concat(prefix, "allowance");
        names[offset + 1] = string.concat(prefix, "price");
        names[offset + 2] = string.concat(prefix, "growthBasisPoints");
        names[offset + 3] = string.concat(prefix, "balance");
        names[offset + 4] = string.concat(prefix, "nftBalance");
        names[offset + 5] = string.concat(prefix, "dispatcherIndex");
    }

    /// @dev Like `_fillTokenData`, but leaves the row zero (no revert) when `dispatcherIndex`
    ///      is not registered on NFTMinterV2, i.e. `configs(index).dispatcher == address(0)`.
    function _fillTokenDataIfRegistered(
        uint256[] memory data,
        uint256 offset,
        uint256 dispatcherIndex,
        address user
    ) internal view {
        (address dispatcher,,,) = nftMinter.configs(dispatcherIndex);
        if (dispatcher == address(0)) return; // row stays zero; dispatcherIndex 0 = not live
        _fillTokenData(data, offset, dispatcherIndex, user);
    }

    /// @dev Fills 6 fields for the NFT at `dispatcherIndex`, starting at `offset` in `data`.
    ///      `allowance` and `balance` are read in the dispatcher's live `primeToken()` — the
    ///      token the user actually pays to mint — rather than a hardcoded per-index token, so
    ///      the fields stay correct across dispatcher reconfigurations (e.g. the story-070
    ///      Burner -> Uniboost swap, which moved the mint token at indices 1/2/3 to USDC).
    function _fillTokenData(uint256[] memory data, uint256 offset, uint256 dispatcherIndex, address user)
        internal
        view
    {
        // Dispatcher address (for the primeToken lookup), price, and growth. `disabled` has its own field (offsets 63-72).
        (address dispatcher, uint256 price, uint256 growthBasisPoints,) = nftMinter.configs(dispatcherIndex);

        // The token the user actually pays to mint this NFT (e.g. USDC for the Uniboost slots).
        IERC20 payToken = IERC20(ITokenDispatcherV2(dispatcher).primeToken());

        // Allowance of NFTMinter to spend the user's mint token
        data[offset] = payToken.allowance(user, address(nftMinter));

        data[offset + 1] = price;
        data[offset + 2] = growthBasisPoints;

        // User's mint-token balance
        data[offset + 3] = payToken.balanceOf(user);

        // User's NFT balance (tokenId == dispatcherIndex always)
        data[offset + 4] = IERC1155(address(nftMinter)).balanceOf(user, dispatcherIndex);

        // Dispatcher index
        data[offset + 5] = dispatcherIndex;
    }
}
