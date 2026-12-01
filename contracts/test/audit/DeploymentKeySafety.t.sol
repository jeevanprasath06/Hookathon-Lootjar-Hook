// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { BaseScript } from "../../script/BaseScript.sol";

contract DeploymentKeyHarness is BaseScript {
    function readKey(string calldata value, uint256 chainId) external view returns (uint256) {
        return _deploymentKey(value, chainId);
    }
}

contract DeploymentKeySafetyTest is Test {
    DeploymentKeyHarness private harness;

    function setUp() public {
        harness = new DeploymentKeyHarness();
    }

    function test_MissingKeyRejectedOutsideLocalChain() public {
        vm.expectRevert(BaseScript.DeploymentKeyRequired.selector);
        harness.readKey("", 1);
    }

    function test_PublicAnvilKeyRejectedOutsideLocalChain() public {
        vm.expectRevert(BaseScript.UnsafeDeploymentKey.selector);
        harness.readKey("0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80", 11155111);
    }

    function test_LocalDefaultRemainsAvailable() public {
        assertEq(harness.readKey("", 31337), 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80);
    }

    function test_ExplicitKeyAcceptedOutsideLocalChain() public {
        assertEq(harness.readKey("0x1234", 1), 0x1234);
    }
}
