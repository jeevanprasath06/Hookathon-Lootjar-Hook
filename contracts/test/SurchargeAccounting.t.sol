// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ITokenJar} from "../src/interfaces/ITokenJar.sol";
import {SurchargeAccounting} from "../src/tjar/SurchargeAccounting.sol";

contract AccountingJarStub {
    address public releaser;
    constructor(address actor) { releaser = actor; }
}

contract SurchargeAccountingTest is Test {
    SurchargeAccounting accounting;
    address constant HOOK = address(0x100);
    address constant RELEASER = address(0x200);
    address constant USDC = address(0x300);
    address constant WETH = address(0x400);
    bytes32 constant A = bytes32(uint256(1));
    bytes32 constant B = bytes32(uint256(2));

    function setUp() public {
        AccountingJarStub jar = new AccountingJarStub(RELEASER);
        accounting = new SurchargeAccounting(HOOK, ITokenJar(address(jar)));
        vm.mockCall(HOOK, abi.encodeWithSignature("curatedLpReserveUsdc()"), abi.encode(type(uint256).max));
    }

    function _record(bytes32 pool, address token, uint256 amount) internal {
        vm.prank(HOOK);
        accounting.record(pool, token, amount);
    }

    function _open() internal returns (uint256 sale) {
        vm.prank(RELEASER);
        sale = accounting.beginSale();
    }

    function _seal(uint256 sale, address token) internal {
        vm.prank(RELEASER);
        accounting.sealToken(sale, token);
    }

    function _fund(uint256 sale, uint256 budget) internal {
        vm.prank(RELEASER);
        accounting.fundSale(sale, budget);
    }

    function test_SealedGenerationKeepsNewContributionsAndPoolsSeparate() public {
        _record(A, WETH, 3 ether);
        _record(B, WETH, 2 ether);
        _record(A, USDC, 9e6);
        uint256 sale = _open();
        _seal(sale, WETH);
        _fund(sale, 150e6);
        _record(A, WETH, 7 ether);
        address[] memory tokens = new address[](1);
        tokens[0] = WETH;
        vm.prank(HOOK);
        accounting.consume(sale, A, tokens, 90e6);
        assertEq(accounting.contribution(WETH, 0, A), 0);
        assertEq(accounting.contribution(WETH, 1, A), 7 ether);
        assertEq(accounting.contribution(WETH, 0, B), 2 ether);
        assertEq(accounting.contribution(USDC, 0, A), 9e6);
        assertEq(accounting.saleBudget(sale), 60e6);
    }

    function test_ConsumptionAndBudgetCannotBeReused() public {
        _record(A, WETH, 3 ether);
        _record(B, WETH, 2 ether);
        uint256 sale = _open();
        _seal(sale, WETH);
        _fund(sale, 150e6);
        address[] memory tokens = new address[](1);
        tokens[0] = WETH;
        vm.prank(HOOK);
        accounting.consume(sale, A, tokens, 100e6);
        vm.expectRevert(SurchargeAccounting.InvalidContribution.selector);
        vm.prank(HOOK);
        accounting.consume(sale, A, tokens, 1);
        vm.expectRevert(SurchargeAccounting.InsufficientBudget.selector);
        vm.prank(HOOK);
        accounting.consume(sale, B, tokens, 51e6);
        assertEq(accounting.contribution(WETH, 0, B), 2 ether);
        assertEq(accounting.saleBudget(sale), 50e6);
        vm.prank(HOOK);
        accounting.consume(sale, B, tokens, 50e6);
        assertEq(accounting.saleBudget(sale), 0);
    }

    function test_DuplicateTokenRevertsAllConsumption() public {
        _record(A, WETH, 3 ether);
        uint256 sale = _open();
        _seal(sale, WETH);
        _fund(sale, 150e6);
        address[] memory tokens = new address[](2);
        tokens[0] = WETH;
        tokens[1] = WETH;
        vm.expectRevert(SurchargeAccounting.InvalidContribution.selector);
        vm.prank(HOOK);
        accounting.consume(sale, A, tokens, 100e6);
        assertEq(accounting.contribution(WETH, 0, A), 3 ether);
        assertEq(accounting.saleBudget(sale), 150e6);
    }

    function test_OnlyHookAndJarReleaserCanMutate() public {
        vm.expectRevert(SurchargeAccounting.Unauthorized.selector);
        accounting.record(A, WETH, 1);
        vm.expectRevert(SurchargeAccounting.Unauthorized.selector);
        accounting.beginSale();
        address[] memory tokens = new address[](1);
        tokens[0] = WETH;
        vm.expectRevert(SurchargeAccounting.Unauthorized.selector);
        accounting.consume(1, A, tokens, 1);
    }

    function test_ForfeitRequiresOwnerAndReleasesUnusedBudget() public {
        _record(A, WETH, 5);
        uint256 sale = _open();
        _seal(sale, WETH);
        _fund(sale, 150e6);
        address[] memory tokens = new address[](1);
        tokens[0] = WETH;
        vm.mockCall(HOOK, abi.encodeWithSignature("owner()"), abi.encode(address(this)));
        vm.expectRevert(SurchargeAccounting.Unauthorized.selector);
        vm.prank(address(0x999));
        accounting.forfeit(sale, A, tokens);
        accounting.forfeit(sale, A, tokens);
        assertEq(accounting.contribution(WETH, 0, A), 0);
        assertEq(accounting.saleBudget(sale), 0);
        assertEq(accounting.outstandingBudget(), 0);
    }

    function test_SaleCannotReserveMoreThanRealHookBalance() public {
        _record(A, WETH, 1);
        uint256 sale = _open();
        _seal(sale, WETH);
        vm.mockCall(HOOK, abi.encodeWithSignature("curatedLpReserveUsdc()"), abi.encode(uint256(10)));
        vm.expectRevert(SurchargeAccounting.InsufficientBudget.selector);
        _fund(sale, 11);
        assertEq(accounting.outstandingBudget(), 0);
        assertFalse(accounting.saleClosed(sale));
        _fund(sale, 10);
        assertEq(accounting.outstandingBudget(), 10);
    }

    function test_ConsecutiveSalesKeepBudgetsAndGenerationsIndependent() public {
        _record(A, WETH, 3);
        uint256 first = _open();
        _seal(first, WETH);
        _fund(first, 100);
        _record(A, WETH, 7);
        uint256 second = _open();
        _seal(second, WETH);
        vm.mockCall(HOOK, abi.encodeWithSignature("curatedLpReserveUsdc()"), abi.encode(uint256(150)));
        vm.expectRevert(SurchargeAccounting.InsufficientBudget.selector);
        _fund(second, 70);
        vm.mockCall(HOOK, abi.encodeWithSignature("curatedLpReserveUsdc()"), abi.encode(uint256(170)));
        _fund(second, 70);
        assertEq(accounting.outstandingBudget(), 170);
        address[] memory tokens = new address[](1);
        tokens[0] = WETH;
        vm.prank(HOOK);
        accounting.consume(first, A, tokens, 60);
        assertEq(accounting.contribution(WETH, 0, A), 0);
        assertEq(accounting.contribution(WETH, 1, A), 7);
        assertEq(accounting.saleBudget(second), 70);
        assertEq(accounting.outstandingBudget(), 70);
        vm.prank(HOOK);
        accounting.consume(second, A, tokens, 70);
        assertEq(accounting.outstandingBudget(), 0);
    }

    function testFuzz_ConsumptionNeverExceedsReleaseBudget(uint96 budget, uint96 first) public {
        vm.assume(budget > 0 && first > 0 && first <= budget);
        _record(A, WETH, 1);
        uint256 sale = _open();
        _seal(sale, WETH);
        _fund(sale, budget);
        address[] memory tokens = new address[](1);
        tokens[0] = WETH;
        vm.prank(HOOK);
        accounting.consume(sale, A, tokens, first);
        assertEq(accounting.saleBudget(sale), 0);
        assertEq(accounting.outstandingBudget(), 0);
    }
}
