// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { SimpleMultisig } from "../../src/access/multisig.sol";
import { LootJarHook } from "../../src/LootJarHook.sol";
import { TokenJar } from "../../src/tjar/TokenJar.sol";
import { MockERC20 } from "../../src/mocks/MockERC20.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { ModifyLiquidityParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice Regression tests for the selected non-informational contract fixes.
contract ContractFixesTest is LootJarTestBase {
    using PoolIdLibrary for PoolKey;

    address internal msigOwner2 = makeAddr("msigOwner2");

    // --------------------------------------------------------------------------------------
    // C-02: TokenJar cannot renounce before the releaser is locked
    // --------------------------------------------------------------------------------------

    function test_C02_RenounceBlockedUntilReleaserLocked() public {
        TokenJar freshJar = new TokenJar(address(this));

        vm.expectRevert(TokenJar.ReleaserNotConfigured.selector);
        freshJar.renounceOwnership();

        freshJar.setReleaser(makeAddr("releaser"));
        freshJar.renounceOwnership();
        assertEq(freshJar.owner(), address(0), "owner not renounced");
        assertTrue(freshJar.releaserLocked(), "releaser not locked");
    }

    // --------------------------------------------------------------------------------------
    // C-04: Tier 2/3 route composition is validated
    // --------------------------------------------------------------------------------------

    function test_C04_Tier2RouteValidation() public {
        MockERC20 dai = new MockERC20("Dai", "DAI", 18);
        PoolKey memory target = PoolKey({
            currency0: Currency.wrap(address(dai)),
            currency1: weth,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        // Keep the pool key canonical if the mock address sorts above WETH.
        if (Currency.unwrap(target.currency0) > Currency.unwrap(target.currency1)) {
            (target.currency0, target.currency1) = (target.currency1, target.currency0);
        }
        hook.authorizePool(target, curator, 0, 1);

        uint8 wethInBenchmark = Currency.unwrap(key.currency0) == address(wethToken) ? 0 : 1;

        // Valid Tier 2 route: WETH base, WETH/USDC benchmark.
        hook.setPoolPricing(target, 2, wethInBenchmark, key, weth);

        // Base token must belong to the target pool.
        vm.expectRevert(ILootJarHook.InvalidBaseToken.selector);
        hook.setPoolPricing(target, 2, wethInBenchmark, key, usdc);

        // The benchmark side must hold the base token.
        vm.expectRevert(ILootJarHook.InvalidBaseToken.selector);
        hook.setPoolPricing(target, 2, wethInBenchmark == 0 ? 1 : 0, key, weth);

        // Tier 2 benchmark must pair the base token with USDC.
        PoolKey memory badBenchmark = PoolKey({
            currency0: wethInBenchmark == 0 ? weth : Currency.wrap(address(dai)),
            currency1: wethInBenchmark == 0 ? Currency.wrap(address(dai)) : weth,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(0))
        });
        vm.expectRevert(ILootJarHook.InvalidPoolKey.selector);
        hook.setPoolPricing(target, 2, wethInBenchmark, badBenchmark, weth);

        // A zero benchmark key is rejected before any tax-free route can be stored.
        PoolKey memory emptyKey = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(0)),
            fee: 0,
            tickSpacing: 0,
            hooks: IHooks(address(0))
        });
        vm.expectRevert(ILootJarHook.InvalidPoolKey.selector);
        hook.setPoolPricing(target, 2, wethInBenchmark, emptyKey, weth);

        // Sanity: the stored route is still the valid one.
        (,,,, uint8 tier,,,,,) = hook.poolConfigs(target.toId());
        assertEq(tier, 2, "valid Tier 2 route was not stored");
    }

    // --------------------------------------------------------------------------------------
    // C-12: donateLpReserve requires an authorized pool
    // --------------------------------------------------------------------------------------

    function test_C12_DonationRequiresAuthorizedPool() public {
        _mintUsdc(address(hook), 100e6);
        hook.syncUsdc();
        assertGt(hook.curatedLpReserveUsdc(), 0, "reserve not funded");

        PoolKey memory unauthorized = key;
        unauthorized.tickSpacing = 10;

        vm.expectRevert(ILootJarHook.PoolNotAuthorized.selector);
        hook.donateLpReserve(unauthorized, 1);
    }

    // --------------------------------------------------------------------------------------
    // C-01 + C-03: a 2-of-2 multisig authorizes, initializes and seeds in one batch
    // --------------------------------------------------------------------------------------

    function test_C01_C03_MultisigAtomicAuthorizeInitializeSeed() public {
        address[] memory initialOwners = new address[](2);
        initialOwners[0] = address(this);
        initialOwners[1] = msigOwner2;
        SimpleMultisig multisig = new SimpleMultisig(initialOwners, 2);

        address hook2Address = address(0x6AC4);
        deployCodeTo(
            "LootJarHook.sol:LootJarHook", abi.encode(manager, jar, address(multisig), usdc, THIRTY_USDC), hook2Address
        );
        LootJarHook hook2 = LootJarHook(hook2Address);
        assertEq(hook2.owner(), address(multisig), "multisig is not the hook owner");

        PoolKey memory freshKey = PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook2))
        });

        _mintUsdc(address(multisig), 1_000_000e6);
        _mintWeth(address(multisig), 1_000e18);

        address[] memory targets = new address[](5);
        uint256[] memory values = new uint256[](5);
        bytes[] memory datas = new bytes[](5);

        targets[0] = address(hook2);
        datas[0] = abi.encodeCall(LootJarHook.authorizePool, (freshKey, curator, 0, 1));

        targets[1] = address(manager);
        datas[1] = abi.encodeCall(IPoolManager.initialize, (freshKey, SQRT_PRICE_1_1));

        targets[2] = address(usdcToken);
        datas[2] = abi.encodeCall(IERC20.approve, (address(modifyLiquidityRouter), type(uint256).max));

        targets[3] = address(wethToken);
        datas[3] = abi.encodeCall(IERC20.approve, (address(modifyLiquidityRouter), type(uint256).max));

        targets[4] = address(modifyLiquidityRouter);
        datas[4] = abi.encodeWithSignature(
            "modifyLiquidity((address,address,uint24,int24,address),(int24,int24,int256,bytes32),bytes)",
            freshKey,
            ModifyLiquidityParams({
                tickLower: -60, tickUpper: 60, liquidityDelta: 1e12, salt: bytes32(uint256(0xA11CE))
            }),
            ""
        );

        uint256 txId = multisig.submitBatch(targets, values, datas);

        // One confirmation is not enough.
        vm.expectRevert(SimpleMultisig.NotEnoughConfirmations.selector);
        multisig.execute(txId);

        vm.prank(msigOwner2);
        multisig.confirm(txId);

        // The whole batch executes atomically: authorize + initialize + seed.
        multisig.execute(txId);

        (bool authorized,,,,,,,,,) = hook2.poolConfigs(freshKey.toId());
        assertTrue(authorized, "pool not authorized");
        assertGt(StateLibrary.getLiquidity(manager, freshKey.toId()), 0, "seed liquidity missing");
    }

    // --------------------------------------------------------------------------------------
    // C-03: threshold and owner-set validation
    // --------------------------------------------------------------------------------------

    function test_C03_MultisigRejectsInvalidConfiguration() public {
        address[] memory owners = new address[](2);
        owners[0] = address(this);
        owners[1] = msigOwner2;

        vm.expectRevert(SimpleMultisig.InvalidThreshold.selector);
        new SimpleMultisig(owners, 0);

        vm.expectRevert(SimpleMultisig.InvalidThreshold.selector);
        new SimpleMultisig(owners, 3);

        address[] memory duplicate = new address[](2);
        duplicate[0] = address(this);
        duplicate[1] = address(this);
        vm.expectRevert(SimpleMultisig.InvalidOwners.selector);
        new SimpleMultisig(duplicate, 1);
    }
}
