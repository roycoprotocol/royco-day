// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { TemplatePolicy } from "../../config/DeploymentTypes.sol";
import { EnvConfig } from "./EnvConfig.sol";

/**
 * @title TemplateConfig
 * @notice The template deployment's own configuration: the SYSTEM policy the template is constructed with (protocol
 *         fees, fee recipient, and pool yield-fee flags) plus the per-chain Balancer venue factories.
 * @dev The policy is template construction state — no market deployer chooses it — and the template's CREATE2 salt
 *      hashes it, so changing any field here moves the template address (a deliberate redeploy).
 */
abstract contract TemplateConfig is EnvConfig {
    /// @dev The per-chain Balancer V3 venue factories the template family is constructed against
    mapping(uint256 chainId => address) internal GYRO_ECLP_POOL_FACTORY;
    mapping(uint256 chainId => address) internal ECLP_LP_ORACLE_FACTORY;

    /// @dev When set, `templatePolicy` returns this instead of the canonical values. Test-only: fork fixtures pin the
    ///      fee policy their reference math assumes without editing the production config
    bool internal templatePolicyOverridden;
    TemplatePolicy internal templatePolicyOverride;

    constructor() {
        // Frontier (Balancer V3 fork): https://github.com/frontier-fi/deployments/blob/main/addresses/ethereum.json
        GYRO_ECLP_POOL_FACTORY[1] = 0xED6D268cAdBea94c34E531C3401d41a882D66A8D;
        ECLP_LP_ORACLE_FACTORY[1] = 0x38c0CD8D4A868c7123E0E2eC1C0fAD8614E1E1D9;

        // Frontier (Balancer V3 fork): https://github.com/frontier-fi/deployments/blob/main/addresses/base.json
        GYRO_ECLP_POOL_FACTORY[8453] = 0xED6D268cAdBea94c34E531C3401d41a882D66A8D;
        ECLP_LP_ORACLE_FACTORY[8453] = 0x38c0CD8D4A868c7123E0E2eC1C0fAD8614E1E1D9;
    }

    /// @notice The Balancer venue factories the template is constructed against on `_chainId`
    function venueFactories(uint256 _chainId) public view returns (address gyroECLPPoolFactory, address eclpLPOracleFactory) {
        return (GYRO_ECLP_POOL_FACTORY[_chainId], ECLP_LP_ORACLE_FACTORY[_chainId]);
    }

    /// @notice The SYSTEM policy the template is constructed with for the environment
    function templatePolicy(bool _isTest) public view returns (TemplatePolicy memory) {
        if (templatePolicyOverridden) return templatePolicyOverride;
        return TemplatePolicy({
            protocolFeeRecipient: _isTest ? testDeploymentAdmin : PROTOCOL_FEE_RECIPIENT,
            stProtocolFeeWAD: 0,
            jtProtocolFeeWAD: 0,
            jtYieldShareProtocolFeeWAD: 0.05e18, // 5%
            lptYieldShareProtocolFeeWAD: 0.05e18, // 5%
            chargeYieldFeeOnSTShares: false,
            chargeYieldFeeOnQuoteAssets: false
        });
    }

    /// @notice Overrides the template policy, for tests that need a pinned fee set
    function overrideTemplatePolicyForTest(TemplatePolicy memory _policy) public {
        templatePolicyOverridden = true;
        templatePolicyOverride = _policy;
    }
}
