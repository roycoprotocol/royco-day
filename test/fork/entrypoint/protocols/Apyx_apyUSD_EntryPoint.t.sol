// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { Test_EntryPointForkBase } from "../Test_EntryPointForkBase.t.sol";
import { BaselineMarket } from "../../../utils/BaselineMarket.sol";

/**
 * @title Apyx_apyUSD_EntryPoint
 * @notice The RoycoDayEntryPoint fork suite against the Apyx apyUSD mainnet market: ST/JT are the apyUSD ERC4626
 *         vault share priced base(apxUSD)->NAV via the Chainlink apxUSD/USD feed, the LPT holds the {apyUSD_share, USDC} Gyro
 *         E-CLP BPT, and the entry point is the production singleton the deploy pipeline wires. The inherited tests
 *         run the full request/execute/cancel lifecycle with hand-derived forfeiture numbers on the real assets
 * @dev Skips (like every config-driven fork suite) when MAINNET_RPC_URL is not configured
 */
contract Apyx_apyUSD_EntryPoint is Test_EntryPointForkBase {
    address internal constant APXUSD_USD_FEED = 0x651b101f72F82630cf59c68E6EE4305aFBd3B1F5; // base(apxUSD)->NAV feed

    function _marketName() internal pure override returns (string memory) {
        return BaselineMarket.NAME;
    }

    function _baseAssetToNavOracle() internal pure override returns (address) {
        return APXUSD_USD_FEED;
    }

    function _forkBlockNumber() internal pure override returns (uint256) {
        return 26_714_000;
    }
}
