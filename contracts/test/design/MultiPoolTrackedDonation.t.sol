// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LootJarTestBase} from "../LootJarTestBase.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {ITokenJar} from "../../src/interfaces/ITokenJar.sol";
import {ExchangeReleaser} from "../../src/tjar/ExchangeReleaser.sol";
import {SurchargeAccounting} from "../../src/tjar/SurchargeAccounting.sol";

contract MultiPoolTrackedDonationTest is LootJarTestBase {
    using PoolIdLibrary for PoolKey;

    function test_TwoPoolsShareAReleaseWithoutReusingContributions() public {
        PoolKey memory first = key;
        PoolId firstId = poolId;
        PoolKey memory second = PoolKey({
            currency0: first.currency0,
            currency1: first.currency1,
            fee: first.fee,
            tickSpacing: 120,
            hooks: first.hooks
        });
        hook.authorizePool(second, curator, 0, 1);
        manager.initialize(second, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(second, ModifyLiquidityParams({
            tickLower: -600, tickUpper: 600, liquidityDelta: BASE_LIQUIDITY, salt: bytes32(0)
        }), "");
        PoolId secondId = second.toId();
        SurchargeAccounting accounting = hook.surchargeAccounting();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        key = second;
        poolId = secondId;
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        assertGt(accounting.contribution(address(usdcToken), 0, PoolId.unwrap(firstId)), 0);
        assertGt(accounting.contribution(address(usdcToken), 0, PoolId.unwrap(secondId)), 0);

        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500e6);
        jar.setReleaser(address(releaser));
        _mintUsdc(address(this), 500e6);
        usdcToken.approve(address(releaser), 500e6);
        Currency[] memory noAssets = new Currency[](0);
        releaser.release(0, noAssets, address(this), 500e6);
        uint256 budget = accounting.saleBudget(1);
        assertGt(budget, 125e6);
        address[] memory tokens = new address[](1);
        tokens[0] = address(usdcToken);
        hook.donateTrackedLpReserve(first, 50e6, 1, tokens);
        assertEq(accounting.contribution(address(usdcToken), 0, PoolId.unwrap(firstId)), 0);
        assertGt(accounting.contribution(address(usdcToken), 0, PoolId.unwrap(secondId)), 0);
        assertEq(accounting.saleBudget(1), budget - 50e6);
        hook.donateTrackedLpReserve(second, 75e6, 1, tokens);
        assertEq(accounting.contribution(address(usdcToken), 0, PoolId.unwrap(secondId)), 0);
        assertEq(accounting.outstandingBudget(), 0);
        assertEq(hook.curatedLpReserveUsdc(), budget - 125e6);
    }
}
