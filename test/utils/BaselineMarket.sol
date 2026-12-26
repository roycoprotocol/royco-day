// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { AdaptiveCurveYDM_V2_Params, ERC4626SharePriceOracleParams, YDMType } from "../../script/config/DeploymentTypes.sol";
import { DayMarketRegistry } from "../../script/deploy/templates/royco-day-balancer-v3/DayMarketRegistry.sol";
import { AccountantEconomics, DayMarketConfig, YDMSelection } from "../../script/deploy/templates/royco-day-balancer-v3/DayMarketTypes.sol";

/**
 * @title BaselineMarket
 * @notice The TEST-ONLY market the shared fork suites run against: the real apyUSD collateral, share-price oracle, and
 *         USDC quoted pool of the APYX config, under the plain economics those suites' hand-derived expectations assume
 *         (10% coverage, no fixed term, no market-making floor, and the LPT liquidity premium off)
 * @dev Registered under its own name so it never shadows a production config: a suite that wants the real APYX
 *      economics still reads "APYX", and retuning the APYX economics cannot move an expectation written against this
 */
library BaselineMarket {
    string internal constant NAME = "Baseline apyUSD";

    /// @notice Registers the baseline market in `_registry`. Call after the fork is selected: it attests the vault's
    ///         share price as current at the fork block, which production attests by hand before each deployment
    function register(DayMarketRegistry _registry) internal {
        DayMarketConfig memory cfg = _registry.getDayMarketConfig("APYX");
        cfg.marketName = NAME;

        ERC4626SharePriceOracleParams memory oracleParams = abi.decode(cfg.oracle.specificParams, (ERC4626SharePriceOracleParams));
        oracleParams.lastUpdate = uint32(block.timestamp);
        oracleParams.vaultSharePriceStalenessThresholdSeconds = 8 days;
        cfg.oracle.specificParams = abi.encode(oracleParams);

        YDMSelection memory curve = YDMSelection({
            ydmType: YDMType.AdaptiveCurve_V2,
            curveParams: abi.encode(
                AdaptiveCurveYDM_V2_Params({ yieldShareAtZeroUtilWAD: 0.11e18, yieldShareAtTargetUtilWAD: 0.11e18, yieldShareAtFullUtilWAD: 0.31e18 })
            )
        });
        cfg.accountant = AccountantEconomics({
            fixedTermGracePeriodSeconds: 0,
            minCoverageWAD: 0.1e18,
            coverageLiquidationUtilizationWAD: 1.0009009e18,
            minLiquidityWAD: 0,
            jtYdm: curve,
            lptYdm: curve,
            maxJTYieldShareWAD: 1e18,
            maxLPTYieldShareWAD: 0,
            fixedTermDurationSeconds: 0,
            dustTolerance: 5
        });
        cfg.kernel.stSelfLiquidationBonusWAD = 0.005e18;

        _registry.overrideDayMarketConfigForTest(cfg);
    }
}
