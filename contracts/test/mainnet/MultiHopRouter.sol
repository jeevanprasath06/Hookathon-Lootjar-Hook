// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { CurrencySettler } from "@uniswap/v4-core/test/utils/CurrencySettler.sol";

/// @title MultiHopRouter
/// @notice Minimal atomic two-hop exact-input router for fork tests.
/// @dev Both swaps execute inside one `PoolManager.unlock`, so the intermediate token never
///      leaves the manager. This is the shape used by production v4 routers for multi-hop paths.
contract MultiHopRouter {
    using CurrencySettler for Currency;

    IPoolManager public immutable manager;

    struct TwoHopParams {
        PoolKey key0;
        SwapParams params0;
        bytes hookData0;
        PoolKey key1;
        uint160 sqrtPriceLimit1;
        bytes hookData1;
        Currency intermediate;
        address payer;
        address recipient;
    }

    error NotPoolManager();
    error NotExactInput();
    error NoIntermediateOutput();

    constructor(IPoolManager _manager) {
        manager = _manager;
    }

    /// @notice Executes hop 0, then uses the exact intermediate output as hop 1's input.
    function swapExactInTwoHops(TwoHopParams calldata p) external returns (BalanceDelta d0, BalanceDelta d1) {
        bytes memory result = manager.unlock(abi.encode(p));
        (d0, d1) = abi.decode(result, (BalanceDelta, BalanceDelta));
    }

    function unlockCallback(bytes calldata rawData) external returns (bytes memory) {
        if (msg.sender != address(manager)) revert NotPoolManager();

        TwoHopParams memory p = abi.decode(rawData, (TwoHopParams));
        if (p.params0.amountSpecified >= 0) revert NotExactInput();

        BalanceDelta d0 = manager.swap(p.key0, p.params0, p.hookData0);
        int128 intermediateDelta = p.intermediate == p.key0.currency0 ? d0.amount0() : d0.amount1();
        if (intermediateDelta <= 0) revert NoIntermediateOutput();
        // intermediateDelta is positive and bounded by int128, so both casts are exact.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 intermediateOut = uint256(uint128(intermediateDelta));

        bool zeroForOne1 = p.intermediate == p.key1.currency0;
        BalanceDelta d1 = manager.swap(
            p.key1,
            SwapParams({
                zeroForOne: zeroForOne1,
                // intermediateOut fits in int256 because it came from a positive int128.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(intermediateOut),
                sqrtPriceLimitX96: p.sqrtPriceLimit1
            }),
            p.hookData1
        );

        // Net the four currency legs. The intermediate token must net to exactly zero.
        Currency[4] memory currencies = [p.key0.currency0, p.key0.currency1, p.key1.currency0, p.key1.currency1];
        int256[4] memory amounts;
        _add(currencies, amounts, p.key0.currency0, d0.amount0());
        _add(currencies, amounts, p.key0.currency1, d0.amount1());
        _add(currencies, amounts, p.key1.currency0, d1.amount0());
        _add(currencies, amounts, p.key1.currency1, d1.amount1());

        for (uint256 i = 0; i < 4; ++i) {
            if (amounts[i] < 0) {
                currencies[i].settle(manager, p.payer, uint256(-amounts[i]), false);
            } else if (amounts[i] > 0) {
                currencies[i].take(manager, p.recipient, uint256(amounts[i]), false);
            }
        }

        return abi.encode(d0, d1);
    }

    function _add(Currency[4] memory currencies, int256[4] memory amounts, Currency currency, int128 delta)
        private
        pure
    {
        for (uint256 i = 0; i < 4; ++i) {
            if (currencies[i] == currency) {
                amounts[i] += delta;
                return;
            }
        }
    }
}
