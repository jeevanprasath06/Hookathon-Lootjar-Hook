// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { MockERC20 } from "../src/mocks/MockERC20.sol";

contract DeployMocksScript is BaseScript {
    function run() external returns (address usdc, address weth, address pepe) {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        vm.startBroadcast(deployerPrivateKey);

        // 1. MockUSDC (6 decimals)
        MockERC20 mockUsdc = new MockERC20("USD Coin", "USDC", 6);
        mockUsdc.mint(deployer, 1_000_000 * 1e6); // 1,000,000 USDC

        // 2. MockWETH (18 decimals)
        MockERC20 mockWeth = new MockERC20("Wrapped Ether", "WETH", 18);
        mockWeth.mint(deployer, 1_000 * 1e18); // 1,000 WETH

        // 3. MockPEPE (18 decimals)
        MockERC20 mockPepe = new MockERC20("Pepe Token", "PEPE", 18);
        mockPepe.mint(deployer, 10_000_000_000 * 1e18); // 10 Billion PEPE

        vm.stopBroadcast();

        console2.log("MockUSDC deployed to:", address(mockUsdc));
        console2.log("MockWETH deployed to:", address(mockWeth));
        console2.log("MockPEPE deployed to:", address(mockPepe));

        return (address(mockUsdc), address(mockWeth), address(mockPepe));
    }
}
