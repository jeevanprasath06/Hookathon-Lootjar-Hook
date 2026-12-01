// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {LootJarTestBase} from "../LootJarTestBase.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ITokenJar} from "../../src/interfaces/ITokenJar.sol";
import {TokenJar} from "../../src/tjar/TokenJar.sol";
import {ExchangeReleaser} from "../../src/tjar/ExchangeReleaser.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";

contract ReleaseAtomicTest is LootJarTestBase {
    function test_ReleaseForwardsJarUsdcAndSyncsAllReceipts() public {
        ExchangeReleaser releaser = new ExchangeReleaser(ITokenJar(address(jar)), usdc, address(hook), 500e6);
        jar.setReleaser(address(releaser));
        _mintUsdc(address(hook), 10e6);
        _mintUsdc(address(jar), 20e6);
        _mintWeth(address(jar), 1e18);
        vm.prank(trader);
        usdcToken.approve(address(releaser), 500e6);
        Currency[] memory assets = new Currency[](2);
        assets[0] = usdc;
        assets[1] = weth;
        uint256 beforeUsdc = usdcToken.balanceOf(trader);
        uint256 beforeWeth = wethToken.balanceOf(trader);
        vm.prank(trader);
        releaser.release(0, assets, trader, 500e6);
        assertEq(usdcToken.balanceOf(trader), beforeUsdc - 500e6);
        assertEq(wethToken.balanceOf(trader), beforeWeth + 1e18);
        assertEq(usdcToken.balanceOf(address(jar)), 0);
        assertEq(hook.totalUsdcReceived(), 530e6);
        assertEq(hook.lootVaultUsdc(), 371e6);
        assertEq(hook.curatedLpReserveUsdc(), 159e6);
    }
}

contract FailingSyncRecipient {
    uint256 public calls;
    function syncUsdc() external {
        calls++;
        require(calls != 3, "sync failed");
    }
}

contract ReleaseAtomicFailureTest is Test {
    function test_FailedFinalSyncRollsBackPaymentAndJarSweep() public {
        MockERC20 resource = new MockERC20("USD", "USD", 6);
        TokenJar jar = new TokenJar(address(this));
        FailingSyncRecipient recipient = new FailingSyncRecipient();
        ExchangeReleaser releaser = new ExchangeReleaser(
            ITokenJar(address(jar)), Currency.wrap(address(resource)), address(recipient), 500e6
        );
        jar.setReleaser(address(releaser));
        resource.mint(address(jar), 20e6);
        resource.mint(address(this), 500e6);
        resource.approve(address(releaser), 500e6);
        Currency[] memory assets = new Currency[](0);
        vm.expectRevert(bytes("sync failed"));
        releaser.release(0, assets, address(this), 500e6);
        assertEq(resource.balanceOf(address(jar)), 20e6);
        assertEq(resource.balanceOf(address(this)), 500e6);
        assertEq(resource.balanceOf(address(recipient)), 0);
        assertEq(releaser.nonce(), 0);
        assertEq(recipient.calls(), 0);
    }
}

/// @dev Simulates a token that transfers USDC into the jar during its own sweep.
contract CallbackDepositToken {
    MockERC20 immutable resource;
    address immutable jar;
    mapping(address => uint256) public balanceOf;

    constructor(MockERC20 _resource, address _jar) {
        resource = _resource;
        jar = _jar;
        balanceOf[_jar] = 1;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        resource.transfer(jar, 1e6);
        return true;
    }
}

contract NoopSyncRecipient {
    function syncUsdc() external pure { }
}

contract ReleaseResourceIsolationTest is Test {
    function test_ResourceDepositedDuringTokenSweepStaysInJar() public {
        MockERC20 resource = new MockERC20("USD", "USD", 6);
        TokenJar jar = new TokenJar(address(this));
        NoopSyncRecipient receiver = new NoopSyncRecipient();
        ExchangeReleaser releaser = new ExchangeReleaser(
            ITokenJar(address(jar)), Currency.wrap(address(resource)), address(receiver), 500e6
        );
        jar.setReleaser(address(releaser));
        CallbackDepositToken callbackToken = new CallbackDepositToken(resource, address(jar));
        resource.mint(address(callbackToken), 1e6);
        resource.mint(address(this), 500e6);
        resource.approve(address(releaser), 500e6);
        Currency[] memory assets = new Currency[](2);
        assets[0] = Currency.wrap(address(callbackToken));
        assets[1] = Currency.wrap(address(resource));
        releaser.release(0, assets, address(this), 500e6);
        assertEq(resource.balanceOf(address(jar)), 1e6);
        assertEq(resource.balanceOf(address(this)), 0);
        assertEq(resource.balanceOf(address(receiver)), 500e6);
        assertEq(callbackToken.balanceOf(address(this)), 1);
    }
}
