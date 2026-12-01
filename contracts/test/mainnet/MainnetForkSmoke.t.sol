// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { PoolModifyLiquidityTest } from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { LootJarHook } from "../../src/LootJarHook.sol";
import { TokenJar } from "../../src/tjar/TokenJar.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";

/// @title MainnetForkSmokeTest
/// @notice Fork test against the live Uniswap v4 PoolManager and real USDC/WETH.
/// @dev Run with `MAINNET_RPC_URL=<archive-rpc> forge test --match-path test/mainnet/* -vvv`.
///      The suite is skipped when no RPC is configured, so the offline suite remains deterministic.
contract MainnetForkSmokeTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    IPoolManager internal constant MANAGER = IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90);
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 internal constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address internal constant HOOK_ADDRESS = address(0x2AC4);

    /// @dev Public load-balanced RPCs can disagree about the latest block, which makes lazy fork
    ///      state reads fail with `block not found`. Pin every fork run to one known block.
    ///      Override with `MAINNET_FORK_BLOCK` when the default block is no longer served.
    uint256 internal constant DEFAULT_FORK_BLOCK = 26_471_480;

    LootJarHook internal hook;
    TokenJar internal jar;
    PoolModifyLiquidityTest internal modifyRouter;
    PoolSwapTest internal swapRouter;

    PoolKey internal key;
    PoolId internal poolId;
    int24 internal constant TICK = 196_020;

    address internal curator = makeAddr("curator");
    address internal trader = makeAddr("trader");

    /// @dev The v4 test routers refund any ETH balance they hold to the caller. Forked state can
    ///      already contain wei at their deterministic addresses, so accept the refund.
    receive() external payable { }

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, vm.envOr("MAINNET_FORK_BLOCK", DEFAULT_FORK_BLOCK));

        jar = new TokenJar(address(this));
        deployCodeTo(
            "LootJarHook.sol:LootJarHook",
            abi.encode(MANAGER, jar, address(this), Currency.wrap(address(USDC)), uint128(30e6)),
            HOOK_ADDRESS
        );
        hook = LootJarHook(HOOK_ADDRESS);
        modifyRouter = new PoolModifyLiquidityTest(MANAGER);
        swapRouter = new PoolSwapTest(MANAGER);
        // Deterministic deployment addresses may already hold wei on mainnet; clear it so the
        // routers do not try to refund third-party ETH to this test contract.
        vm.deal(address(modifyRouter), 0);
        vm.deal(address(swapRouter), 0);

        deal(address(USDC), address(this), 10_000_000e6);
        deal(address(WETH), address(this), 10_000e18);
        deal(address(USDC), trader, 1_000_000e6);
        deal(address(WETH), trader, 1_000e18);

        USDC.approve(address(modifyRouter), type(uint256).max);
        WETH.approve(address(modifyRouter), type(uint256).max);
        vm.startPrank(trader);
        USDC.approve(address(swapRouter), type(uint256).max);
        WETH.approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();

        key = PoolKey({
            currency0: Currency.wrap(address(USDC)),
            currency1: Currency.wrap(address(WETH)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        poolId = key.toId();
        hook.authorizePool(key, curator, 0, 1);
        MANAGER.initialize(key, TickMath.getSqrtPriceAtTick(TICK));

        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: TICK - 600, tickUpper: TICK + 600, liquidityDelta: 1e15, salt: bytes32(0)
            }),
            ""
        );
    }

    function test_Fork_RealUSDCWethSwapAndSurcharge() public {
        uint256 jarBefore = WETH.balanceOf(address(jar));
        uint256 commitmentId = hook.nextCommitmentId();

        vm.prank(trader, trader);
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: true, amountSpecified: -31_000_000, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            abi.encode(trader)
        );

        assertGt(WETH.balanceOf(address(jar)), jarBefore, "no surcharge in real WETH");
        assertEq(hook.nextCommitmentId(), commitmentId + 1, "gacha did not commit");
    }

    function test_Fork_RealUSDCVaultSplitAndDonation() public {
        deal(address(USDC), address(hook), 500_000_000);
        hook.syncUsdc();
        assertEq(hook.lootVaultUsdc(), 350_000_000);
        assertEq(hook.curatedLpReserveUsdc(), 150_000_000);

        uint256 reserveBefore = hook.curatedLpReserveUsdc();
        hook.donateLpReserve(key, 50_000_000);
        assertEq(hook.curatedLpReserveUsdc(), reserveBefore - 50_000_000);
        assertEq(hook.totalUsdcDonated(), 50_000_000);
    }

    function test_Fork_RealAntiJITLock() public {
        bytes32 salt = keccak256("fork-jit");
        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({ tickLower: TICK - 600, tickUpper: TICK + 600, liquidityDelta: 1e12, salt: salt }),
            ""
        );

        vm.expectRevert();
        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({ tickLower: TICK - 600, tickUpper: TICK + 600, liquidityDelta: -1e12, salt: salt }),
            ""
        );

        vm.roll(block.number + 1);
        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({ tickLower: TICK - 600, tickUpper: TICK + 600, liquidityDelta: -1e12, salt: salt }),
            ""
        );
    }

    function test_Fork_RealGachaCommitClaim() public {
        vm.roll(block.number + 1);
        uint256 swapBlock = block.number;
        uint256 commitmentId = hook.nextCommitmentId();
        vm.prank(trader, trader);
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: true, amountSpecified: -31_000_000, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            abi.encode(trader)
        );

        (,, uint48 commitBlock,,,,,,) = hook.rollCommitments(commitmentId);
        vm.roll(uint256(commitBlock) + 1);
        hook.claimRoll(commitmentId);
        assertTrue(_commitmentClaimed(commitmentId));
    }

    function test_Fork_RealTwapAndPricing() public {
        (, int24 spot,,) = MANAGER.getSlot0(poolId);
        assertEq(spot, TICK);
        assertFalse(hook.hasTwapWindow(poolId));

        vm.warp(block.timestamp + 1_801);
        assertTrue(hook.hasTwapWindow(poolId));
        int24 twap = hook.twapTick(poolId);
        assertApproxEqAbs(int256(twap), int256(TICK), 2);
    }

    function test_Fork_RealAccessControl() public {
        vm.prank(trader);
        vm.expectRevert(ILootJarHook.Unauthorized.selector);
        hook.authorizePool(key, trader, 0, 1);

        vm.prank(trader);
        vm.expectRevert(ILootJarHook.CallerNotPoolManager.selector);
        hook.beforeSwap(trader, key, SwapParams(true, -1, TickMath.MIN_SQRT_PRICE + 1), "");
    }

    function _commitmentClaimed(uint256 id) internal view returns (bool v) {
        (,,,,, v,,,) = hook.rollCommitments(id);
    }
}
