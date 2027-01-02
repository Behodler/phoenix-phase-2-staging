// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@forge-std/Test.sol";
import "../src/views/MintPageView.sol";
import "../src/views/IPageView.sol";
// yield-claim-nft story-039 removed the V1 NFTMinter/INFTMinter (V1 decommissioned). NFTMinterV2
// exposes the identical registerDispatcher / setDispatcherDisabled / configs surface this test uses.
import {INFTMinterV2 as INFTMinter} from "@yield-claim-nft/interfaces/INFTMinterV2.sol";
import "@yield-claim-nft/BurnRecorder.sol";
import {NFTMinterV2 as NFTMinter} from "@yield-claim-nft/NFTMinterV2.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Minimal ERC20 mock for testing.
contract MockERC20 is ERC20 {
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Minimal mock dispatcher that satisfies ITokenDispatcher.primeToken().
contract MockDispatcher {
    address public primeToken;
    bool public paused;

    constructor(address _primeToken) {
        primeToken = _primeToken;
    }

    /// @dev Lets a test repoint the mint token, e.g. to model the story-070 Burner->Uniboost
    ///      swap that changed indices 1/2/3 to charge USDC instead of EYE/SCX/Flax.
    function setPrimeToken(address _primeToken) external {
        primeToken = _primeToken;
    }

    function name() external pure returns (string memory) {
        return "MockDispatcher";
    }

    function image() external pure returns (string memory) {
        return "";
    }

    function description() external pure returns (string memory) {
        return "";
    }

    function pause() external {
        paused = true;
    }

    function unpause() external {
        paused = false;
    }
}

contract MintPageViewTest is Test {
    MintPageView public view_;
    NFTMinter public nftMinter;
    BurnRecorder public burnRecorder;

    MockERC20 public eye;
    MockERC20 public scx;
    MockERC20 public flax;
    MockERC20 public usds;
    MockERC20 public wbtc;
    MockERC20 public usdc;

    MockDispatcher public dispatcherEYE;
    MockDispatcher public dispatcherSCX;
    MockDispatcher public dispatcherFlax;
    MockDispatcher public dispatcherUSDS;
    MockDispatcher public dispatcherWBTC;
    MockDispatcher public dispatcherBugged6; // disabled index-6 placeholder (mirrors mainnet)
    MockDispatcher public dispatcherRatchet; // index 7, USDC-denominated (NudgeRatchet)

    address public user = makeAddr("user");
    address public owner;

    function setUp() public {
        owner = address(this);

        // Deploy mock tokens
        eye = new MockERC20("EYE", "EYE");
        scx = new MockERC20("SCX", "SCX");
        flax = new MockERC20("Flax", "FLAX");
        usds = new MockERC20("USDS", "USDS");
        wbtc = new MockERC20("WBTC", "WBTC");
        usdc = new MockERC20("USDC", "USDC");

        // Deploy NFTMinter
        nftMinter = new NFTMinter(owner);

        // Deploy BurnRecorder
        burnRecorder = new BurnRecorder(owner);

        // Deploy mock dispatchers
        dispatcherEYE = new MockDispatcher(address(eye));
        dispatcherSCX = new MockDispatcher(address(scx));
        dispatcherFlax = new MockDispatcher(address(flax));
        dispatcherUSDS = new MockDispatcher(address(usds));
        dispatcherWBTC = new MockDispatcher(address(wbtc));
        dispatcherBugged6 = new MockDispatcher(address(usds)); // placeholder; token irrelevant
        dispatcherRatchet = new MockDispatcher(address(usdc));

        // Register dispatchers in order: index 1=EYE, 2=SCX, 3=Flax, 4=USDS, 5=WBTC. Index 4 is
        // UniPoolerV2 after the Balancexit cutover (executed on mainnet; anvil deploys it directly
        // since story 106; the Balancer pooler before it); either way it is USDS-primed. See testGetData_Index4SurvivesDispatcherReplacement.
        nftMinter.registerDispatcher(address(dispatcherEYE), 1 ether, 100); // 1%
        nftMinter.registerDispatcher(address(dispatcherSCX), 2 ether, 200); // 2%
        nftMinter.registerDispatcher(address(dispatcherFlax), 0.5 ether, 50); // 0.5%
        nftMinter.registerDispatcher(address(dispatcherUSDS), 10 ether, 300); // 3%
        nftMinter.registerDispatcher(address(dispatcherWBTC), 0.001 ether, 500); // 5%
        // Index 6 is the disabled "bugged pooler" placeholder that mirrors mainnet, so the
        // NudgeRatchet (USDC) lands at index 7 on every network. MintPageView reads index 7.
        nftMinter.registerDispatcher(address(dispatcherBugged6), 99 ether, 10); // index 6
        nftMinter.setDispatcherDisabled(6, true);
        nftMinter.registerDispatcher(address(dispatcherRatchet), 7 ether, 700); // index 7, 7%

        // Deploy MintPageView
        view_ = new MintPageView(
            INFTMinter(address(nftMinter)),
            burnRecorder,
            address(eye),
            address(scx),
            address(flax),
            address(usds),
            address(wbtc),
            address(usdc)
        );
    }

    function testGetNamesReturnsCorrectCount() public view {
        string[] memory names = view_.getNames();
        assertEq(names.length, 73, "Should return 73 field names (39 original + 4 V2 rows x 6 + 10 flags)");
    }

    function testGetNamesReturnsCorrectFieldNames() public view {
        string[] memory names = view_.getNames();

        // EYE fields
        assertEq(names[0], "EYE-allowance");
        assertEq(names[1], "EYE-price");
        assertEq(names[2], "EYE-growthBasisPoints");
        assertEq(names[3], "EYE-balance");
        assertEq(names[4], "EYE-nftBalance");
        assertEq(names[5], "EYE-dispatcherIndex");

        // SCX fields
        assertEq(names[6], "SCX-allowance");
        assertEq(names[7], "SCX-price");
        assertEq(names[8], "SCX-growthBasisPoints");
        assertEq(names[9], "SCX-balance");
        assertEq(names[10], "SCX-nftBalance");
        assertEq(names[11], "SCX-dispatcherIndex");

        // Flax fields
        assertEq(names[12], "Flax-allowance");
        assertEq(names[13], "Flax-price");
        assertEq(names[14], "Flax-growthBasisPoints");
        assertEq(names[15], "Flax-balance");
        assertEq(names[16], "Flax-nftBalance");
        assertEq(names[17], "Flax-dispatcherIndex");

        // USDS fields
        assertEq(names[18], "USDS-allowance");
        assertEq(names[19], "USDS-price");
        assertEq(names[20], "USDS-growthBasisPoints");
        assertEq(names[21], "USDS-balance");
        assertEq(names[22], "USDS-nftBalance");
        assertEq(names[23], "USDS-dispatcherIndex");

        // WBTC fields
        assertEq(names[24], "WBTC-allowance");
        assertEq(names[25], "WBTC-price");
        assertEq(names[26], "WBTC-growthBasisPoints");
        assertEq(names[27], "WBTC-balance");
        assertEq(names[28], "WBTC-nftBalance");
        assertEq(names[29], "WBTC-dispatcherIndex");

        // Ratchet fields (NudgeRatchet, USDC, dispatcher index 7)
        assertEq(names[30], "Ratchet-allowance");
        assertEq(names[31], "Ratchet-price");
        assertEq(names[32], "Ratchet-growthBasisPoints");
        assertEq(names[33], "Ratchet-balance");
        assertEq(names[34], "Ratchet-nftBalance");
        assertEq(names[35], "Ratchet-dispatcherIndex");

        // Burn totals
        assertEq(names[36], "EYE-totalBurnt");
        assertEq(names[37], "SCX-totalBurnt");
        assertEq(names[38], "Flax-totalBurnt");
    }

    function testGetDataReturnsCorrectCount() public view {
        uint256[] memory data = view_.getData(user);
        assertEq(data.length, 73, "Should return 73 data values (39 original + 4 V2 rows x 6 + 10 flags)");
    }

    function testGetDataWithZeroBalancesAndAllowances() public view {
        uint256[] memory data = view_.getData(user);

        // All allowances should be 0
        assertEq(data[0], 0, "EYE allowance should be 0");
        assertEq(data[6], 0, "SCX allowance should be 0");
        assertEq(data[12], 0, "Flax allowance should be 0");
        assertEq(data[18], 0, "USDS allowance should be 0");
        assertEq(data[24], 0, "WBTC allowance should be 0");
        assertEq(data[30], 0, "Ratchet allowance should be 0");

        // Prices should match registered values
        assertEq(data[1], 1 ether, "EYE price");
        assertEq(data[7], 2 ether, "SCX price");
        assertEq(data[13], 0.5 ether, "Flax price");
        assertEq(data[19], 10 ether, "USDS price");
        assertEq(data[25], 0.001 ether, "WBTC price");
        assertEq(data[31], 7 ether, "Ratchet price (index 7)");

        // Growth basis points should match registered values
        assertEq(data[2], 100, "EYE growthBasisPoints");
        assertEq(data[8], 200, "SCX growthBasisPoints");
        assertEq(data[14], 50, "Flax growthBasisPoints");
        assertEq(data[20], 300, "USDS growthBasisPoints");
        assertEq(data[26], 500, "WBTC growthBasisPoints");
        assertEq(data[32], 700, "Ratchet growthBasisPoints (index 7)");

        // All balances should be 0
        assertEq(data[3], 0, "EYE balance should be 0");
        assertEq(data[9], 0, "SCX balance should be 0");
        assertEq(data[15], 0, "Flax balance should be 0");
        assertEq(data[21], 0, "USDS balance should be 0");
        assertEq(data[27], 0, "WBTC balance should be 0");
        assertEq(data[33], 0, "Ratchet balance should be 0");

        // All NFT balances should be 0
        assertEq(data[4], 0, "EYE nftBalance should be 0");
        assertEq(data[10], 0, "SCX nftBalance should be 0");
        assertEq(data[16], 0, "Flax nftBalance should be 0");
        assertEq(data[22], 0, "USDS nftBalance should be 0");
        assertEq(data[28], 0, "WBTC nftBalance should be 0");
        assertEq(data[34], 0, "Ratchet nftBalance should be 0");

        // Dispatcher indices
        assertEq(data[5], 1, "EYE dispatcherIndex should be 1");
        assertEq(data[11], 2, "SCX dispatcherIndex should be 2");
        assertEq(data[17], 3, "Flax dispatcherIndex should be 3");
        assertEq(data[23], 4, "USDS dispatcherIndex should be 4 (UniPoolerV2 post-cutover)");
        assertEq(data[29], 5, "WBTC dispatcherIndex should be 5");
        assertEq(data[35], 7, "Ratchet dispatcherIndex should be 7 (index 6 is the disabled mainnet mirror)");

        // All burn totals should be 0
        assertEq(data[36], 0, "EYE totalBurnt should be 0");
        assertEq(data[37], 0, "SCX totalBurnt should be 0");
        assertEq(data[38], 0, "Flax totalBurnt should be 0");
    }

    function testGetDataReturnsCorrectValuesForMockScenario() public {
        // Give user some token balances
        eye.mint(user, 100 ether);
        scx.mint(user, 50 ether);
        flax.mint(user, 200 ether);
        usds.mint(user, 1000 ether);
        wbtc.mint(user, 5 ether);
        usdc.mint(user, 250 ether);

        // Set allowances
        vm.startPrank(user);
        eye.approve(address(nftMinter), 10 ether);
        scx.approve(address(nftMinter), 20 ether);
        flax.approve(address(nftMinter), 30 ether);
        usds.approve(address(nftMinter), 40 ether);
        wbtc.approve(address(nftMinter), 0.5 ether);
        usdc.approve(address(nftMinter), 60 ether);
        vm.stopPrank();

        uint256[] memory data = view_.getData(user);

        // Allowances
        assertEq(data[0], 10 ether, "EYE allowance");
        assertEq(data[6], 20 ether, "SCX allowance");
        assertEq(data[12], 30 ether, "Flax allowance");
        assertEq(data[18], 40 ether, "USDS allowance");
        assertEq(data[24], 0.5 ether, "WBTC allowance");
        assertEq(data[30], 60 ether, "Ratchet allowance");

        // Balances
        assertEq(data[3], 100 ether, "EYE balance");
        assertEq(data[9], 50 ether, "SCX balance");
        assertEq(data[15], 200 ether, "Flax balance");
        assertEq(data[21], 1000 ether, "USDS balance");
        assertEq(data[27], 5 ether, "WBTC balance");
        assertEq(data[33], 250 ether, "Ratchet balance");

        // Dispatcher indices
        assertEq(data[5], 1, "EYE dispatcherIndex");
        assertEq(data[11], 2, "SCX dispatcherIndex");
        assertEq(data[17], 3, "Flax dispatcherIndex");
        assertEq(data[23], 4, "USDS dispatcherIndex");
        assertEq(data[29], 5, "WBTC dispatcherIndex");
        assertEq(data[35], 7, "Ratchet dispatcherIndex");
    }

    function testGetNames_USDSFieldsNamedCorrectly() public view {
        string[] memory names = view_.getNames();
        bytes memory prefix = bytes("USDS-");
        for (uint256 i = 18; i <= 23; i++) {
            bytes memory nameBytes = bytes(names[i]);
            assertGe(nameBytes.length, prefix.length, "name too short");
            for (uint256 j = 0; j < prefix.length; j++) {
                assertEq(nameBytes[j], prefix[j], "name does not start with USDS-");
            }
        }
    }

    function testGetData_USDSDispatcherIndex4() public view {
        uint256[] memory data = view_.getData(user);
        assertEq(data[23], 4, "USDS dispatcher index must be 4 (UniPoolerV2 post-cutover)");
    }

    /// @dev Story 101: the Balancexit cutover swaps index 4 from the Balancer pooler to UniPoolerV2
    ///      via `NFTMinterV2.replaceDispatcher(4, new)`, keeping price and growth. The USDS slot
    ///      (fields 18-23) must follow the NEW dispatcher at the same index: same index, same
    ///      curve, mint token read live from the new dispatcher's `primeToken()` (USDS).
    function testGetData_Index4SurvivesDispatcherReplacement() public {
        (, uint256 priceBefore, uint256 growthBefore,) = nftMinter.configs(4);

        MockDispatcher uniPooler = new MockDispatcher(address(usds));
        nftMinter.replaceDispatcher(4, address(uniPooler));
        (address d,,,) = nftMinter.configs(4);
        assertEq(d, address(uniPooler), "index 4 now on the replacement dispatcher");

        usds.mint(user, 321 ether);
        vm.prank(user);
        usds.approve(address(nftMinter), 42 ether);

        uint256[] memory data = view_.getData(user);
        assertEq(data[18], 42 ether, "USDS-slot allowance reads the new dispatcher's primeToken");
        assertEq(data[19], priceBefore, "USDS-slot price unchanged by replaceDispatcher");
        assertEq(data[20], growthBefore, "USDS-slot growth unchanged by replaceDispatcher");
        assertEq(data[21], 321 ether, "USDS-slot balance reads the new dispatcher's primeToken");
        assertEq(data[23], 4, "USDS dispatcher index still 4 after the cutover");
    }

    /// @dev Regression for the story-070 staleness bug: the Uniboost dispatchers that replaced
    ///      the EYE/SCX/Flax Burners at indices 1/2/3 charge USDC (their primeToken), NOT the
    ///      label token. The allowance/balance fields must follow `dispatcher.primeToken()`, so
    ///      they report the user's USDC (what actually gates the mint) — even though the field
    ///      names remain "EYE-*"/"SCX-*"/"Flax-*". Under the old hardcoded-token implementation
    ///      these assertions would read the user's EYE/SCX/Flax instead and fail.
    function testAllowanceAndBalanceFollowPrimeTokenNotLabelToken() public {
        // Model the swap: indices 1/2/3 now mint against USDC.
        dispatcherEYE.setPrimeToken(address(usdc));
        dispatcherSCX.setPrimeToken(address(usdc));
        dispatcherFlax.setPrimeToken(address(usdc));

        // Fund + approve the REAL mint token (USDC).
        usdc.mint(user, 250 ether);
        // Fund + approve the label tokens too, with different amounts, to prove the view
        // does NOT read them.
        eye.mint(user, 999 ether);
        scx.mint(user, 999 ether);
        flax.mint(user, 999 ether);

        vm.startPrank(user);
        usdc.approve(address(nftMinter), 60 ether);
        eye.approve(address(nftMinter), 111 ether);
        scx.approve(address(nftMinter), 111 ether);
        flax.approve(address(nftMinter), 111 ether);
        vm.stopPrank();

        uint256[] memory data = view_.getData(user);

        // Allowances (fields 0/6/12) must reflect USDC, not the EYE/SCX/Flax approvals.
        assertEq(data[0], 60 ether, "EYE-slot allowance must come from primeToken (USDC)");
        assertEq(data[6], 60 ether, "SCX-slot allowance must come from primeToken (USDC)");
        assertEq(data[12], 60 ether, "Flax-slot allowance must come from primeToken (USDC)");

        // Balances (fields 3/9/15) must reflect USDC, not the EYE/SCX/Flax balances.
        assertEq(data[3], 250 ether, "EYE-slot balance must come from primeToken (USDC)");
        assertEq(data[9], 250 ether, "SCX-slot balance must come from primeToken (USDC)");
        assertEq(data[15], 250 ether, "Flax-slot balance must come from primeToken (USDC)");

        // USDS/WBTC slots read their own primeToken (USDS/WBTC), which we didn't fund -> 0.
        assertEq(data[18], 0, "USDS-slot allowance reads USDS primeToken (unfunded)");
        assertEq(data[24], 0, "WBTC-slot allowance reads WBTC primeToken (unfunded)");
        // The Ratchet slot's primeToken is USDC, so it correctly picks up the USDC approval —
        // another confirmation the value tracks primeToken, not any hardcoded label token.
        assertEq(data[30], 60 ether, "Ratchet-slot allowance reads USDC primeToken");
    }

    function testGetNamesAndGetDataLengthsMatch() public view {
        string[] memory names = view_.getNames();
        uint256[] memory data = view_.getData(user);
        assertEq(names.length, data.length, "getNames and getData should return same length arrays");
    }

    // ---------------------------------------------------------------------------------------
    // Story 153 (protocol-nft-v2): rows for NFTMinterV2 indices 8-11 appended at offsets
    // 39/45/51/57. Offsets 0-38 must be unchanged; unregistered indices must read as zeros.
    // ---------------------------------------------------------------------------------------

    uint256 internal constant V2_FIRST_OFFSET = 39;
    uint256[4] internal V2_OFFSETS = [uint256(39), 45, 51, 57];
    uint256[4] internal V2_INDICES = [uint256(8), 9, 10, 11];

    /// @dev Registers four USDC-primed dispatchers at indices 8, 9, 10, 11 (setUp leaves
    ///      nextIndex at 8). Prices/growths are distinct per row so a mis-wired offset fails.
    function _registerV2Rows() internal returns (MockDispatcher[4] memory ds) {
        assertEq(nftMinter.nextIndex(), 8, "setUp must leave nextIndex at 8");
        uint256[4] memory prices = [uint256(11 ether), 12 ether, 13 ether, 14 ether];
        uint256[4] memory growths = [uint256(2), 3, 4, 1];
        for (uint256 i = 0; i < 4; i++) {
            ds[i] = new MockDispatcher(address(usdc));
            nftMinter.registerDispatcher(address(ds[i]), prices[i], growths[i]);
        }
        assertEq(nftMinter.nextIndex(), 12, "indices 8-11 registered");
    }

    function _prefixOf(uint256 row) internal pure returns (string memory) {
        if (row == 0) return "EYEV2-";
        if (row == 1) return "SCXV2-";
        if (row == 2) return "FlaxV2-";
        return "RatchetV2-";
    }

    /// @dev Documents the NFTMinterV2 behaviour the view's guard relies on: `configs(i)` for an
    ///      index that was never registered returns the zero struct (public mapping getter), it
    ///      does NOT revert. The view therefore treats `dispatcher == address(0)` as unregistered.
    function testConfigsOnUnregisteredIndexReturnsZeroStruct() public view {
        for (uint256 i = 0; i < 4; i++) {
            (address d, uint256 price, uint256 growth, bool disabled) = nftMinter.configs(V2_INDICES[i]);
            assertEq(d, address(0), "unregistered dispatcher is address(0)");
            assertEq(price, 0, "unregistered price 0");
            assertEq(growth, 0, "unregistered growth 0");
            assertFalse(disabled, "unregistered disabled false");
        }
        assertLe(nftMinter.nextIndex(), 8, "indices 8-11 not yet registered in setUp");
    }

    function testGetNames_V2RowsAppendedInOrder() public view {
        string[] memory names = view_.getNames();
        string[6] memory suffixes =
            ["allowance", "price", "growthBasisPoints", "balance", "nftBalance", "dispatcherIndex"];
        for (uint256 r = 0; r < 4; r++) {
            for (uint256 f = 0; f < 6; f++) {
                assertEq(
                    names[V2_OFFSETS[r] + f],
                    string.concat(_prefixOf(r), suffixes[f]),
                    "V2 field name/order"
                );
            }
        }
        // The burn totals still end the original block, immediately before the V2 rows.
        assertEq(names[38], "Flax-totalBurnt", "burn totals unchanged at 38");
        assertEq(names[V2_FIRST_OFFSET], "EYEV2-allowance", "first V2 field at 39");
    }

    /// @dev Before the cutover registers indices 8-11 the four V2 rows are all zero and getData
    ///      does not revert (same bytecode works on every network before and after cutover).
    function testGetData_V2RowsZeroWhenUnregistered() public {
        // Fund + approve USDC so a wrongly-filled row would be non-zero.
        usdc.mint(user, 500 ether);
        vm.prank(user);
        usdc.approve(address(nftMinter), 77 ether);

        uint256[] memory data = view_.getData(user);
        for (uint256 k = V2_FIRST_OFFSET; k < 73; k++) {
            assertEq(data[k], 0, "unregistered V2 row field must be zero");
        }
        // The V1 USDC ratchet row still sees the funding, proving the setup is live.
        assertEq(data[30], 77 ether, "ratchet V1 allowance still read");
    }

    function testGetData_V2RowsCorrectWhenRegistered() public {
        _registerV2Rows();

        usdc.mint(user, 321 ether);
        vm.prank(user);
        usdc.approve(address(nftMinter), 55 ether);

        // Mint one claim NFT at index 10 (FLX V2) via an authorized minter to check nftBalance.
        nftMinter.setAuthorizedMinter(address(this), true);
        nftMinter.mintFor(10, user);

        uint256[] memory data = view_.getData(user);
        uint256[4] memory prices = [uint256(11 ether), 12 ether, 13 ether, 14 ether];
        uint256[4] memory growths = [uint256(2), 3, 4, 1];
        for (uint256 r = 0; r < 4; r++) {
            uint256 o = V2_OFFSETS[r];
            assertEq(data[o], 55 ether, "V2 allowance reads USDC primeToken");
            assertEq(data[o + 1], prices[r], "V2 price");
            assertEq(data[o + 2], growths[r], "V2 growthBasisPoints");
            assertEq(data[o + 3], 321 ether, "V2 balance reads USDC primeToken");
            assertEq(data[o + 4], V2_INDICES[r] == 10 ? 1 : 0, "V2 nftBalance (tokenId == index)");
            assertEq(data[o + 5], V2_INDICES[r], "V2 dispatcherIndex");
        }
    }

    /// @dev Partial registration (e.g. a cutover mid-way): registered rows fill, the rest stay zero.
    function testGetData_PartialV2Registration() public {
        nftMinter.registerDispatcher(address(new MockDispatcher(address(usdc))), 11 ether, 2); // 8
        nftMinter.registerDispatcher(address(new MockDispatcher(address(usdc))), 12 ether, 3); // 9

        uint256[] memory data = view_.getData(user);
        assertEq(data[39 + 1], 11 ether, "EYE V2 price filled");
        assertEq(data[39 + 5], 8, "EYE V2 index filled");
        assertEq(data[45 + 1], 12 ether, "SCX V2 price filled");
        assertEq(data[45 + 5], 9, "SCX V2 index filled");
        for (uint256 k = 51; k < 73; k++) {
            assertEq(data[k], 0, "FLX V2 / Ratchet V2 rows still zero, and no row disabled");
        }
    }

    /// @dev A disabled V2 index (registered but setDispatcherDisabled) still reports its row:
    ///      registration, not enablement, is what the guard checks (matches the V1 rows).
    function testGetData_DisabledV2RowStillReported() public {
        _registerV2Rows();
        nftMinter.setDispatcherDisabled(11, true);
        uint256[] memory data = view_.getData(user);
        assertEq(data[57 + 1], 14 ether, "disabled Ratchet V2 price still reported");
        assertEq(data[57 + 5], 11, "disabled Ratchet V2 index still reported");
    }

    /// @dev Regression: offsets 0-38 are identical whether or not the V2 rows are registered,
    ///      and match the pre-story-153 values asserted elsewhere in this suite.
    function testGetData_OriginalOffsetsUnchangedByV2Rows() public {
        usdc.mint(user, 250 ether);
        usds.mint(user, 1000 ether);
        vm.startPrank(user);
        usdc.approve(address(nftMinter), 60 ether);
        usds.approve(address(nftMinter), 40 ether);
        vm.stopPrank();

        uint256[] memory before_ = view_.getData(user);
        _registerV2Rows();
        uint256[] memory after_ = view_.getData(user);

        for (uint256 k = 0; k < V2_FIRST_OFFSET; k++) {
            assertEq(after_[k], before_[k], "offsets 0-38 unchanged by V2 registration");
        }
        // Spot-check the known original layout.
        assertEq(after_[5], 1, "EYE idx at 5");
        assertEq(after_[19], 10 ether, "USDS price at 19");
        assertEq(after_[18], 40 ether, "USDS allowance at 18");
        assertEq(after_[30], 60 ether, "Ratchet allowance at 30");
        assertEq(after_[31], 7 ether, "Ratchet price at 31");
        assertEq(after_[35], 7, "Ratchet idx at 35");
    }

    // ---------------------------------------------------------------------------------------
    // Story 162 (audit pps75l12): one `disabled` flag per row appended at offsets 63-72.
    // Offsets 0-62 must not change in name, order or value, for a disabled row either.
    // ---------------------------------------------------------------------------------------

    uint256 internal constant DISABLED_OFFSET = 63;
    /// @dev The NFTMinterV2 index of each row, in row order (V1 rows, then V2 rows).
    uint256[10] internal ROW_INDICES = [uint256(1), 2, 3, 4, 5, 7, 8, 9, 10, 11];

    function testGetNames_DisabledFlagsAppendedInRowOrder() public view {
        string[] memory names = view_.getNames();
        string[10] memory want = [
            "EYE-disabled",
            "SCX-disabled",
            "Flax-disabled",
            "USDS-disabled",
            "WBTC-disabled",
            "Ratchet-disabled",
            "EYEV2-disabled",
            "SCXV2-disabled",
            "FlaxV2-disabled",
            "RatchetV2-disabled"
        ];
        for (uint256 r = 0; r < 10; r++) {
            assertEq(names[DISABLED_OFFSET + r], want[r], "disabled flag name/order");
        }
        assertEq(names[62], "RatchetV2-dispatcherIndex", "the flags follow the last V2 row");
    }

    /// @dev Disabling one index sets that row's flag and nothing else, for every row. In particular the disabled row keeps
    ///      its price and dispatcherIndex: V1 holders' staking and Step Lock UI read them.
    function testGetData_DisabledFlag_isTheOnlyFieldThatMoves() public {
        _registerV2Rows();
        usdc.mint(user, 321 ether);
        vm.prank(user);
        usdc.approve(address(nftMinter), 55 ether);
        uint256[] memory enabled = view_.getData(user);
        for (uint256 r = 0; r < 10; r++) {
            assertEq(enabled[DISABLED_OFFSET + r], 0, "every row enabled");
        }
        for (uint256 r = 0; r < 10; r++) {
            nftMinter.setDispatcherDisabled(ROW_INDICES[r], true);
            uint256[] memory data = view_.getData(user);
            for (uint256 k = 0; k < data.length; k++) {
                assertEq(data[k], k == DISABLED_OFFSET + r ? 1 : enabled[k], "only the row's own flag moves");
            }
            nftMinter.setDispatcherDisabled(ROW_INDICES[r], false);
        }
    }

    /// @dev An unregistered row reads 0 in the flag AND in dispatcherIndex: the flag alone does not mean "mintable".
    function testGetData_DisabledFlag_unregisteredRowReadsZero() public view {
        uint256[] memory data = view_.getData(user);
        for (uint256 r = 0; r < 4; r++) {
            assertEq(data[DISABLED_OFFSET + 6 + r], 0, "unregistered: flag 0");
            assertEq(data[V2_OFFSETS[r] + 5], 0, "unregistered: dispatcherIndex 0");
        }
    }
}
