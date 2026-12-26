// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { Test } from "../../../lib/forge-std/src/Test.sol";
import { RoycoDeterministic } from "../../../script/deploy/utils/RoycoDeterministic.sol";
import { RoycoAccessManager } from "../../../src/factory/RoycoAccessManager.sol";

/// @title Test_DeterministicAddresses
/// @notice ADDRESS CANARY for the deployment-script decomposition: every deterministic address the deploy path
///         derives — the factory proxies per (deployer, environment) and the prod periphery pair — is pinned here as
///         a hardcoded constant captured from the monolithic script BEFORE the split, now asserted against the shared library. Any refactor that changes a
///         salt preimage, a creation-code hash boundary, or a prediction derivation trips this suite instead of
///         silently moving every deployed address.
/// @dev If a trip is INTENTIONAL (a deliberate salt bump or contract change), recapture the constants in one commit
///      that says so.
contract Test_DeterministicAddresses is Test {
    // The deployer EOAs the captured predictions derive from. These live HERE, not in the script configs: the
    // deploy pipeline itself has no dependency on any particular deployer address — every prediction derives from
    // the broadcasting key at run time. The canary pins the historical (deployer -> address) captures only.
    address internal constant DEPLOYER = 0x35518D5E1fD8105FC325c5c171c329c3B10b254c;
    /// @dev The test harness deployer, `vm.createWallet("DEPLOYER")` (private key keccak256("DEPLOYER")).
    address internal constant TEST_HARNESS_DEPLOYER = 0x3A383B39c10856a75B9E3f6eda6fCC8fC3334050;

    // Recaptured 2026-12-26: PROD_SALT_SUFFIX moved to "_PROD_V2.0.0" (the post-acquisition system, isolated from the
    // retired V1 instance) and the compiler moved to solc 0.8.39, so every address below is fresh. FACTORY_PROXY_SALT is
    // still the one mined for V1, so the factory carries no vanity prefix until a salt is mined for the new namespace.
    address internal constant PROD_FACTORY = 0x1F02f528A27706c37F2465705dA411eAE04374D3;
    address internal constant LOCAL_HARNESS_FACTORY = 0x7B699A06782e91F959114BE36291E0190c5AD28b;
    address internal constant TEST_ENV_FACTORY = 0xb61fDF979651618d76b0084a8E33A005633181D7;
    address internal constant PROD_ACCESS_MANAGER = 0xEC277e022895c092f35897F07811e8406413055f;
    address internal constant PROD_ENTRY_POINT = 0x5A0BA80B90c48401952E4885E10223B3CbCD2DBD;
    address internal constant PROD_MARKET_SYNCER = 0x61fd75B66843316Ae58670559A3a999053148F74;

    // The retired V1 system's live singletons (_PROD_V1.0.2). The new system must never resolve to any of them
    address internal constant RETIRED_FACTORY = 0xaAAaaAAAaE46cA12Bf3810DF8C13c5E8A4400812;
    address internal constant RETIRED_ACCESS_MANAGER = 0x82EecE4a736db0767370d2DfFdE9BDF6e38AaeB8;
    address internal constant RETIRED_ENTRY_POINT = 0xaF55a0c251690d9322b5F94b7e50EE895750262c;
    address internal constant RETIRED_MARKET_SYNCER = 0x387e025306cb1C41fe7AB752D9C04607E03Bb8CE;

    /// @notice No singleton of the new system lands on the retired system's address
    function test_Canary_ProdSharesNoSingletonWithRetiredSystem() public pure {
        assertTrue(PROD_FACTORY != RETIRED_FACTORY, "factory shared with the retired system");
        assertTrue(PROD_ACCESS_MANAGER != RETIRED_ACCESS_MANAGER, "AccessManager shared with the retired system");
        assertTrue(PROD_ENTRY_POINT != RETIRED_ENTRY_POINT, "entry point shared with the retired system");
        assertTrue(PROD_MARKET_SYNCER != RETIRED_MARKET_SYNCER, "market syncer shared with the retired system");
    }

    function test_Canary_FactoryPredictionsUnchanged() public view {
        assertEq(RoycoDeterministic.predictFactoryProxy(DEPLOYER, false), PROD_FACTORY, "prod factory prediction drifted");
        assertEq(RoycoDeterministic.predictFactoryProxy(TEST_HARNESS_DEPLOYER, false), LOCAL_HARNESS_FACTORY, "local harness factory prediction drifted");
        assertEq(RoycoDeterministic.predictFactoryProxy(DEPLOYER, true), TEST_ENV_FACTORY, "test-env factory prediction drifted");
    }

    function test_Canary_ProdPeripheryPredictionsUnchanged() public view {
        address am = RoycoDeterministic.create2Address(
            RoycoDeterministic.singletonSalt("ROYCO_ACCESS_MANAGER", false),
            keccak256(abi.encodePacked(type(RoycoAccessManager).creationCode, abi.encode(DEPLOYER)))
        );
        assertEq(am, PROD_ACCESS_MANAGER, "prod AccessManager prediction drifted");
        (address ep, address syncer) = RoycoDeterministic.predictPeripherySingletons(am, PROD_FACTORY, false);
        assertEq(ep, PROD_ENTRY_POINT, "prod entry point prediction drifted");
        assertEq(syncer, PROD_MARKET_SYNCER, "prod market syncer prediction drifted");
    }
}
