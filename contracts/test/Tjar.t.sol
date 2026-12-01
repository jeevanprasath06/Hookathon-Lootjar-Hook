// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { ITokenJar } from "../src/interfaces/ITokenJar.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";
import { ExchangeReleaser } from "../src/tjar/ExchangeReleaser.sol";

/// @title TjarTest
/// @notice Verifies 70/30 USDC accounting, direct `take` settlement and LP-reserve donations.
contract TjarTest is LootJarTestBase {
    function test_SyncUsdcSplits70_30() public {
        _mintUsdc(address(hook), 500_000_000);
        hook.syncUsdc();

        assertEq(hook.lootVaultUsdc(), 350_000_000, "vault share");
        assertEq(hook.curatedLpReserveUsdc(), 150_000_000, "LP share");
        assertEq(hook.totalUsdcReceived(), 500_000_000, "total received");

        // A second sync with no new inflow must not double-count.
        hook.syncUsdc();
        assertEq(hook.lootVaultUsdc(), 350_000_000);
        assertEq(hook.curatedLpReserveUsdc(), 150_000_000);
        assertEq(hook.totalUsdcReceived(), 500_000_000);
    }

    /// @notice Surcharge settlement uses `poolManager.take` inside the existing unlock, never a nested unlock.
    function test_SurchargeSweepDoesNotNestedUnlock() public {
        uint256 jarBefore = usdcToken.balanceOf(address(jar));
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        uint256 jarAfter = usdcToken.balanceOf(address(jar));

        assertGt(jarAfter, jarBefore, "jar did not receive the surcharge");
    }

    function test_DonateLpReserveCompoundsToLps() public {
        _mintUsdc(address(hook), 500_000_000);
        hook.syncUsdc();

        uint256 hookBalanceBefore = usdcToken.balanceOf(address(hook));
        hook.donateLpReserve(key, 100_000_000);

        assertEq(hook.curatedLpReserveUsdc(), 50_000_000, "reserve not decremented");
        assertEq(hook.totalUsdcDonated(), 100_000_000, "donated not tracked");
        assertEq(usdcToken.balanceOf(address(hook)), hookBalanceBefore - 100_000_000);
    }

    /// @notice Full TJAR loop: surcharge accumulates in the jar, a searcher posts 500 USDC to the hook,
    ///         the jar is swept, and `syncUsdc` applies the 70/30 split.
    function test_ExchangeReleaserSweepsJarAndFundsVault() public {
        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500_000_000);
        jar.setReleaser(address(releaser));

        // Generate a USDC surcharge in the jar.
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        uint256 jarSweepable = usdcToken.balanceOf(address(jar));
        assertGt(jarSweepable, 0, "jar did not accumulate USDC");

        _mintUsdc(address(this), 500_000_000);
        usdcToken.approve(address(releaser), 500_000_000);

        Currency[] memory assets = new Currency[](1);
        assets[0] = usdc;

        uint256 hookBalanceBefore = usdcToken.balanceOf(address(hook));
        releaser.release(0, assets, address(this), 0);

        assertEq(usdcToken.balanceOf(address(jar)), 0, "jar was not swept");
        assertEq(usdcToken.balanceOf(address(hook)), hookBalanceBefore + 500_000_000 + jarSweepable, "resource not delivered");

        uint256 incoming = 500_000_000 + jarSweepable;
        assertEq(hook.lootVaultUsdc(), incoming * 7 / 10, "vault share");
        assertEq(hook.curatedLpReserveUsdc(), incoming - incoming * 7 / 10, "LP share");
    }

    /// @notice TokenJar ownership, releaser rotation, renouncement and release access control.
    function test_TokenJarOwnershipAndReleaseGuards() public {
        Currency[] memory assets = new Currency[](1);
        assets[0] = usdc;

        vm.prank(attacker);
        vm.expectRevert(TokenJar.OnlyOwner.selector);
        jar.setReleaser(attacker);

        vm.expectRevert(TokenJar.OwnerCannotBeReleaser.selector);
        jar.setReleaser(address(this));

        vm.prank(attacker);
        vm.expectRevert(TokenJar.OnlyReleaser.selector);
        jar.release(assets, attacker);

        vm.expectRevert(TokenJar.ZeroOwner.selector);
        jar.transferOwnership(address(0));

        jar.transferOwnership(attacker);
        assertEq(jar.owner(), attacker);

        vm.expectRevert(TokenJar.OnlyOwner.selector);
        jar.setReleaser(address(this));

        vm.prank(attacker);
        jar.setReleaser(address(0xBEEF));
        assertEq(jar.releaser(), address(0xBEEF));
        assertTrue(jar.releaserLocked());

        vm.prank(attacker);
        vm.expectRevert(TokenJar.ReleaserLocked.selector);
        jar.setReleaser(address(0xCAFE));

        vm.prank(attacker);
        jar.renounceOwnership();
        assertEq(jar.owner(), address(0));

        vm.expectRevert(TokenJar.OnlyOwner.selector);
        jar.setReleaser(address(this));
    }

    /// @notice ExchangeReleaser constructor validation and nonce replay protection.
    function test_ExchangeReleaserGuards() public {
        vm.expectRevert(ExchangeReleaser.ZeroAddress.selector);
        new ExchangeReleaser(ITokenJar(address(0)), usdc, address(hook), 1);

        vm.expectRevert(ExchangeReleaser.ZeroAddress.selector);
        new ExchangeReleaser(ITokenJar(address(jar)), Currency.wrap(address(0)), address(hook), 1);

        vm.expectRevert(ExchangeReleaser.ZeroAddress.selector);
        new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(0), 1);

        vm.expectRevert(ExchangeReleaser.ZeroThreshold.selector);
        new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 0);

        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500_000_000);
        jar.setReleaser(address(releaser));

        Currency[] memory assets = new Currency[](1);
        assets[0] = usdc;
        vm.expectRevert(ExchangeReleaser.InvalidNonce.selector);
        releaser.release(7, assets, address(this), 0);
    }

    /// @notice Repeated credits and claims never break the vault accounting identity.
    function test_VaultAccountingInvariant() public {
        _mintUsdc(address(hook), 1_000_000_000);
        hook.syncUsdc();

        for (uint256 i = 0; i < 10; ++i) {
            vm.roll(vm.getBlockNumber() + 1);
            uint256 commitmentId = hook.nextCommitmentId();
            _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
            vm.roll(vm.getBlockNumber() + 1);
            hook.claimRoll(commitmentId);
        }

        uint256 accounted = hook.lootVaultUsdc() + hook.curatedLpReserveUsdc() + hook.reservedForClaims();
        assertLe(accounted, hook.totalUsdcReceived(), "accounted exceeds received");
        assertEq(hook.totalUsdcReceived(), 1_000_000_000, "unexpected inflow");
        assertEq(
            usdcToken.balanceOf(address(hook)),
            hook.lootVaultUsdc() + hook.curatedLpReserveUsdc() + hook.reservedForClaims(),
            "balance/accounting mismatch"
        );
    }

    /// @notice End-to-end commit-claim crediting and user withdrawal.
    function test_GachaPayoutCreditsAndClaims() public {
        // Pre-fund the LootVault through the permissionless sync path.
        _mintUsdc(address(hook), 10_000_000_000);
        hook.syncUsdc();

        for (uint256 i = 0; i < 40; ++i) {
            vm.roll(vm.getBlockNumber() + 1);
            vm.warp(vm.getBlockTimestamp() + 1);

            uint256 commitmentId = hook.nextCommitmentId();
            _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
            assertEq(hook.nextCommitmentId(), commitmentId + 1, "roll not committed");

            vm.roll(vm.getBlockNumber() + 1);
            hook.claimRoll(commitmentId);

            if (hook.claimableUsdc(trader) > 0) break;
        }

        uint256 claimable = hook.claimableUsdc(trader);
        assertGt(claimable, 0, "no winning roll in 40 attempts");

        uint256 balanceBefore = usdcToken.balanceOf(trader);
        vm.prank(trader);
        hook.claimUsdc();

        assertEq(usdcToken.balanceOf(trader), balanceBefore + claimable);
        assertEq(hook.claimableUsdc(trader), 0);
        assertEq(hook.totalUsdcPaidOut(), claimable);
    }
}
