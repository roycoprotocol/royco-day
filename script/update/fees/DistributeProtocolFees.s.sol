// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import { IERC20 } from "../../../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import { IERC20Metadata } from "../../../lib/openzeppelin-contracts/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import { IRoycoDayEntryPoint } from "../../../src/interfaces/IRoycoDayEntryPoint.sol";
import { ParameterUpdateBase } from "../base/ParameterUpdateBase.sol";
import { console2 } from "lib/forge-std/src/console2.sol";

/// @dev The Royco Dawn entry point surface this script touches (Dawn is a separate repo)
interface IDawnEntryPoint {
    struct BaseRequest {
        address tranche;
        address receiver;
        uint32 executableAtTimestamp;
        uint64 executorBonusWAD;
    }

    struct RedemptionRequest {
        uint256 shares;
        uint256 navAtRequestTime;
        BaseRequest baseRequest;
    }

    function requestRedemption(address _tranche, uint256 _shares, address _receiver, uint64 _executorBonusWAD) external returns (uint256, uint32);
    function getRedemptionRequest(address _user, uint256 _requestNonce) external view returns (RedemptionRequest memory);
}

/// @dev OpenZeppelin v4 PaymentSplitter: `release` is permissionless and always pays `account`
interface IPaymentSplitter {
    function releasable(address token, address account) external view returns (uint256);
    function release(address token, address account) external;
}

/// @dev ERC4626 vault whose withdrawal queue is active: `redeem` escrows the shares into the current epoch
interface IQueuedVault {
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);
}

/**
 * @title DistributeProtocolFees
 * @notice Builds the Safe batches that clear the protocol fee sheet of 2026-12-19, row by row: rows marked red have
 *         their withdrawal INITIATED, every other row has its shares SENT to `DESTINATION`.
 * @dev Up to two batches per chain, one per signer. They touch disjoint balances, so they can be signed in any order:
 *        - FEE_SAFE: positions it holds, plus its PaymentSplitter entitlement (released in the batch).
 *        - FNDN: fees still accrued inside the entry points, which only FNDN may collect. Unmarked rows are collected
 *          straight to `DESTINATION`. Red rows are collected to FNDN and requested in the same atomic batch, with the
 *          FEE_SAFE as receiver of the proceeds.
 *      The same tranche can be red in one location and unmarked in the other, so the flag belongs to the row.
 *      Requests carry a zero executor bonus: after the delay anyone may execute them and the receiver is paid in full.
 *      A red row whose request reverts (market oracle down) is skipped and left where it is, and logged.
 *      Amounts are fixed at generation, fees accruing afterwards stay behind.
 *      Usage (simulation only; block 0 forks at latest, a pinned block lets a rerun resume from the RPC cache):
 *        forge script script/update/fees/DistributeProtocolFees.s.sol --sig "run(uint256,uint256)" <chainId> <block>
 *      If the Balancer sources fail to resolve OpenZeppelin, pass a remapping (-R) of its contracts directory to
 *      lib/openzeppelin-contracts/contracts/.
 */
contract DistributeProtocolFees is ParameterUpdateBase {
    /// @dev Receives the shares of every unmarked row
    address internal constant DESTINATION = 0x79B6bEB642cEF9c94E361EAd906000F9Ea8d7674;

    /// @dev The protocol fee recipient Safe, also the 45% payee of the PaymentSplitter
    address internal constant FEE_SAFE = 0x05ea95aE815809D77153Ed3500Ad6d936712b639;

    address internal constant DAWN_ENTRY_POINT = 0x63dA1229be88Fb4D20210147954a1a3e05f2581B;
    address internal constant PAYMENT_SPLITTER = 0xD6F9B6Cdf8dEb1B16E22b830166AD793fd9a0F9C;
    address internal constant SR_ROY_USDC = 0xcD9f5907F92818bC06c9Ad70217f089E190d2a32;
    address internal constant ROY_WSTETH = 0x41Ce72E04D349Eb957bdc373baA9c69207032c56;

    enum Action {
        SEND,
        WITHDRAW
    }

    /// @param entryPoint The entry point the tranche redeems through, and where the fees sit when `accrued`
    /// @param accrued Whether the fees are still accrued inside the entry point rather than held by the FEE_SAFE
    struct Row {
        address tranche;
        address entryPoint;
        bool accrued;
        Action action;
    }

    Row[] internal _rows;

    // ═══════════════════════════════════════════════════════════════════════════
    // THE SHEET
    // ═══════════════════════════════════════════════════════════════════════════

    function _loadRows(uint256 _chainId) internal {
        address dawn = DAWN_ENTRY_POINT;
        address day = ROYCO_ENTRY_POINT;
        if (_chainId == MAINNET) {
            // Held by the fee recipient Safe
            _row(0x73C641fe41EB0270C7f473f3c3E4A40eb97fd8dE, dawn, false, Action.SEND); // ROY-ST-autoUSD
            _row(0x6f0D6567099621deE3850C673d73c532071A888d, dawn, false, Action.SEND); // ROY-JT-autoUSD
            _row(0x66182442522D3049A941035190C315379c959250, dawn, false, Action.SEND); // ROY-ST-syrupUSDC
            _row(0x5f340B400F892bBFDed2e5c316369Dcbf05C282A, dawn, false, Action.SEND); // ROY-JT-syrupUSDC
            _row(0x1BA515a409DD702105415cDAAe439059aA0B402A, dawn, false, Action.SEND); // ROY-ST-eEARN
            _row(0x059bC7AA5000A26AAE2601CfbF060653Adf8Fd91, dawn, false, Action.SEND); // ROY-JT-eEARN
            _row(0xBd373c9D3D8976a4FECC504a93c768BBE8C3227C, dawn, false, Action.WITHDRAW); // ROY-ST-apyUSD
            _row(0xAB2ab53E1e2E2c5D7202918EC8c873712bcc4a2D, dawn, false, Action.WITHDRAW); // ROY-JT-apyUSD
            _row(0xD05D5B71911C710AB6587cd4eFC8dFB980F471AC, day, false, Action.WITHDRAW); // jr-pBedrockStrategies
            _row(0xda3380e26eBC7E0dFEc9141e9259534fa73dc9b7, day, false, Action.WITHDRAW); // jr-liUSD-8w
            _row(0x2070Af1C865f5d764F673Baf5654822947e71243, dawn, false, Action.WITHDRAW); // ROY-ST-sNUSD
            _row(0x3821eBea3BBbE23F3dea74f24082BD0f0b67f6c5, dawn, false, Action.WITHDRAW); // ROY-JT-sNUSD
            // Accrued in the Dawn entry point
            _row(0x91F00deE48313813f73828BD5f13eCcC44A0B895, dawn, true, Action.SEND); // jrStockMarketTRBasisTrade
            _row(0x3B0CeCD83Bb9eE016587CBe61Bea89E429dA7A09, dawn, true, Action.SEND); // jrStrUSD
            _row(0x059bC7AA5000A26AAE2601CfbF060653Adf8Fd91, dawn, true, Action.SEND); // ROY-JT-eEARN
            _row(0x6f0D6567099621deE3850C673d73c532071A888d, dawn, true, Action.SEND); // ROY-JT-autoUSD
            _row(0x5f340B400F892bBFDed2e5c316369Dcbf05C282A, dawn, true, Action.SEND); // ROY-JT-syrupUSDC
            _row(0xBd373c9D3D8976a4FECC504a93c768BBE8C3227C, dawn, true, Action.WITHDRAW); // ROY-ST-apyUSD
            _row(0xAB2ab53E1e2E2c5D7202918EC8c873712bcc4a2D, dawn, true, Action.WITHDRAW); // ROY-JT-apyUSD
            _row(0xe4060E83ad26618c7Ed56A02ce099beBA4f73b29, dawn, true, Action.WITHDRAW); // ROY-JT-stcUSD
            _row(0x1BA515a409DD702105415cDAAe439059aA0B402A, dawn, true, Action.WITHDRAW); // ROY-ST-eEARN
            _row(0x66182442522D3049A941035190C315379c959250, dawn, true, Action.WITHDRAW); // ROY-ST-syrupUSDC
            _row(0x3821eBea3BBbE23F3dea74f24082BD0f0b67f6c5, dawn, true, Action.WITHDRAW); // ROY-JT-sNUSD
            // Accrued in the Day entry point
            _row(0x28dE32dFe05bC5FDFAF1881bd115fa998C9a179E, day, true, Action.WITHDRAW); // sr-liUSD-8w
        } else if (_chainId == AVALANCHE) {
            _row(0xDA7bf1788aecb94fE6D5D3f739358De94f43E5C9, dawn, false, Action.SEND); // ROY-ST-savUSD
            _row(0x2dfde7811567562aaB39D0A292e43aa7195f6Cf6, dawn, false, Action.SEND); // ROY-JT-savUSD
            _row(0xDA7bf1788aecb94fE6D5D3f739358De94f43E5C9, dawn, true, Action.SEND); // ROY-ST-savUSD
            _row(0x2dfde7811567562aaB39D0A292e43aa7195f6Cf6, dawn, true, Action.SEND); // ROY-JT-savUSD
        } else if (_chainId == ARBITRUM) {
            _row(0x90465aad4e426948A4ea342AC49A1A38200B7017, dawn, false, Action.SEND); // ROY-ST-sUSDai
            _row(0xeB60a64039289a4c07879147073A1Ec5AEA91553, dawn, false, Action.SEND); // ROY-JT-sUSDai
            _row(0x90465aad4e426948A4ea342AC49A1A38200B7017, dawn, true, Action.SEND); // ROY-ST-sUSDai
            _row(0xeB60a64039289a4c07879147073A1Ec5AEA91553, dawn, true, Action.SEND); // ROY-JT-sUSDai
        } else if (_chainId == BASE) {
            _row(0xB3201cDe011873f604Bf3f9bE6bf3570ecc29B23, day, false, Action.WITHDRAW); // sr-hBTC
            _row(0x44788F312Fb7d16E24D5354b269e5c7F30D53D83, day, false, Action.WITHDRAW); // jr-hBTC
            _row(0xeEEd721C62e8b2d2d5AdA18FE82014C6c08D18A5, dawn, true, Action.WITHDRAW); // ROY-JT-sUSN
        } else {
            revert NoUpdatesForChain(_chainId);
        }
    }

    function _row(address _tranche, address _entryPoint, bool _accrued, Action _action) internal {
        _rows.push(Row(_tranche, _entryPoint, _accrued, _action));
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // PROCESSING
    // ═══════════════════════════════════════════════════════════════════════════

    /// @dev Everything decided for a chain, kept in memory: the script's storage is rolled back by state snapshots
    struct Plan {
        uint256[] amounts;
        bool[] skipped;
        uint256 srRoyUsdc;
        uint256 royWstEth;
        SafeTransaction[] feeSafeTxs;
        SafeTransaction[] fndnTxs;
    }

    function run(uint256 _chainId, uint256 _block) external {
        if (_block == 0) vm.createSelectFork(_getRpcUrl(_chainId));
        else vm.createSelectFork(_getRpcUrl(_chainId), _block);
        _loadRows(_chainId);
        console2.log("Chain:", _chainId);

        Plan memory plan = _readAmounts(_chainId);
        _probeWithdrawals(plan);
        plan.feeSafeTxs = _buildBatch(plan, false);
        plan.fndnTxs = _buildBatch(plan, true);

        // The two Safes sign independently, so the batches must work in either order
        uint256 snapshot = vm.snapshotState();
        _replayAndVerify(plan, true);
        vm.revertToState(snapshot);
        _replayAndVerify(plan, false);
        console2.log("  [OK] both batches replayed and verified, in both orders");

        _write(_chainId, plan.feeSafeTxs, "fee_safe", "Protocol fees held by the fee recipient Safe");
        _write(_chainId, plan.fndnTxs, "fndn", "Protocol fees accrued in the entry points");
    }

    function _readAmounts(uint256 _chainId) internal view returns (Plan memory plan) {
        plan.amounts = new uint256[](_rows.length);
        plan.skipped = new bool[](_rows.length);
        for (uint256 i; i < _rows.length; ++i) {
            Row memory r = _rows[i];
            plan.amounts[i] =
                r.accrued ? IRoycoDayEntryPoint(r.entryPoint).getProtocolFeeSharesPendingCollection(r.tranche) : IERC20(r.tranche).balanceOf(FEE_SAFE);
            require(plan.amounts[i] != 0, VerificationFailed("a sheet row is empty on-chain"));
        }
        if (_chainId == MAINNET) {
            plan.srRoyUsdc = IPaymentSplitter(PAYMENT_SPLITTER).releasable(SR_ROY_USDC, FEE_SAFE);
            plan.royWstEth = IPaymentSplitter(PAYMENT_SPLITTER).releasable(ROY_WSTETH, FEE_SAFE);
            require(plan.srRoyUsdc != 0 && plan.royWstEth != 0, VerificationFailed("nothing releasable"));
        }
    }

    /// @dev Skips the red rows whose request reverts today, so one broken market cannot revert the whole batch
    function _probeWithdrawals(Plan memory _plan) internal {
        for (uint256 i; i < _rows.length; ++i) {
            Row memory r = _rows[i];
            if (r.action == Action.WITHDRAW) {
                SafeTransaction[] memory txs = new SafeTransaction[](3);
                uint256 n = r.accrued ? _push(txs, 0, _collect(r.entryPoint, _one(r.tranche), _one(_plan.amounts[i]), FNDN)) : 0;
                n = _pushRequest(txs, n, r, _plan.amounts[i]);
                uint256 snapshot = vm.snapshotState();
                _plan.skipped[i] = !_apply(_trim(txs, n), r.accrued ? FNDN : FEE_SAFE);
                vm.revertToState(snapshot);
            }
            console2.log(
                string.concat(
                    _plan.skipped[i] ? "  SKIPPED  " : r.action == Action.SEND ? "  send     " : "  withdraw ",
                    r.accrued ? "entry point  " : "fee Safe     ",
                    IERC20Metadata(r.tranche).symbol()
                ),
                _plan.amounts[i]
            );
        }
    }

    function _buildBatch(Plan memory _plan, bool _accrued) internal view returns (SafeTransaction[] memory) {
        SafeTransaction[] memory txs = new SafeTransaction[](_rows.length * 2 + 8);
        uint256 n;

        if (_accrued) {
            // One collection per (entry point, recipient)
            n = _pushCollection(txs, n, _plan, DAWN_ENTRY_POINT, Action.SEND, DESTINATION);
            n = _pushCollection(txs, n, _plan, ROYCO_ENTRY_POINT, Action.SEND, DESTINATION);
            n = _pushCollection(txs, n, _plan, DAWN_ENTRY_POINT, Action.WITHDRAW, FNDN);
            n = _pushCollection(txs, n, _plan, ROYCO_ENTRY_POINT, Action.WITHDRAW, FNDN);
        } else if (_plan.srRoyUsdc != 0) {
            n = _push(txs, n, SafeTransaction(PAYMENT_SPLITTER, 0, abi.encodeCall(IPaymentSplitter.release, (SR_ROY_USDC, FEE_SAFE))));
            n = _push(txs, n, SafeTransaction(SR_ROY_USDC, 0, abi.encodeCall(IERC20.transfer, (DESTINATION, _plan.srRoyUsdc))));
            n = _push(txs, n, SafeTransaction(PAYMENT_SPLITTER, 0, abi.encodeCall(IPaymentSplitter.release, (ROY_WSTETH, FEE_SAFE))));
            n = _push(txs, n, SafeTransaction(ROY_WSTETH, 0, abi.encodeCall(IQueuedVault.redeem, (_plan.royWstEth, FEE_SAFE, FEE_SAFE))));
        }

        for (uint256 i; i < _rows.length; ++i) {
            Row memory r = _rows[i];
            if (r.accrued != _accrued || _plan.skipped[i]) continue;
            if (r.action == Action.WITHDRAW) n = _pushRequest(txs, n, r, _plan.amounts[i]);
            else if (!r.accrued) n = _push(txs, n, SafeTransaction(r.tranche, 0, abi.encodeCall(IERC20.transfer, (DESTINATION, _plan.amounts[i]))));
        }
        return _trim(txs, n);
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // VERIFICATION
    // ═══════════════════════════════════════════════════════════════════════════

    function _replayAndVerify(Plan memory _plan, bool _feeSafeFirst) internal {
        uint256[] memory sentBefore = new uint256[](_rows.length);
        for (uint256 i; i < _rows.length; ++i) {
            sentBefore[i] = IERC20(_rows[i].tranche).balanceOf(DESTINATION);
        }
        uint256 srRoyUsdcBefore = _plan.srRoyUsdc == 0 ? 0 : IERC20(SR_ROY_USDC).balanceOf(DESTINATION);
        uint256 royWstEthBefore = _plan.royWstEth == 0 ? 0 : IERC20(ROY_WSTETH).balanceOf(FEE_SAFE);
        uint256 dawnNonce = IRoycoDayEntryPoint(DAWN_ENTRY_POINT).getLastRequestNonce();
        uint256 dayNonce = IRoycoDayEntryPoint(ROYCO_ENTRY_POINT).getLastRequestNonce();

        require(_apply(_feeSafeFirst ? _plan.feeSafeTxs : _plan.fndnTxs, _feeSafeFirst ? FEE_SAFE : FNDN), VerificationFailed("first batch reverts"));
        require(_apply(_feeSafeFirst ? _plan.fndnTxs : _plan.feeSafeTxs, _feeSafeFirst ? FNDN : FEE_SAFE), VerificationFailed("second batch reverts"));

        // The destination received exactly the unmarked rows, and nothing from the red ones
        for (uint256 i; i < _rows.length; ++i) {
            uint256 expected;
            for (uint256 j; j < _rows.length; ++j) {
                if (_rows[j].tranche == _rows[i].tranche && _rows[j].action == Action.SEND) expected += _plan.amounts[j];
            }
            require(IERC20(_rows[i].tranche).balanceOf(DESTINATION) - sentBefore[i] == expected, VerificationFailed("destination received the wrong amount"));
        }
        if (_plan.srRoyUsdc != 0) {
            require(IERC20(SR_ROY_USDC).balanceOf(DESTINATION) - srRoyUsdcBefore == _plan.srRoyUsdc, VerificationFailed("srRoyUSDC not forwarded"));
            // Released then escrowed into the vault's withdrawal queue, so the Safe's balance is back where it started
            require(IERC20(ROY_WSTETH).balanceOf(FEE_SAFE) == royWstEthBefore, VerificationFailed("roywstETH not queued"));
            require(IPaymentSplitter(PAYMENT_SPLITTER).releasable(ROY_WSTETH, FEE_SAFE) == 0, VerificationFailed("roywstETH not released"));
        }

        // Every red row is a registered request paying the fee Safe, walked in the order the batches submit them
        for (uint256 pass; pass < 2; ++pass) {
            bool accrued = _feeSafeFirst ? pass == 1 : pass == 0;
            for (uint256 i; i < _rows.length; ++i) {
                Row memory r = _rows[i];
                if (r.action != Action.WITHDRAW || r.accrued != accrued || _plan.skipped[i]) continue;
                uint256 nonce = r.entryPoint == DAWN_ENTRY_POINT ? ++dawnNonce : ++dayNonce;
                _verifyRequest(r, nonce, _plan.amounts[i]);
            }
        }
    }

    function _verifyRequest(Row memory _r, uint256 _nonce, uint256 _shares) internal view {
        address owner = _r.accrued ? FNDN : FEE_SAFE;
        if (_r.entryPoint == DAWN_ENTRY_POINT) {
            IDawnEntryPoint.RedemptionRequest memory q = IDawnEntryPoint(_r.entryPoint).getRedemptionRequest(owner, _nonce);
            require(
                q.shares == _shares && q.baseRequest.tranche == _r.tranche && q.baseRequest.receiver == FEE_SAFE, VerificationFailed("Dawn request mismatch")
            );
        } else {
            IRoycoDayEntryPoint.RedemptionRequest memory q = IRoycoDayEntryPoint(_r.entryPoint).getRedemptionRequest(owner, _nonce);
            require(
                q.shares == _shares && q.baseRequest.tranche == _r.tranche && q.baseRequest.receiver == FEE_SAFE, VerificationFailed("Day request mismatch")
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // HELPERS
    // ═══════════════════════════════════════════════════════════════════════════

    function _pushCollection(
        SafeTransaction[] memory _txs,
        uint256 _n,
        Plan memory _plan,
        address _entryPoint,
        Action _action,
        address _recipient
    )
        internal
        view
        returns (uint256)
    {
        address[] memory tranches = new address[](_rows.length);
        uint256[] memory shares = new uint256[](_rows.length);
        uint256 count;
        for (uint256 i; i < _rows.length; ++i) {
            Row memory r = _rows[i];
            if (!r.accrued || r.entryPoint != _entryPoint || r.action != _action || _plan.skipped[i]) continue;
            tranches[count] = r.tranche;
            shares[count++] = _plan.amounts[i];
        }
        if (count == 0) return _n;
        assembly ("memory-safe") {
            mstore(tranches, count)
            mstore(shares, count)
        }
        return _push(_txs, _n, _collect(_entryPoint, tranches, shares, _recipient));
    }

    /// @dev Both entry points share the `collectProtocolFees` signature
    function _collect(address _entryPoint, address[] memory _tranches, uint256[] memory _shares, address _to) internal pure returns (SafeTransaction memory) {
        return SafeTransaction(_entryPoint, 0, abi.encodeCall(IRoycoDayEntryPoint.collectProtocolFees, (_tranches, _shares, _to)));
    }

    function _pushRequest(SafeTransaction[] memory _txs, uint256 _n, Row memory _r, uint256 _shares) internal pure returns (uint256) {
        _n = _push(_txs, _n, SafeTransaction(_r.tranche, 0, abi.encodeCall(IERC20.approve, (_r.entryPoint, _shares))));
        bytes memory data = _r.entryPoint == DAWN_ENTRY_POINT
            ? abi.encodeCall(IDawnEntryPoint.requestRedemption, (_r.tranche, _shares, FEE_SAFE, 0))
            : abi.encodeCall(IRoycoDayEntryPoint.requestRedemption, (_r.tranche, _shares, FEE_SAFE, 0, IRoycoDayEntryPoint.RedemptionMode.INKIND));
        return _push(_txs, _n, SafeTransaction(_r.entryPoint, 0, data));
    }

    function _push(SafeTransaction[] memory _txs, uint256 _n, SafeTransaction memory _tx) internal pure returns (uint256) {
        _txs[_n] = _tx;
        return _n + 1;
    }

    function _trim(SafeTransaction[] memory _txs, uint256 _n) internal pure returns (SafeTransaction[] memory) {
        assembly ("memory-safe") {
            mstore(_txs, _n)
        }
        return _txs;
    }

    function _one(address _a) internal pure returns (address[] memory a) {
        a = new address[](1);
        a[0] = _a;
    }

    function _one(uint256 _v) internal pure returns (uint256[] memory a) {
        a = new uint256[](1);
        a[0] = _v;
    }

    function _apply(SafeTransaction[] memory _txs, address _safe) internal returns (bool) {
        for (uint256 i; i < _txs.length; ++i) {
            vm.prank(_safe);
            (bool ok, bytes memory ret) = _txs[i].to.call(_txs[i].data);
            if (!ok) {
                console2.log("  reverted: transaction", i, _txs[i].to);
                console2.logBytes(ret);
                return false;
            }
        }
        return true;
    }

    function _write(uint256 _chainId, SafeTransaction[] memory _txs, string memory _signer, string memory _description) internal {
        if (_txs.length == 0) return;
        vm.createDir(string.concat(UPDATE_OUTPUT_DIRECTORY, "fees"), true);
        string memory file = string.concat("fees/", vm.toString(_chainId), "_distribute_", _signer);
        _writeUpdateSafeTransactionJson(_txs, file, "Royco protocol fee distribution", _description);
        console2.log(string.concat("  wrote ", file, ".json, transactions:"), _txs.length);
    }

    /// @inheritdoc ParameterUpdateBase
    function _verify(UpdateParams memory) internal pure override {
        revert VerificationFailed("unused");
    }
}
