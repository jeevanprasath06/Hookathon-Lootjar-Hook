// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ITokenJar} from "../../src/interfaces/ITokenJar.sol";
import {TokenJar} from "../../src/tjar/TokenJar.sol";
import {ExchangeReleaser} from "../../src/tjar/ExchangeReleaser.sol";
import {SurchargeAccounting} from "../../src/tjar/SurchargeAccounting.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";

contract MismatchedAccountingHook {
    SurchargeAccounting public immutable surchargeAccounting;
    constructor(ITokenJar jar) { surchargeAccounting = new SurchargeAccounting(address(this), jar); }
}

contract WrongResourceAccountingHook {
    SurchargeAccounting public immutable surchargeAccounting;
    Currency public immutable usdc;
    constructor(ITokenJar jar, Currency resource) {
        surchargeAccounting = new SurchargeAccounting(address(this), jar);
        usdc = resource;
    }
}

contract ReleaseBindingTest is Test {
    function test_RejectsAccountingBoundToDifferentJar() public {
        TokenJar intended = new TokenJar(address(this));
        TokenJar other = new TokenJar(address(this));
        MockERC20 usdc = new MockERC20("USD", "USD", 6);
        MismatchedAccountingHook hook = new MismatchedAccountingHook(ITokenJar(address(other)));
        vm.expectRevert(ExchangeReleaser.InvalidAccounting.selector);
        new ExchangeReleaser(ITokenJar(address(intended)), Currency.wrap(address(usdc)), address(hook), 500e6);
    }
    function test_RejectsWrongResourceForHook() public {
        TokenJar jar = new TokenJar(address(this));
        MockERC20 usdc = new MockERC20("USD", "USD", 6);
        MockERC20 other = new MockERC20("Other", "OTHER", 6);
        WrongResourceAccountingHook hook = new WrongResourceAccountingHook(
            ITokenJar(address(jar)), Currency.wrap(address(usdc))
        );
        vm.expectRevert(ExchangeReleaser.InvalidAccounting.selector);
        new ExchangeReleaser(ITokenJar(address(jar)), Currency.wrap(address(other)), address(hook), 500e6);
    }
}
