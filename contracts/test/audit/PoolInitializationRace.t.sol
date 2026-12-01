// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";

/// @notice C-01 regression: an authorized pool can only be initialized by the hook owner.
contract PoolInitializationRaceTest is LootJarTestBase {
    using PoolIdLibrary for PoolKey;

    function test_NonOwnerCannotInitializeAuthorizedEmptyPool() public {
        PoolKey memory freshKey = key;
        freshKey.tickSpacing = 10;
        hook.authorizePool(freshKey, curator, 0, 1);

        uint160 chosenPrice = TickMath.getSqrtPriceAtTick(120);
        vm.prank(makeAddr("other initializer"));
        // PoolManager wraps hook errors; the call must revert regardless.
        vm.expectRevert();
        manager.initialize(freshKey, chosenPrice);

        // The owner can still initialize at the reviewed price.
        manager.initialize(freshKey, chosenPrice);
        (uint160 actualPrice,,,) = StateLibrary.getSlot0(manager, freshKey.toId());
        assertEq(actualPrice, chosenPrice, "owner initialization failed");
    }

    function test_OwnerCanInitializeAfterAuthorization() public {
        PoolKey memory freshKey = key;
        freshKey.tickSpacing = 10;
        hook.authorizePool(freshKey, curator, 0, 1);
        manager.initialize(freshKey, SQRT_PRICE_1_1);

        (uint160 actualPrice,,,) = StateLibrary.getSlot0(manager, freshKey.toId());
        assertEq(actualPrice, SQRT_PRICE_1_1, "owner initialization failed");
    }
}
