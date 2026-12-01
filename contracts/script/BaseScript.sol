// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Script } from "forge-std/Script.sol";
import { console2 } from "forge-std/console2.sol";

abstract contract BaseScript is Script {
    error DeploymentKeyRequired();
    error UnsafeDeploymentKey();

    uint256 private constant ANVIL_DEFAULT_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function getPrivateKey() internal view returns (uint256) {
        return _deploymentKey(vm.envOr("PRIVATE_KEY", string("")), block.chainid);
    }

    function _deploymentKey(string memory pkStr, uint256 chainId) internal view returns (uint256) {
        if (bytes(pkStr).length == 0) {
            if (chainId != 31337) revert DeploymentKeyRequired();
            return ANVIL_DEFAULT_KEY;
        }
        uint256 privateKey;
        if (bytes(pkStr).length >= 2 && bytes(pkStr)[0] == "0" && (bytes(pkStr)[1] == "x" || bytes(pkStr)[1] == "X")) {
            privateKey = vm.parseUint(pkStr);
        } else {
            privateKey = vm.parseUint(string.concat("0x", pkStr));
        }
        if (chainId != 31337 && privateKey == ANVIL_DEFAULT_KEY) revert UnsafeDeploymentKey();
        return privateKey;
    }
}
