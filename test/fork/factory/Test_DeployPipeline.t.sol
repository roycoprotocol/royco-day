// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { Test } from "../../../lib/forge-std/src/Test.sol";
import { Vm } from "../../../lib/forge-std/src/Vm.sol";
import { IERC20 } from "../../../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import { BootstrapChainComponent } from "../../../script/deploy/BootstrapChain.s.sol";
import { RenounceDeployerRolesComponent } from "../../../script/deploy/core/RenounceDeployerRoles.s.sol";
import { DayMarketRegistry } from "../../../script/deploy/templates/royco-day-balancer-v3/DayMarketRegistry.sol";
import { DayMarketConfig } from "../../../script/deploy/templates/royco-day-balancer-v3/DayMarketTypes.sol";
import { DeployMarketComponent } from "../../../script/deploy/templates/royco-day-balancer-v3/DeployMarket.s.sol";
import { RoycoBlacklist } from "../../../src/auth/RoycoBlacklist.sol";
import { RoycoFactory } from "../../../src/factory/RoycoFactory.sol";
import { RoycoDayBalancerV3MarketDeploymentTemplate } from "../../../src/factory/templates/RoycoDayBalancerV3MarketDeploymentTemplate.sol";
import { ChainDeployment, DeploymentResult, ERC4626SharePriceOracleParams, MarketUpstream, TemplatePolicy } from "../../../script/config/DeploymentTypes.sol";

/// @title Test_DeployPipeline
/// @notice END-TO-END guard for the decomposed deployment pipeline: runs the REAL runbook — `BootstrapChainComponent`
///         (core -> periphery -> role graph -> blacklist -> implementations -> template -> YDMs) then
///         `DeployMarketComponent.deployMarket(struct)` then the renounce step — exactly as production would, and
///         asserts the market lands with every component wired. This is the composition the per-component scripts
///         must keep honoring: periphery-before-role-graph and renounce-last live HERE, not in any monolith.
/// @dev Requires a mainnet fork. FAILS (env not found) when `MAINNET_RPC_URL` is unset, instead of silently passing.
contract Test_DeployPipeline is Test {
    uint256 internal constant FORK_BLOCK = 26_714_000;

    /// @dev The local test-harness deployer — its predicted factory is pinned by Test_DeterministicAddresses
    address internal constant LOCAL_HARNESS_FACTORY = 0x7B699A06782e91F959114BE36291E0190c5AD28b;

    /// @dev The retired V1 system's live mainnet template, which the new system must share nothing with
    address internal constant RETIRED_V1_TEMPLATE = 0xDA3fd0EFF34f201436F21806A0F2A0B55A5b97f1;

    Vm.Wallet internal DEPLOYER;

    function setUp() public {
        vm.createSelectFork(vm.envString("MAINNET_RPC_URL"), FORK_BLOCK);
        DEPLOYER = vm.createWallet("DEPLOYER");
        vm.deal(DEPLOYER.addr, 100 ether);
    }

    function test_Runbook_BootstrapThenMarketThenRenounce() external {
        // 1. Bootstrap the chain through the orchestrator (production salts: the whole suite runs the prod config)
        BootstrapChainComponent bootstrap = new BootstrapChainComponent(false, address(0));
        ChainDeployment memory chain = bootstrap.bootstrap(DEPLOYER.privateKey);

        assertEq(chain.factory, LOCAL_HARNESS_FACTORY, "the pipeline must land the factory on the canary-pinned address");
        assertTrue(chain.amExisted == false, "fresh fork: the AccessManager must be newly deployed");
        assertTrue(RoycoFactory(chain.factory).isTemplateEnabled(chain.template), "the template must be registered");

        _assertSharesNothingWithRetiredSystem(chain);

        // 2. Deploy the APYX market from its production config, exactly as the market script's CLI would. The one field
        //    that must be refreshed before every deployment is the attested share-price timestamp
        DayMarketRegistry registry = new DayMarketRegistry();
        DayMarketConfig memory cfg = registry.getDayMarketConfig("APYX");
        ERC4626SharePriceOracleParams memory oracleParams = abi.decode(cfg.oracle.specificParams, (ERC4626SharePriceOracleParams));
        oracleParams.lastUpdate = uint32(block.timestamp);
        cfg.oracle.specificParams = abi.encode(oracleParams);
        deal(cfg.pool.quoteAsset, DEPLOYER.addr, cfg.poolInitialization.quoteAmount);
        // The blacklist is per-market now: the deployer stands one up and threads it through the market config
        cfg.roycoBlacklist = address(new RoycoBlacklist(DEPLOYER.addr, address(0), new address[](0)));

        DeployMarketComponent market = new DeployMarketComponent(
            MarketUpstream({
                accessManager: chain.accessManager,
                factory: chain.factory,
                entryPoint: chain.entryPoint,
                marketSyncer: chain.marketSyncer,
                template: chain.template
            })
        );
        DeploymentResult memory r = market.deployMarket(cfg, registry.getMarketId("APYX", chain.factory), DEPLOYER.privateKey);

        assertTrue(address(r.kernel) != address(0) && address(r.seniorTranche) != address(0), "market components must deploy");
        assertEq(r.kernel.collateralAsset(), cfg.collateralAsset, "kernel wired to the config's collateral");
        assertEq(r.kernel.quoteAsset(), cfg.pool.quoteAsset, "kernel wired to the config's quote leg");
        assertEq(r.roycoBlacklist, cfg.roycoBlacklist, "blacklist threaded through");

        // 3. Finalize: the explicit renounce step still works AFTER the market deployment
        RenounceDeployerRolesComponent renounce = new RenounceDeployerRolesComponent(chain.accessManager);
        renounce.execute(address(0xFAC7047ADdd111), !chain.amExisted, DEPLOYER.privateKey);
    }

    /// @dev The retired system's contracts are live at the fork block, so a salt that escapes the version namespace
    ///      would resolve to one of them and be silently reused
    function _assertSharesNothingWithRetiredSystem(ChainDeployment memory _chain) internal view {
        RoycoDayBalancerV3MarketDeploymentTemplate retired = RoycoDayBalancerV3MarketDeploymentTemplate(RETIRED_V1_TEMPLATE);
        RoycoDayBalancerV3MarketDeploymentTemplate fresh = RoycoDayBalancerV3MarketDeploymentTemplate(_chain.template);
        assertGt(RETIRED_V1_TEMPLATE.code.length, 0, "the retired template must be live for this check to mean anything");
        assertTrue(address(fresh) != RETIRED_V1_TEMPLATE, "template shared with the retired system");
        assertTrue(fresh.SENIOR_TRANCHE_BEACON() != retired.SENIOR_TRANCHE_BEACON(), "senior tranche beacon shared with the retired system");
        assertTrue(fresh.JUNIOR_TRANCHE_BEACON() != retired.JUNIOR_TRANCHE_BEACON(), "junior tranche beacon shared with the retired system");
        assertTrue(
            fresh.LIQUIDITY_PROVIDER_TRANCHE_BEACON() != retired.LIQUIDITY_PROVIDER_TRANCHE_BEACON(), "LP tranche beacon shared with the retired system"
        );
        assertTrue(fresh.KERNEL_BEACON() != retired.KERNEL_BEACON(), "kernel beacon shared with the retired system");
        assertTrue(fresh.ACCOUNTANT_BEACON() != retired.ACCOUNTANT_BEACON(), "accountant beacon shared with the retired system");
        assertTrue(
            fresh.BPT_ORACLE_CONSTANT_PRICE_FEED() != retired.BPT_ORACLE_CONSTANT_PRICE_FEED(), "constant price feed shared with the retired system"
        );
        assertTrue(address(fresh.BALANCER_V3_VAULT()) != address(retired.BALANCER_V3_VAULT()), "Balancer vault shared with the retired system");
        string[13] memory names = [
            "STATIC_CURVE",
            "ADAPTIVE_CURVE_V1",
            "FIXED",
            "ADAPTIVE_CURVE_V2_10",
            "ADAPTIVE_CURVE_V2_20",
            "ADAPTIVE_CURVE_V2_30",
            "ADAPTIVE_CURVE_V2_40",
            "ADAPTIVE_CURVE_V2_50",
            "ADAPTIVE_CURVE_V2_60",
            "ADAPTIVE_CURVE_V2_70",
            "ADAPTIVE_CURVE_V2_80",
            "ADAPTIVE_CURVE_V2_90",
            "ADAPTIVE_CURVE_V2_100"
        ];
        for (uint256 i; i < names.length; ++i) {
            assertTrue(fresh.jtYdms(names[i]) != address(0) && fresh.lptYdms(names[i]) != address(0), string.concat(names[i], " not registered"));
            assertTrue(fresh.jtYdms(names[i]) != retired.jtYdms(names[i]), string.concat(names[i], " JT model shared with the retired system"));
            assertTrue(fresh.lptYdms(names[i]) != retired.lptYdms(names[i]), string.concat(names[i], " LPT model shared with the retired system"));
        }
    }
}
