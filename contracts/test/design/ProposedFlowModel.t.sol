// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

/// @dev A reference model for proposed jar accounting, not production code.
contract ProposedFlowModel {
    mapping(address => uint256) public generation;
    mapping(address => mapping(uint256 => mapping(bytes32 => uint256))) public contribution;
    mapping(uint256 => uint256) public budget;
    mapping(uint256 => mapping(bytes32 => bool)) public allocated;

    function collect(bytes32 pool, address token, uint256 amount) external {
        contribution[token][generation[token]][pool] += amount;
    }
    function sell(address token, bool transferred) external {
        if (transferred) generation[token]++;
    }
    function fund(uint256 sale, uint256 amount) external { budget[sale] += amount; }
    function allocate(uint256 sale, bytes32 pool, uint256 amount) external {
        require(!allocated[sale][pool] && amount <= budget[sale], "invalid allocation");
        allocated[sale][pool] = true;
        budget[sale] -= amount;
    }

}

contract ProposedFlowModelTest is Test {
    ProposedFlowModel internal model;
    bytes32 internal constant A = keccak256("pool A");
    bytes32 internal constant B = keccak256("pool B");
    address internal constant PEPE = address(0x1234);
    address internal constant WETH = address(0x5678);

    function setUp() public { model = new ProposedFlowModel(); }

    function test_SaleSeparatesNewFeesAndPools() public {
        model.collect(A, PEPE, 3);
        model.collect(B, PEPE, 2);
        model.sell(PEPE, true);
        model.collect(A, PEPE, 7);
        assertEq(model.contribution(PEPE, 0, A), 3);
        assertEq(model.contribution(PEPE, 0, B), 2);
        assertEq(model.contribution(PEPE, 1, A), 7);
    }
    function test_FailedTokenRemainsInOriginalGeneration() public {
        model.collect(A, WETH, 4);
        model.sell(WETH, false);
        model.collect(A, WETH, 6);
        assertEq(model.generation(WETH), 0);
        assertEq(model.contribution(WETH, 0, A), 10);
    }
    function test_AllocationCannotReusePoolOrExceedBudget() public {
        model.fund(1, 150e6);
        model.allocate(1, A, 100e6);
        vm.expectRevert(); model.allocate(1, A, 1);
        vm.expectRevert(); model.allocate(1, B, 51e6);
        model.allocate(1, B, 50e6);
        assertEq(model.budget(1), 0);
    }
}
