// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";
import { ExchangeReleaser } from "../src/tjar/ExchangeReleaser.sol";

/// @notice Deploys the posted-price ExchangeReleaser and authorizes it on the TokenJar.
/// @dev Run after `01_DeployTJAR` and `02_DeployHook`. The TokenJar owner must be the broadcaster
///      (or a timelock must execute `setReleaser` separately).
contract DeployReleaserScript is BaseScript {
    function run() external returns (address exchangeReleaser) {
        uint256 deployerPrivateKey = getPrivateKey();
        address usdcAddress = vm.envAddress("USDC_ADDRESS");
        address hookAddress = vm.envAddress("HOOK_ADDRESS");
        address tokenJarAddress = vm.envAddress("TOKEN_JAR_ADDRESS");
        uint256 threshold = vm.envOr("TJAR_THRESHOLD", uint256(500 * 1e6));

        vm.startBroadcast(deployerPrivateKey);

        TokenJar jar = TokenJar(tokenJarAddress);
        ExchangeReleaser releaser = new ExchangeReleaser(jar, Currency.wrap(usdcAddress), hookAddress, threshold);

        // The broadcaster must be the TokenJar owner (or a timelock must do this separately).
        jar.setReleaser(address(releaser));

        vm.stopBroadcast();

        console2.log("ExchangeReleaser deployed to:", address(releaser));
        console2.log("TokenJar releaser authorized:", address(releaser));
        return address(releaser);
    }
}
