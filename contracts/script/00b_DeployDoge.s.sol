// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { MockERC20 } from "../src/mocks/MockERC20.sol";

contract DeployDogeScript is BaseScript {
    function run() external returns (address doge) {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        vm.startBroadcast(deployerPrivateKey);

        MockERC20 mockDoge = new MockERC20("Dogecoin", "DOGE", 18);
        mockDoge.mint(deployer, 10_000_000_000 * 1e18); // 10 Billion DOGE

        vm.stopBroadcast();

        console2.log("MockDOGE deployed to:", address(mockDoge));
        return address(mockDoge);
    }
}
