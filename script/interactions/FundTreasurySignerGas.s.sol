// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// ============================================================================
// Send a small USD-denominated amount of ETH from the owner/deployer wallet to
// a co-signer of the Phoenix treasury Safe, so that signer can pay gas.
//
// PURPOSE
//   Behodler company gas expense. SIGNER is one of several signers on the Safe
//   that will be the Phoenix treasury wallet. The ETH pays gas for co-signing
//   and executing treasury transactions. It is not income, a sale or a salary.
//
// WHAT THIS DOES (1 mainnet transaction from 0xCad1…D0B6)
//   Plain ETH transfer of FUND_USD worth of ETH, priced at Chainlink ETH/USD.
//
// SAFETY PARAMETERS (CLAUDE.md "Configuration Safety")
//   - Recipient: hardcoded, supplied by the owner on 2026-12-27. Must have no
//     code (the signer is an EOA, not the Safe itself).
//   - Amount: FUND_USD, whole dollars, default 20 (owner request 2026-12-27),
//     hard cap MAX_FUND_USD = 100 against a typo.
//   - Price: Chainlink ETH/USD, staleness limit 1h heartbeat + 10m.
//   - Repeat guard: refuses if SIGNER already holds at least the amount being
//     sent, so an accidental second run does not fund it twice.
//
// Run: npm run fund-treasury-signer:preview    (mainnet fork, impersonates OWNER)
//      npm run fund-treasury-signer:broadcast  (Ledger m/44'/60'/46'/0/0; records
//                                               the tx in ledger/transactions.csv)
// ============================================================================

import "@forge-std/Script.sol";
import "@forge-std/console.sol";

interface IChainlinkFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

contract FundTreasurySignerGas is Script {
    address public constant OWNER = 0xCad1a7864a108DBFF67F4b8af71fAB0C7A86D0B6;
    address public constant SIGNER = 0xad4942a42104e8ac6f10ca8908E74A4F93F0a267;
    address public constant CHAINLINK_ETH_USD = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;

    uint256 public constant DEFAULT_FUND_USD = 20;
    uint256 public constant MAX_FUND_USD = 100;
    uint256 public constant MAX_ORACLE_AGE = 1 hours + 10 minutes; // ETH/USD heartbeat is 1h

    function run() external {
        fund(vm.envOr("FUND_USD", DEFAULT_FUND_USD), vm.envOr("PREVIEW_MODE", false));
    }

    function fund(uint256 usd, bool isPreview) public returns (uint256 amount) {
        require(block.chainid == 1, "mainnet only");
        require(usd > 0 && usd <= MAX_FUND_USD, "FUND_USD out of (0, 100]");
        require(SIGNER.code.length == 0, "SIGNER has code: expected an EOA");

        amount = ethForUsd(usd);
        uint256 signerBefore = SIGNER.balance;
        console.log("USD to send:          ", usd);
        console.log("ETH to send (wei):    ", amount);
        console.log("OWNER balance (wei):  ", OWNER.balance);
        console.log("SIGNER balance (wei): ", signerBefore);
        require(signerBefore < amount, "SIGNER already funded");
        require(OWNER.balance > amount, "OWNER balance too low");

        if (isPreview) vm.startPrank(OWNER);
        else vm.startBroadcast(OWNER);
        (bool ok,) = payable(SIGNER).call{value: amount}("");
        if (isPreview) vm.stopPrank();
        else vm.stopBroadcast();

        require(ok, "ETH transfer failed");
        require(SIGNER.balance == signerBefore + amount, "SIGNER did not receive the amount");
        console.log("=== Done: sent to", SIGNER, "===");
    }

    /// @dev ETH (18dp) worth `usd` whole dollars at the Chainlink ETH/USD price.
    function ethForUsd(uint256 usd) public view returns (uint256) {
        IChainlinkFeed feed = IChainlinkFeed(CHAINLINK_ETH_USD);
        (, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();
        require(answer > 0, "Chainlink ETH/USD answer <= 0");
        require(block.timestamp - updatedAt <= MAX_ORACLE_AGE, "Chainlink ETH/USD stale");
        return (usd * 1e18 * 10 ** feed.decimals()) / uint256(answer);
    }
}
