// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { DeploymentResult } from "../../../../../script/config/DeploymentTypes.sol";
import { DayMarketConfig } from "../../../../../script/deploy/templates/royco-day-balancer-v3/DayMarketTypes.sol";
import { NAV_UNIT, TRANCHE_UNIT, toNAVUnits, toTrancheUnits } from "../../../../../src/libraries/Units.sol";
import { Test_SeniorTrancheDepositWithdrawBase } from "../Test_SeniorTrancheDepositWithdrawBase.t.sol";
import { BaselineMarket } from "../../../../utils/BaselineMarket.sol";

/**
 * @title Apyx_apyUSD_Senior
 * @notice Runs the senior-tranche deposit/withdraw suite against the real forked Apyx apyUSD market. The test methods
 *         + senior helpers come from `Test_SeniorTrancheDepositWithdrawBase` (which extends the ERC4626-Chainlink-Balancer
 *         per-kernel base for the sim/deal/oracle hooks); this concrete only supplies the per-market config. `setUp` is
 *         inherited from `Test_KernelSuiteBase`.
 */
contract Apyx_apyUSD_Senior is Test_SeniorTrancheDepositWithdrawBase {
    address internal constant APYUSD_VAULT = 0x38EEb52F0771140d10c4E9A9a72349A329Fe8a6A; // ST/JT ERC4626 asset
    address internal constant APXUSD_USD_FEED = 0x651b101f72F82630cf59c68E6EE4305aFBd3B1F5; // base(apxUSD)->NAV feed
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // LPT pool quote asset

    function _baseAssetToNavOracle() internal pure override returns (address) {
        return APXUSD_USD_FEED;
    }

    function getTestConfig() public pure override returns (TestConfig memory) {
        return TestConfig({
            forkBlock: 26_714_000,
            forkRpcUrlEnvVar: "MAINNET_RPC_URL",
            stAsset: APYUSD_VAULT,
            jtAsset: APYUSD_VAULT,
            quoteAsset: USDC,
            hasLiquidityProviderTranche: true,
            initialFunding: 1_000_000e18
        });
    }

    function _deployKernelAndMarket() internal override returns (DeploymentResult memory) {
        // The template pulls the genesis pool seed from the configured funder. Repoint the funder at the broadcasting
        // deployer, which approves the template from inside the script's broadcast, and fund it with the seed legs
        DayMarketConfig memory cfg = MARKET_REGISTRY.getDayMarketConfig(BaselineMarket.NAME);
        deal(cfg.pool.quoteAsset, DEPLOYER.addr, cfg.poolInitialization.quoteAmount);
        if (cfg.poolInitialization.collateralAmount != 0) {
            deal(cfg.collateralAsset, DEPLOYER.addr, cfg.poolInitialization.collateralAmount);
        }
        return _deployMarketThroughPipeline(cfg);
    }

    function maxTrancheUnitDelta() public pure override returns (TRANCHE_UNIT) {
        return toTrancheUnits(uint256(1e12));
    }

    function maxNAVDelta() public pure override returns (NAV_UNIT) {
        return toNAVUnits(uint256(1e12));
    }
}
