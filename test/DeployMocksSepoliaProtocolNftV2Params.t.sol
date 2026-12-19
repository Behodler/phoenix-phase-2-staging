// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "@forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import {NFTMinterV2} from "@yield-claim-nft/NFTMinterV2.sol";
import {INFTMinterV2} from "@yield-claim-nft/interfaces/INFTMinterV2.sol";
import {ITokenMinterV2} from "@yield-claim-nft/interfaces/ITokenMinterV2.sol";
import {GatherV2} from "@yield-claim-nft/dispatchers/GatherV2.sol";
import {Uniboost} from "@yield-claim-nft/dispatchers/Uniboost.sol";
import {MultiPoolerV2} from "@yield-claim-nft/MultiPoolerV2.sol";
import {IDispatchHook} from "@yield-claim-nft/interfaces/IDispatchHook.sol";
import {BatchNFTMinter} from "nft-staking/BatchNFTMinter.sol";
import {StepLockGate} from "nft-staking/StepLockGate.sol";
import {NudgeStreamerV2} from "nft-staking/NudgeStreamerV2.sol";
import {IStepLockMinter} from "nft-staking/interfaces/IStepLockMinter.sol";
import {MockRewardToken} from "../src/mocks/MockRewardToken.sol";
import {ProtocolNftV2LocalWiring as W} from "../script/helpers/ProtocolNftV2LocalWiring.sol";

/// @dev Uniboost's constructor only reads token0/token1 of its pool.
contract PnV2PairStub {
    address public token0;
    address public token1;

    constructor(address a, address b) {
        (token0, token1) = (a, b);
    }
}

contract PnV2Token is ERC20 {
    constructor() ERC20("T", "T") {}
}

/// @dev The lockable-minter surface this phase and StepLockGate's constructor read: step index 4, the
///      50-NFT batch cap, the USDC nudge whitelist (NudgeStreamerV2.registerStream checks it too).
contract PnV2LockableStub {
    address public usdc;
    address public lockGate;

    constructor(address usdc_) {
        usdc = usdc_;
    }

    function dispatcherIndex() external pure returns (uint256) {
        return 4;
    }

    function maxFreePerBatch() external pure returns (uint256) {
        return 50;
    }

    function isNudgeToken(address t) external view returns (bool) {
        return t == usdc;
    }
}

/// @title  DeployMocksSepoliaProtocolNftV2ParamsTest  (story 154)
/// @notice Pins the protocol-nft-v2 layout DeployMocksSepolia (and DeployMocks) Phase 11.23 wire through
///         `ProtocolNftV2LocalWiring`, by running the library's steps in the scripts' order against a fixture
///         shaped like mainnet before the cutover (indices 1-7, V1 prices 11.027061 / 11.040297 / 11.160141
///         USDC at 2 bp, 6/7 disabled, StepLockGate accepting 1/2/3, MultiPoolerV2 live). It also pins that the
///         two scripts make the same library calls in the same order (parity, read from source).
contract DeployMocksSepoliaProtocolNftV2ParamsTest is Test {
    address internal owner;
    MockRewardToken internal usdc;
    NFTMinterV2 internal nft;
    NudgeStreamerV2 internal streamer;
    PnV2LockableStub internal lockable;
    StepLockGate internal gate;
    MultiPoolerV2 internal mp2;
    GatherV2 internal ratchetV1;
    Uniboost[3] internal v1;
    BatchNFTMinter[3] internal bms;

    uint256[3] internal v1Prices = [uint256(11_027_061), 11_040_297, 11_160_141];

    function setUp() public {
        owner = address(this);
        usdc = new MockRewardToken();
        nft = new NFTMinterV2(owner);
        streamer = new NudgeStreamerV2(owner);
        lockable = new PnV2LockableStub(address(usdc));
        streamer.registerStream(address(lockable), address(usdc), 30 days);
        mp2 = new MultiPoolerV2(owner);

        address weth = address(new PnV2Token());
        for (uint256 i; i < 3; ++i) {
            address target = address(new PnV2Token());
            v1[i] = new Uniboost(address(usdc), address(0xBEEF), address(new PnV2PairStub(target, weth)), target, owner);
            v1[i].setRecipient(address(lockable));
            v1[i].setNudgeStreamer(address(streamer));
            v1[i].setDonationSplit(50);
            v1[i].setMetadata(string.concat("V1-", vm.toString(i)), "ipfs://img", "desc");
            nft.registerDispatcher(address(v1[i]), v1Prices[i], 2); // 1/2/3
        }
        nft.registerDispatcher(address(new GatherV2(address(usdc), owner, owner)), 18.6e18, 1); // 4
        nft.registerDispatcher(address(new GatherV2(address(usdc), owner, owner)), 11e6, 2); // 5
        nft.registerDispatcher(address(new GatherV2(address(usdc), owner, owner)), 10e6, 10); // 6
        nft.setDispatcherDisabled(6, true);
        ratchetV1 = new GatherV2(address(usdc), owner, owner);
        ratchetV1.setMetadata("Ratchet", "ipfs://ratchet", "ratchet desc");
        nft.registerDispatcher(address(ratchetV1), 70e6, 0); // 7
        nft.setDispatcherDisabled(7, true);

        uint256[] memory accepted = new uint256[](3);
        (accepted[0], accepted[1], accepted[2]) = (1, 2, 3);
        gate = new StepLockGate(
            owner,
            IStepLockMinter(address(lockable)),
            INFTMinterV2(address(nft)),
            IERC1155(address(nft)),
            accepted,
            10,
            10,
            1
        );
        // The live gate is enabled (step-lock). enable() itself needs a priced step minter; the fixture stands it in.
        vm.mockCall(address(gate), abi.encodeWithSignature("enabled()"), abi.encode(true));
        for (uint256 i; i < 3; ++i) {
            bms[i] = new BatchNFTMinter(owner);
            bms[i].setTokenMinter(ITokenMinterV2(address(nft)));
            bms[i].setDispatcherIndex(1 + i);
        }
    }

    function _inputs() internal view returns (W.Inputs memory) {
        return W.Inputs({
            owner: owner,
            nftMinter: nft,
            gate: gate,
            lockableMinter: address(lockable),
            streamer: streamer,
            multiPoolerV2: mp2,
            usdc: address(usdc),
            v1: v1,
            ratchetV1: address(ratchetV1)
        });
    }

    /// @dev Steps 1-8 and 10 in the scripts' order; returns what was deployed.
    function _run() internal returns (W.Deployed memory d, BatchNFTMinter rb, uint256 ratchetPrice) {
        W.Inputs memory t = _inputs();
        d = W.deployDispatchers(t);
        W.requireStreamReady(t);
        W.authorisePooler(t, d);
        ratchetPrice = W.register(t, d);
        W.disableV1(nft);
        W.acceptOnGate(gate);
        W.repointBatchMinters(bms, nft);
        rb = new BatchNFTMinter(owner);
        rb.setTokenMinter(ITokenMinterV2(address(nft)));
        rb.setDispatcherIndex(nft.dispatcherToIndex(address(d.ratchetV2)));
        W.checkRatchetV2BatchMinter(rb, nft);
        W.requireEndState(t, d);
    }

    function test_parametersArePinned() public pure {
        assertEq(W.EYE_V2_INDEX, 8);
        assertEq(W.SCX_V2_INDEX, 9);
        assertEq(W.FLX_V2_INDEX, 10);
        assertEq(W.RATCHET_V2_INDEX, 11);
        assertEq(W.V2_DONATION_SPLIT, 50, "V2 split 50 (design 3.2)");
        assertEq(W.RATCHET_V2_DONATION_SPLIT, 100, "Ratchet V2 split 100 (D1)");
        assertEq(W.V2_GROWTH_BPS, 2, "V2 growth 2 bp (D2)");
        assertEq(W.RATCHET_V2_GROWTH_BPS, 1, "Ratchet V2 growth 1 bp (D2)");
    }

    function test_endState() public {
        (W.Deployed memory d, BatchNFTMinter rb, uint256 ratchetPrice) = _run();

        assertEq(nft.nextIndex(), 12, "indices 8-11 appended");
        for (uint256 i; i < 3; ++i) {
            Uniboost u = d.v2[i];
            (address disp, uint256 p, uint256 g, bool disabled) = nft.configs(8 + i);
            assertEq(disp, address(u), "V2 index");
            assertEq(p, v1Prices[i], "V2 starts at its V1 counterpart's price");
            assertEq(g, 2, "V2 growth");
            assertFalse(disabled, "V2 enabled");
            assertEq(u.targetToken(), v1[i].targetToken(), "same target token");
            assertEq(u.targetPool(), v1[i].targetPool(), "same target pool");
            assertEq(u.recipient(), address(lockable), "recipient = lockable minter");
            assertEq(u.nudgeStreamer(), address(streamer), "streamer = NudgeStreamerV2");
            assertEq(u.donationSplit(), 50);
            assertEq(u.poolerAuthVersion(address(mp2)), u.authVersion(), "MultiPoolerV2 authorised on V2");
            assertEq(u.name(), v1[i].name(), "metadata copied from V1 (D9)");
            assertEq(u.image(), v1[i].image());
            assertEq(u.owner(), owner);
            assertEq(bms[i].dispatcherIndex(), 8 + i, "batch minter repointed (D8)");
            (,,, bool v1Disabled) = nft.configs(1 + i);
            assertTrue(v1Disabled, "V1 disabled");
        }
        (address d11, uint256 p11, uint256 g11, bool dis11) = nft.configs(11);
        assertEq(d11, address(d.ratchetV2));
        assertEq(ratchetPrice, 11_027_061, "Ratchet V2 = lowest V1 price");
        assertEq(p11, ratchetPrice);
        assertEq(g11, 1);
        assertFalse(dis11);
        assertEq(d.ratchetV2.donationSplit(), 100);
        assertEq(d.ratchetV2.poolerAuthVersion(address(mp2)), 0, "no pooler on Ratchet V2");
        assertEq(d.ratchetV2.targetToken(), v1[0].targetToken(), "vestigial EYE target (D1)");
        assertEq(d.ratchetV2.name(), "Ratchet", "Ratchet V2 metadata copied from ratchet V1");
        (,,, bool dis7) = nft.configs(7);
        assertTrue(dis7, "ratchet V1 stays disabled");

        assertEq(gate.acceptedIndices().length, 7);
        for (uint256 id = 8; id <= 11; ++id) {
            assertTrue(gate.acceptedIndex(id), "8-11 accepted");
        }
        assertTrue(gate.acceptedIndex(1) && gate.acceptedIndex(2) && gate.acceptedIndex(3), "1/2/3 stay accepted");
        assertFalse(gate.acceptedIndex(7), "7 never accepted");
        assertTrue(gate.enabled(), "gate stays enabled");

        assertEq(rb.dispatcherIndex(), 11);
        assertEq(rb.nudgeSize(), 0);
        (uint256 dur,,,) = streamer.streams(address(lockable), address(usdc));
        assertEq(dur, 30 days, "stream untouched (no registerStream, D5)");
    }

    function test_ratchetV2SendsEverythingToTheStream() public {
        (W.Deployed memory d,,) = _run();
        uint256 p = 11_027_061;
        address who = makeAddr("minter");
        usdc.mint(who, p);
        vm.startPrank(who);
        usdc.approve(address(nft), p);
        nft.mint(11, who);
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(d.ratchetV2)), 0, "Ratchet V2 retains nothing");
        assertEq(usdc.balanceOf(address(streamer)) + usdc.balanceOf(address(lockable)), p, "100% to the stream");
        vm.expectRevert("Uniboost: caller not authorized pooler");
        vm.prank(address(mp2));
        d.ratchetV2.pool(1, 0, 0, 0);
    }

    function test_v1MintReverts() public {
        _run();
        address who = makeAddr("minter");
        usdc.mint(who, 20e6);
        vm.startPrank(who);
        usdc.approve(address(nft), 20e6);
        vm.expectRevert("NFTMinterV2: dispatcher is disabled");
        nft.mint(1, who);
        vm.stopPrank();
    }

    function test_endStateRejectsAHookOnV2() public {
        W.Inputs memory t = _inputs();
        (W.Deployed memory d,,) = _run();
        d.v2[1].setHook(IDispatchHook(address(new GatherV2(address(usdc), owner, owner))));
        vm.expectRevert("story-154: V2 Uniboost hook is not DefaultDispatchHook");
        this.endState(t, d);
    }

    function test_endStateRejectsReEnabledV1() public {
        W.Inputs memory t = _inputs();
        (W.Deployed memory d,,) = _run();
        nft.setDispatcherDisabled(2, false);
        vm.expectRevert("story-154: V1 index 1/2/3 is still mintable");
        this.endState(t, d);
    }

    function test_refusesWhenStreamMissing() public {
        W.Inputs memory t = _inputs();
        t.lockableMinter = address(new PnV2LockableStub(address(usdc))); // no stream registered
        vm.expectRevert("story-154: (lockable, USDC) stream is not registered on NudgeStreamerV2");
        this.streamReady(t);
    }

    function endState(W.Inputs memory t, W.Deployed memory d) external view {
        W.requireEndState(t, d);
    }

    function streamReady(W.Inputs memory t) external view {
        W.requireStreamReady(t);
    }

    /// @dev Parity: DeployMocks and DeployMocksSepolia make the same Phase 11.23 library calls in the same order,
    ///      and neither calls registerStream / setHook / enable / disable inside the phase.
    function test_scriptsMirrorEachOther() public view {
        string[11] memory seq = [
            "ProtocolNftV2LocalWiring.deployDispatchers(t)",
            "ProtocolNftV2LocalWiring.requireStreamReady(t)",
            "ProtocolNftV2LocalWiring.authorisePooler(t, d)",
            "ProtocolNftV2LocalWiring.register(t, d)",
            "_mintV1BeforeDisable(deployer)",
            "ProtocolNftV2LocalWiring.disableV1(nftMinterV2)",
            "ProtocolNftV2LocalWiring.acceptOnGate(stepLockGate)",
            "ProtocolNftV2LocalWiring.repointBatchMinters([eyeBatchNFTMinter, scxBatchNFTMinter, flxBatchNFTMinter], nftMinterV2)",
            "\"RatchetV2BatchNFTMinter\", deployer)",
            "ProtocolNftV2LocalWiring.checkRatchetV2BatchMinter(ratchetV2BatchNFTMinter, nftMinterV2)",
            "ProtocolNftV2LocalWiring.requireEndState(t, d)"
        ];
        string[2] memory files = ["script/DeployMocks.s.sol", "script/DeployMocksSepolia.s.sol"];
        for (uint256 f; f < 2; ++f) {
            string memory body = _phaseBody(vm.readFile(files[f]));
            uint256 last;
            for (uint256 i; i < seq.length; ++i) {
                uint256 at = _indexOf(body, seq[i], last);
                assertTrue(at != type(uint256).max, string.concat(files[f], " misses / reorders: ", seq[i]));
                last = at + 1;
            }
            string[4] memory forbidden = ["registerStream", "setHook", ".enable()", ".disable()"];
            for (uint256 i; i < 4; ++i) {
                assertEq(
                    _indexOf(body, forbidden[i], 0), type(uint256).max, string.concat(files[f], ": ", forbidden[i])
                );
            }
        }
    }

    /// @dev The text of `_deployProtocolNftV2` (up to the next function).
    function _phaseBody(string memory src) internal pure returns (string memory) {
        uint256 start = _indexOf(src, "function _deployProtocolNftV2(", 0);
        require(start != type(uint256).max, "phase function missing");
        uint256 end = _indexOf(src, "function _protocolNftV2Inputs(", start);
        require(end != type(uint256).max, "inputs function missing");
        bytes memory s = bytes(src);
        bytes memory out = new bytes(end - start);
        for (uint256 i; i < out.length; ++i) {
            out[i] = s[start + i];
        }
        return string(out);
    }

    function _indexOf(string memory hay, string memory needle, uint256 from) internal pure returns (uint256) {
        bytes memory h = bytes(hay);
        bytes memory n = bytes(needle);
        if (n.length == 0 || h.length < n.length) return type(uint256).max;
        for (uint256 i = from; i + n.length <= h.length; ++i) {
            bool hit = true;
            for (uint256 j; j < n.length; ++j) {
                if (h[i + j] != n[j]) {
                    hit = false;
                    break;
                }
            }
            if (hit) return i;
        }
        return type(uint256).max;
    }
}
