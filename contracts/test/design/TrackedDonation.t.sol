// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LootJarTestBase} from "../LootJarTestBase.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ITokenJar} from "../../src/interfaces/ITokenJar.sol";
import {ExchangeReleaser} from "../../src/tjar/ExchangeReleaser.sol";
import {SurchargeAccounting} from "../../src/tjar/SurchargeAccounting.sol";
import {ILootJarHook} from "../../src/interfaces/ILootJarHook.sol";

contract TrackedDonationTest is LootJarTestBase {
    function test_SwapReleaseAndDonateKeepsNewContributionsSeparate() public {
        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500e6);
        jar.setReleaser(address(releaser));
        SurchargeAccounting accounting = hook.surchargeAccounting();
        bytes32 pool = PoolId.unwrap(poolId);

        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        _swapUsdcForWeth(trader, 100e6, _userData(trader));
        uint256 usdcContribution = accounting.contribution(address(usdcToken), 0, pool);
        uint256 wethContribution = accounting.contribution(address(wethToken), 0, pool);
        assertGt(usdcContribution, 0);
        assertGt(wethContribution, 0);
        assertEq(usdcToken.balanceOf(address(jar)), usdcContribution);
        assertEq(wethToken.balanceOf(address(jar)), wethContribution);

        _mintUsdc(address(this), 500e6);
        usdcToken.approve(address(releaser), 500e6);
        Currency[] memory assets = new Currency[](1);
        assets[0] = weth;
        releaser.release(0, assets, address(this), 500e6);
        assertEq(accounting.generation(address(usdcToken)), 1);
        assertEq(accounting.generation(address(wethToken)), 1);
        uint256 budget = accounting.saleBudget(1);
        assertGt(budget, 150e6);
        assertEq(accounting.outstandingBudget(), budget);
        assertEq(hook.curatedLpReserveUsdc(), budget);

        vm.expectRevert(ILootJarHook.TreasuryInsolvent.selector);
        hook.donateLpReserve(key, 1);

        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        uint256 nextUsdc = accounting.contribution(address(usdcToken), 1, pool);
        assertGt(nextUsdc, 0);
        address[] memory tokens = new address[](2);
        tokens[0] = address(usdcToken);
        tokens[1] = address(wethToken);
        hook.donateTrackedLpReserve(key, 100e6, 1, tokens);
        assertEq(accounting.contribution(address(usdcToken), 0, pool), 0);
        assertEq(accounting.contribution(address(wethToken), 0, pool), 0);
        assertEq(accounting.contribution(address(usdcToken), 1, pool), nextUsdc);
        assertEq(accounting.outstandingBudget(), 0);
        assertEq(hook.curatedLpReserveUsdc(), budget - 100e6);
        assertEq(hook.totalUsdcDonated(), 100e6);

        vm.expectRevert();
        hook.donateTrackedLpReserve(key, 1, 1, tokens);
    }
}

contract TrackedDonationRollbackTest is LootJarTestBase {
    function test_FailedPoolDonationRestoresBudgetAndContribution() public {
        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500e6);
        jar.setReleaser(address(releaser));
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        SurchargeAccounting accounting = hook.surchargeAccounting();
        bytes32 pool = PoolId.unwrap(poolId);
        uint256 recorded = accounting.contribution(address(usdcToken), 0, pool);
        assertGt(recorded, 0);
        _mintUsdc(address(this), 500e6);
        usdcToken.approve(address(releaser), 500e6);
        Currency[] memory assets = new Currency[](0);
        releaser.release(0, assets, address(this), 500e6);
        uint256 budget = accounting.saleBudget(1);
        address[] memory tokens = new address[](1);
        tokens[0] = address(usdcToken);
        vm.mockCallRevert(address(manager), bytes4(keccak256("unlock(bytes)")), bytes("donation failed"));
        vm.expectRevert(bytes("donation failed"));
        hook.donateTrackedLpReserve(key, 100e6, 1, tokens);
        assertEq(accounting.contribution(address(usdcToken), 0, pool), recorded);
        assertEq(accounting.saleBudget(1), budget);
        assertEq(accounting.outstandingBudget(), budget);
        assertEq(hook.totalUsdcDonated(), 0);
    }
}

contract TrackedReleaseRollbackTest is LootJarTestBase {
    function test_FailedAccountingRollsBackRelease() public {
        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500e6);
        jar.setReleaser(address(releaser));
        _mintUsdc(address(jar), 20e6);
        _mintUsdc(address(this), 500e6);
        usdcToken.approve(address(releaser), 500e6);
        SurchargeAccounting accounting = hook.surchargeAccounting();
        uint256 buyerBefore = usdcToken.balanceOf(address(this));
        vm.mockCallRevert(address(accounting), SurchargeAccounting.beginSale.selector, bytes("accounting failed"));
        vm.expectRevert(bytes("accounting failed"));
        Currency[] memory assets = new Currency[](0);
        releaser.release(0, assets, address(this), 500e6);
        assertEq(releaser.nonce(), 0);
        assertEq(usdcToken.balanceOf(address(this)), buyerBefore);
        assertEq(usdcToken.balanceOf(address(jar)), 20e6);
        assertEq(usdcToken.balanceOf(address(hook)), 0);
    }
}
