// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";

/// @notice Deploys the TokenJar with a configurable owner (deployer by default).
/// @dev Production: set `TOKEN_JAR_OWNER` to a 7-day timelock or multisig. After the releaser is
///      configured in `03_DeployReleaser`, the owner may renounce in a separate governance action.
contract DeployTokenJarScript is BaseScript {
    function run() external returns (address tokenJar) {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);
        address jarOwner = vm.envOr("TOKEN_JAR_OWNER", deployer);

        vm.startBroadcast(deployerPrivateKey);
        TokenJar jar = new TokenJar(jarOwner);
        vm.stopBroadcast();

        console2.log("TokenJar deployed to:", address(jar));
        console2.log("TokenJar owner:", jarOwner);
        return address(jar);
    }
}
