// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Script, console2 } from "forge-std/Script.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";

contract CheckPoolScript is Script {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    function run() external view {
        address poolManagerAddr = vm.envAddress("POOL_MANAGER");
        bytes32 poolIdRaw = vm.envBytes32("POOL_ID");
        IPoolManager manager = IPoolManager(poolManagerAddr);
        PoolId poolId = PoolId.wrap(poolIdRaw);

        (uint160 sqrtPriceX96, int24 tick, uint24 protocolFee, uint24 lpFee) = manager.getSlot0(poolId);
        console2.log("sqrtPriceX96:", uint256(sqrtPriceX96));
        console2.log("tick:", int256(tick));
        console2.log("protocolFee:", protocolFee);
        console2.log("lpFee:", lpFee);
    }
}
