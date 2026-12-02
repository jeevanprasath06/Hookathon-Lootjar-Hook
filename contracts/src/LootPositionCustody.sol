// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";
import { Actions } from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import { ERC20 } from "solmate/src/tokens/ERC20.sol";
import { SafeTransferLib } from "solmate/src/utils/SafeTransferLib.sol";
import { LpPityLedger } from "./LpPityLedger.sol";
import { LpPityValuator } from "./LpPityValuator.sol";

interface IPositionManagerPermit2 {
    /// @notice Returns the Permit2 contract used by PositionManager.
    function permit2() external view returns (address);
}

interface ICustodyHookOwner {
    /// @notice Returns the owner authorized to configure this custody path.
    function owner() external view returns (address);
}

/// @title LootPositionCustody
/// @notice Holds non-transferable user positions through Uniswap's PositionManager.
/// @dev Only fixed PositionManager operations are exposed. A failed ledger call disables bonuses instead of blocking withdrawals. Governance can
///      replace the failed ledger; existing liquidity is lazily tracked without retroactive credit.
contract LootPositionCustody {
    using SafeTransferLib for ERC20;

    error Unauthorized();
    error InvalidPool();
    error InvalidAmount();
    error Reentrancy();
    error IncorrectManager();
    error InvalidConfiguration();

    struct Position {
        address owner;
        PoolKey key;
        int24 tickLower;
        int24 tickUpper;
    }

    IPositionManager public immutable positionManager;
    IAllowanceTransfer public immutable permit2;
    address public immutable hook;
    LpPityLedger public ledger;
    LpPityValuator public valuator;
    bool public accountingDisabled;
    mapping(address => bool) public usedLedger;
    bool public recoveryMode;
    mapping(uint256 => Position) private _positions;
    uint256 private _unlocked = 1;

    event PositionOpened(uint256 indexed tokenId, address indexed owner, bytes32 indexed poolId);
    event PositionIncreased(uint256 indexed tokenId, uint128 liquidity);
    event PositionDecreased(uint256 indexed tokenId, uint128 liquidity);
    event PositionClosed(uint256 indexed tokenId);
    event AccountingConfigured(address indexed ledger, address indexed valuator);
    event AccountingDisabled();
    event AccountingRecovered(address indexed oldLedger, address indexed newLedger);

    /// @dev Prevents reentrant calls across custody mint, increase, decrease, and burn flows.
    modifier nonReentrant() {
        if (_unlocked != 1) revert Reentrancy();
        _unlocked = 2;
        _;
        _unlocked = 1;
    }

    /// @notice Binds custody to a PositionManager, Permit2 and hook.
    constructor(IPoolManager manager_, IPositionManager positionManager_, IAllowanceTransfer permit2_, address hook_) {
        /*
         * Verify non-zero dependencies and enforce that `positionManager_` settles into the exact
         * same `PoolManager` and `Permit2` expected by this custody deployment.
         */
        if (
            address(manager_) == address(0) || address(positionManager_) == address(0)
                || address(permit2_) == address(0) || hook_ == address(0)
        ) revert IncorrectManager();
        if (
            address(positionManager_.poolManager()) != address(manager_)
                || IPositionManagerPermit2(address(positionManager_)).permit2() != address(permit2_)
        ) revert IncorrectManager();
        positionManager = positionManager_;
        permit2 = permit2_;
        hook = hook_;
    }

    /// @notice Reads a recorded custody position.
    function position(uint256 tokenId) external view returns (Position memory) {
        return _positions[tokenId];
    }

    /// @notice Binds the accounting components once, before positions are opened.
    function configure(LpPityLedger ledger_, LpPityValuator valuator_) external {
        /*
         * Bind the ledger and valuator once to the same governance, custody, hook, and
         * PoolManager. A mismatched component could miscredit points or price the wrong pool.
         */
        address governance = ICustodyHookOwner(hook).owner();
        if (msg.sender != governance) revert Unauthorized();
        if (address(ledger) != address(0) || address(ledger_) == address(0) || address(valuator_) == address(0)) {
            revert InvalidConfiguration();
        }
        if (
            ledger_.owner() != governance || ledger_.custody() != address(this) || address(valuator_.hook()) != hook
                || address(valuator_.manager()) != address(positionManager.poolManager())
        ) revert InvalidConfiguration();
        ledger = ledger_;
        usedLedger[address(ledger_)] = true;
        valuator = valuator_;
        emit AccountingConfigured(address(ledger_), address(valuator_));
    }

    /// @notice Restores accounting with a previously unused ledger bound to this custody.
    /// @dev Prior credits are not migrated: withdrawals while disabled may have made them stale.
    /// Existing positions are tracked at their actual liquidity with zero credit on next mutation;
    /// only later eligible additions earn credit. Governance must configure rates on the new ledger.
    /// @custom:economic-defense A fresh ledger prevents stale credits surviving unrecorded withdrawals.
    /// @custom:gas-asymmetry Prior liquidity earns no retroactive credit on either L1 or L2.
    function recoverAccounting(LpPityLedger replacement) external nonReentrant {
        /*
         * Recovery uses a previously unused ledger and leaves old points behind. Existing
         * liquidity is bootstrapped without retroactive credit because missed withdrawals could
         * make old records stale.
         */
        address governance = ICustodyHookOwner(hook).owner();
        if (msg.sender != governance) revert Unauthorized();
        if (!accountingDisabled || address(replacement) == address(0) || usedLedger[address(replacement)]) {
            revert InvalidConfiguration();
        }
        if (replacement.owner() != governance || replacement.custody() != address(this)) revert InvalidConfiguration();
        address previous = address(ledger);
        usedLedger[address(replacement)] = true;
        ledger = replacement;
        recoveryMode = true;
        accountingDisabled = false;
        emit AccountingRecovered(previous, address(replacement));
    }

    /// @notice Returns applicable points; failed or disabled accounting yields zero.
    function bonusOf(bytes32 poolId, address user) external view returns (uint256) {
        /*
         * Bound external ledger gas and swallow failures while returning zero so a broken or
         * disabled LP ledger can never cause `LootJarHook` swaps to revert.
         */
        if (accountingDisabled || address(ledger) == address(0)) return 0;
        try ledger.bonusOf{ gas: 30_000 }(poolId, user) returns (uint256 bonus) {
            return bonus;
        } catch {
            return 0;
        }
    }

    /// @notice Creates a position owned by this contract on behalf of the caller.
    /// @custom:economic-defense The underlying hook enforces its configured liquidity lock.
    /// @custom:gas-asymmetry The lock remains effective on low-cost chains.
    function openPosition(
        PoolKey calldata key,
        int24 lower,
        int24 upper,
        uint128 liquidity,
        uint128 amount0Max,
        uint128 amount1Max,
        uint256 deadline
    ) external nonReentrant returns (uint256 tokenId) {
        /*
         * Validate that the target pool carries our bound hook, non-native ERC20 legs, nonzero
         * liquidity, and a configured ledger before pulling user collateral.
         */
        if (
            address(key.hooks) != hook || Currency.unwrap(key.currency0) == address(0)
                || Currency.unwrap(key.currency1) == address(0)
        ) revert InvalidPool();
        if (liquidity == 0) revert InvalidAmount();
        if (address(ledger) == address(0)) revert InvalidConfiguration();

        /*
         * Mint the PositionManager NFT directly to `address(this)` so users cannot transfer it
         * out-of-band, then record logical ownership and pity credit for `msg.sender`.
         */
        bytes memory action =
            abi.encode(key, lower, upper, uint256(liquidity), amount0Max, amount1Max, address(this), bytes(""));
        uint128 valueUsdc;
        (tokenId, valueUsdc) =
            _add(key, uint8(Actions.MINT_POSITION), action, amount0Max, amount1Max, deadline, lower, upper, liquidity);
        _positions[tokenId] = Position(msg.sender, key, lower, upper);
        _recordAdd(tokenId, keccak256(abi.encode(key)), msg.sender, liquidity, valueUsdc);
        emit PositionOpened(tokenId, msg.sender, keccak256(abi.encode(key)));
    }

    /// @notice Adds liquidity to the caller's recorded position.
    /// @custom:economic-defense Each addition refreshes the hook's position lock.
    /// @custom:gas-asymmetry The lock is enforced on L1 and L2.
    function increase(uint256 tokenId, uint128 liquidity, uint128 amount0Max, uint128 amount1Max, uint256 deadline)
        external
        nonReentrant
    {
        /*
         * A top-up passes through the hook lock again and records only the new eligible liquidity.
         * The existing position keeps ownership while its withdrawal timer refreshes.
         */
        Position storage p = _owned(tokenId);
        if (liquidity == 0) revert InvalidAmount();
        (, uint128 valueUsdc) = _add(
            p.key,
            uint8(Actions.INCREASE_LIQUIDITY),
            abi.encode(tokenId, uint256(liquidity), amount0Max, amount1Max, bytes("")),
            amount0Max,
            amount1Max,
            deadline,
            p.tickLower,
            p.tickUpper,
            liquidity
        );
        _recordAdd(tokenId, keccak256(abi.encode(p.key)), msg.sender, liquidity, valueUsdc);
        emit PositionIncreased(tokenId, liquidity);
    }

    /// @notice Removes liquidity or collects fees when `liquidity` is zero.
    /// @custom:economic-defense The hook rejects withdrawals inside its configured lock.
    /// @custom:gas-asymmetry The lock does not depend on gas prices.
    function decrease(uint256 tokenId, uint128 liquidity, uint128 amount0Min, uint128 amount1Min, uint256 deadline)
        external
        nonReentrant
    {
        /*
         * A zero-liquidity call can collect fees without reducing pity credit. Real principal
         * removal debits the ledger before the PositionManager action, with both changes reverting
         * together on failure.
         */
        Position storage p = _owned(tokenId);
        // Zero liquidity acts as a fee-collection-only call, so only record removal when principal shrinks.
        if (liquidity != 0) _recordRemove(tokenId, liquidity);
        _remove(
            p.key,
            uint8(Actions.DECREASE_LIQUIDITY),
            abi.encode(tokenId, uint256(liquidity), amount0Min, amount1Min, bytes("")),
            msg.sender,
            deadline
        );
        emit PositionDecreased(tokenId, liquidity);
    }

    /// @notice Burns the position and returns its principal and fees to its owner.
    /// @custom:economic-defense The hook's liquidity lock applies to a full withdrawal.
    /// @custom:gas-asymmetry The lock does not depend on gas prices.
    function close(uint256 tokenId, uint128 amount0Min, uint128 amount1Min, uint256 deadline) external nonReentrant {
        /*
         * Burn the custody NFT and return all principal and fees to the owner. The corresponding
         * LP credit must be removed with the position so no stale points remain.
         */
        Position memory p = _owned(tokenId);
        uint128 liquidity = positionManager.getPositionLiquidity(tokenId);
        if (liquidity != 0) _recordRemove(tokenId, liquidity);
        delete _positions[tokenId];
        _remove(
            p.key,
            uint8(Actions.BURN_POSITION),
            abi.encode(tokenId, amount0Min, amount1Min, bytes("")),
            msg.sender,
            deadline
        );
        emit PositionClosed(tokenId);
    }

    /// @dev Returns the stored `Position` for `tokenId`, reverting if `msg.sender` is not the owner.
    function _owned(uint256 tokenId) private view returns (Position storage p) {
        p = _positions[tokenId];
        if (p.owner != msg.sender) revert Unauthorized();
    }

    /// @dev Pulls max token amounts from the caller, approves Permit2/PositionManager, quotes the
    ///      USDC value for LP pity accounting, executes `modifyLiquidities`, and refunds any
    ///      unused token balances back to `msg.sender`.
    function _add(
        PoolKey memory key,
        uint8 op,
        bytes memory action,
        uint128 max0,
        uint128 max1,
        uint256 deadline,
        int24 lower,
        int24 upper,
        uint128 liquidity
    ) private returns (uint256 mintedId, uint128 valueUsdc) {
        /*
         * Snapshot pre-call balances before pulling user maxima and granting Permit2 approvals so
         * only unspent funds from this operation are refunded at the end.
         */
        ERC20 token0 = ERC20(Currency.unwrap(key.currency0));
        ERC20 token1 = ERC20(Currency.unwrap(key.currency1));
        uint256 balance0 = token0.balanceOf(address(this));
        uint256 balance1 = token1.balanceOf(address(this));
        if (max0 != 0) token0.safeTransferFrom(msg.sender, address(this), max0);
        if (max1 != 0) token1.safeTransferFrom(msg.sender, address(this), max1);
        _approve(token0, max0);
        _approve(token1, max1);
        bytes[] memory data = new bytes[](3);
        data[0] = action;
        data[1] = abi.encode(key.currency0);
        data[2] = abi.encode(key.currency1);

        /*
         * Quote the new liquidity slice on a best-effort bounded call so a valuator failure zeroes
         * only pity credit rather than blocking PositionManager deposits.
         */
        if (!accountingDisabled) {
            try valuator.quote{ gas: 400_000 }(key, lower, upper, liquidity) returns (uint128 value) {
                valueUsdc = value;
            } catch { }
        }

        /*
         * Read `nextTokenId()` immediately before minting, execute `modifyLiquidities` with
         * `CLOSE_CURRENCY` settles, then clear allowances and return any leftover principal.
         */
        if (op == uint8(Actions.MINT_POSITION)) mintedId = positionManager.nextTokenId();
        positionManager.modifyLiquidities(
            abi.encode(abi.encodePacked(op, uint8(Actions.CLOSE_CURRENCY), uint8(Actions.CLOSE_CURRENCY)), data),
            deadline
        );
        _approve(token0, 0);
        _approve(token1, 0);
        uint256 after0 = token0.balanceOf(address(this));
        uint256 after1 = token1.balanceOf(address(this));
        if (after0 > balance0) token0.safeTransfer(msg.sender, after0 - balance0);
        if (after1 > balance1) token1.safeTransfer(msg.sender, after1 - balance1);
    }

    /// @dev Records a liquidity addition in `LpPityLedger`, disabling accounting on failure
    ///      so broken ledger state can never trap user funds.
    function _recordAdd(uint256 id, bytes32 poolId, address user, uint128 liquidity, uint128 valueUsdc) private {
        /*
         * Use the valuator and configured ledger to credit only eligible new liquidity. Failed or
         * disabled accounting must not leave a misleading bonus in the hook.
         */
        if (accountingDisabled) return;
        if (recoveryMode && !_bootstrap(id, poolId, user, positionManager.getPositionLiquidity(id) - liquidity)) {
            return;
        }
        try ledger.recordAdd{ gas: 600_000 }(id, poolId, user, liquidity, valueUsdc) { }
        catch {
            accountingDisabled = true;
            emit AccountingDisabled();
        }
    }

    /// @dev Records a liquidity removal in `LpPityLedger`, disabling accounting on failure
    ///      so broken ledger state can never block LP withdrawals.
    function _recordRemove(uint256 id, uint128 liquidity) private {
        /*
         * Debit proportional credit against the position before principal leaves custody. The
         * ledger tracks the remaining liquidity so repeated removals cannot preserve excess
         * points.
         */
        if (accountingDisabled) return;
        Position storage p = _positions[id];
        if (
            recoveryMode
                && !_bootstrap(id, keccak256(abi.encode(p.key)), p.owner, positionManager.getPositionLiquidity(id))
        ) return;
        try ledger.recordRemove{ gas: 600_000 }(id, liquidity) { }
        catch {
            accountingDisabled = true;
            emit AccountingDisabled();
        }
    }

    /// @dev First touch after recovery records pre-existing liquidity at zero value.
    /// @custom:economic-defense The actual liquidity baseline prevents inflated proportional credit.
    /// @custom:gas-asymmetry Baseline liquidity receives zero credit regardless of transaction cost.
    function _bootstrap(uint256 id, bytes32 poolId, address user, uint128 existingLiquidity) private returns (bool) {
        /*
         * During recovery, register the position at its real current liquidity with zero
         * historical credit. Only later additions should earn points under the replacement ledger.
         */
        if (existingLiquidity == 0) return true;
        try ledger.positions{ gas: 50_000 }(id) returns (address recordedOwner, bytes32, uint128, uint64, uint256) {
            if (recordedOwner != address(0)) return true;
        } catch {
            accountingDisabled = true;
            emit AccountingDisabled();
            return false;
        }
        try ledger.recordAdd{ gas: 600_000 }(id, poolId, user, existingLiquidity, 0) {
            return true;
        } catch {
            accountingDisabled = true;
            emit AccountingDisabled();
            return false;
        }
    }

    /// @dev Sets both the ERC20 allowance to Permit2 and Permit2's allowance to PositionManager.
    ///      Resets ERC20 allowance to zero first for tokens like USDT that reject non-zero-to-non-zero updates.
    function _approve(ERC20 token, uint128 amount) private {
        /*
         * Reset ERC20 allowance to zero before setting `amount` for USDT-style tokens, then mirror
         * the exact spend limit into Permit2 with the current timestamp expiration.
         */
        token.safeApprove(address(permit2), 0);
        if (amount != 0) token.safeApprove(address(permit2), amount);
        permit2.approve(address(token), address(positionManager), uint160(amount), uint48(block.timestamp));
    }

    /// @dev Executes a decrease-liquidity or burn action on `PositionManager` and takes both tokens to `recipient`.
    function _remove(PoolKey memory key, uint8 op, bytes memory action, address recipient, uint256 deadline) private {
        /*
         * Bundle the removal or burn action with `TAKE_PAIR` so PositionManager settles withdrawn
         * principal and accrued fees directly to the logical owner without idling in custody.
         */
        bytes[] memory data = new bytes[](2);
        data[0] = action;
        data[1] = abi.encode(key.currency0, key.currency1, recipient);
        positionManager.modifyLiquidities(abi.encode(abi.encodePacked(op, uint8(Actions.TAKE_PAIR)), data), deadline);
    }
}
