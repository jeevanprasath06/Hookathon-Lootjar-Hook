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
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { PoolModifyLiquidityTest } from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { LootJarHook } from "../../src/LootJarHook.sol";
import { TokenJar } from "../../src/tjar/TokenJar.sol";
import { MultiHopRouter } from "./MultiHopRouter.sol";

/// @title MainnetForkRealTokensTest
/// @notice Atomic multi-hop swaps using the canonical mainnet PEPE and DOGE ERC-20 contracts.
/// @dev PEPE has 18 decimals; the canonical DOGE token has 8 decimals. Each token is paired with
///      WETH in a hooked pool, then routed through the canonical USDC/WETH pool and priced as Tier 3.
contract MainnetForkRealTokensTest is Test {
    using PoolIdLibrary for PoolKey;

    IPoolManager internal constant MANAGER = IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90);
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 internal constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20 internal constant PEPE = IERC20(0x6982508145454Ce325dDbE47a25d4ec3d2311933);
    IERC20 internal constant DOGE = IERC20(0x4206931337dc273a630d328dA6441786BfaD668f);
    address internal constant HOOK_ADDRESS = address(0x2AC4);
    uint256 internal constant DEFAULT_FORK_BLOCK = 26_471_480;

    int24 internal constant WETH_USDC_TICK = 196_020;
    // Test-fixture prices: at WETH = 3,071.7 USDC, these ticks make one whole token ~= $1.
    int24 internal constant PEPE_TICK = -80_280;
    int24 internal constant DOGE_TICK = 149_940;
    int128 internal constant POOL_B_LIQUIDITY = 1e15;
    int128 internal constant PEPE_LIQUIDITY = 1e21;
    int128 internal constant DOGE_LIQUIDITY = 1e14;

    LootJarHook internal hook;
    TokenJar internal jar;
    PoolModifyLiquidityTest internal modifyRouter;
    PoolSwapTest internal swapRouter;
    MultiHopRouter internal multiHopRouter;

    PoolKey internal keyB; // USDC/WETH
    address internal curator = makeAddr("curator");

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
        multiHopRouter = new MultiHopRouter(MANAGER);
        vm.deal(address(modifyRouter), 0);
        vm.deal(address(swapRouter), 0);
        vm.deal(address(multiHopRouter), 0);

        deal(address(USDC), address(this), 10_000_000e6);
        deal(address(WETH), address(this), 10_000e18);
        USDC.approve(address(modifyRouter), type(uint256).max);
        WETH.approve(address(modifyRouter), type(uint256).max);

        keyB = PoolKey({
            currency0: Currency.wrap(address(USDC)),
            currency1: Currency.wrap(address(WETH)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(HOOK_ADDRESS)
        });
        hook.authorizePool(keyB, curator, 0, 1);
        hook.setWethUsdcPool(keyB);
        MANAGER.initialize(keyB, TickMath.getSqrtPriceAtTick(WETH_USDC_TICK));
        modifyRouter.modifyLiquidity(
            keyB,
            ModifyLiquidityParams({
                tickLower: WETH_USDC_TICK - 600,
                tickUpper: WETH_USDC_TICK + 600,
                liquidityDelta: POOL_B_LIQUIDITY,
                salt: bytes32(0)
            }),
            ""
        );
    }

    function test_Fork_RealPEPE_MultiHop() public {
        deal(address(PEPE), address(this), 1_000_000e18);
        PEPE.approve(address(modifyRouter), type(uint256).max);
        PEPE.approve(address(multiHopRouter), type(uint256).max);

        PoolKey memory keyA = _createTokenPool(PEPE, PEPE_TICK, PEPE_LIQUIDITY);
        _runMultiHop(keyA, PEPE, 100e18);
    }

    function test_Fork_RealDOGE_MultiHop() public {
        deal(address(DOGE), address(this), 1_000_000e8);
        DOGE.approve(address(modifyRouter), type(uint256).max);
        DOGE.approve(address(multiHopRouter), type(uint256).max);

        PoolKey memory keyA = _createTokenPool(DOGE, DOGE_TICK, DOGE_LIQUIDITY);
        _runMultiHop(keyA, DOGE, 100e8);
    }

    /// @notice Real PEPE/DOGE pool, priced as Tier 3 through PEPE/WETH and WETH/USDC.
    function test_Fork_RealPEPE_DOGE_Pair() public {
        deal(address(PEPE), address(this), 1_000_000e18);
        deal(address(DOGE), address(this), 1_000_000e8);
        PEPE.approve(address(modifyRouter), type(uint256).max);
        DOGE.approve(address(modifyRouter), type(uint256).max);
        PEPE.approve(address(swapRouter), type(uint256).max);
        DOGE.approve(address(swapRouter), type(uint256).max);

        PoolKey memory pepeWeth = _createTokenPool(PEPE, PEPE_TICK, PEPE_LIQUIDITY);
        // 1 PEPE = 1 DOGE in this fixture; DOGE has 8 decimals, PEPE has 18.
        PoolKey memory pair = _createPairPool(PEPE, DOGE, 230_280, 1e18);
        // baseTokenIndex refers to the benchmark pool: PEPE is currency0 in PEPE/WETH.
        hook.setPoolPricing(pair, 3, 0, pepeWeth, Currency.wrap(address(PEPE)));

        _runPairSwap(pair, PEPE, 100e18);
    }

    function _createPairPool(IERC20 tokenA, IERC20 tokenB, int24 tick, int128 liquidity)
        internal
        returns (PoolKey memory k)
    {
        (Currency c0, Currency c1) = address(tokenA) < address(tokenB)
            ? (Currency.wrap(address(tokenA)), Currency.wrap(address(tokenB)))
            : (Currency.wrap(address(tokenB)), Currency.wrap(address(tokenA)));

        k = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(HOOK_ADDRESS)
        });
        hook.authorizePool(k, curator, 0, 1);
        MANAGER.initialize(k, TickMath.getSqrtPriceAtTick(tick));
        modifyRouter.modifyLiquidity(
            k,
            ModifyLiquidityParams({
                tickLower: tick - 6_000,
                tickUpper: tick + 6_000,
                liquidityDelta: liquidity,
                salt: keccak256(abi.encode(address(tokenA), address(tokenB)))
            }),
            ""
        );
    }

    function _runPairSwap(PoolKey memory pair, IERC20 input, uint256 amountIn) internal {
        IERC20 output = input == PEPE ? DOGE : PEPE;
        bool inputIsCurrency0 = Currency.unwrap(pair.currency0) == address(input);
        uint256 inputBefore = input.balanceOf(address(this));
        uint256 outputBefore = output.balanceOf(address(this));
        uint256 jarBefore = output.balanceOf(address(jar));
        uint256 commitmentBefore = hook.nextCommitmentId();

        swapRouter.swap(
            pair,
            SwapParams({
                zeroForOne: inputIsCurrency0,
                // Test amounts are far below int256 max.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: inputIsCurrency0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            abi.encode(address(this))
        );

        assertEq(input.balanceOf(address(this)), inputBefore - amountIn, "input not settled");
        assertGt(output.balanceOf(address(this)), outputBefore, "output not received");
        assertGt(output.balanceOf(address(jar)), jarBefore, "surcharge missing");
        assertEq(hook.nextCommitmentId(), commitmentBefore + 1, "swap should commit");
    }

    function _createTokenPool(IERC20 token, int24 tick, int128 liquidity) internal returns (PoolKey memory k) {
        (Currency c0, Currency c1) = address(token) < address(WETH)
            ? (Currency.wrap(address(token)), Currency.wrap(address(WETH)))
            : (Currency.wrap(address(WETH)), Currency.wrap(address(token)));

        k = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(HOOK_ADDRESS)
        });
        hook.authorizePool(k, curator, 0, 1);

        uint8 baseIndex = Currency.unwrap(k.currency0) == address(token) ? 0 : 1;
        hook.setPoolPricing(k, 3, baseIndex, k, Currency.wrap(address(token)));

        MANAGER.initialize(k, TickMath.getSqrtPriceAtTick(tick));
        modifyRouter.modifyLiquidity(
            k,
            ModifyLiquidityParams({
                tickLower: tick - 6_000,
                tickUpper: tick + 6_000,
                liquidityDelta: liquidity,
                salt: keccak256(abi.encode(address(token)))
            }),
            ""
        );
    }

    function _runMultiHop(PoolKey memory keyA, IERC20 token, uint256 amountIn) internal {
        bool tokenIsCurrency0 = Currency.unwrap(keyA.currency0) == address(token);
        uint256 tokenBefore = token.balanceOf(address(this));
        uint256 usdcBefore = USDC.balanceOf(address(this));
        uint256 wethBefore = WETH.balanceOf(address(this));
        uint256 jarWethBefore = WETH.balanceOf(address(jar));
        uint256 jarUsdcBefore = USDC.balanceOf(address(jar));
        uint256 commitmentBefore = hook.nextCommitmentId();

        (BalanceDelta d0, BalanceDelta d1) = multiHopRouter.swapExactInTwoHops(
            MultiHopRouter.TwoHopParams({
                key0: keyA,
                params0: SwapParams({
                    zeroForOne: tokenIsCurrency0,
                    // Test amounts are far below int256 max.
                    // forge-lint: disable-next-line(unsafe-typecast)
                    amountSpecified: -int256(amountIn),
                    sqrtPriceLimitX96: tokenIsCurrency0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                hookData0: abi.encode(address(this)),
                key1: keyB,
                sqrtPriceLimit1: TickMath.MAX_SQRT_PRICE - 1,
                hookData1: abi.encode(address(this)),
                intermediate: Currency.wrap(address(WETH)),
                payer: address(this),
                recipient: address(this)
            })
        );

        int128 intermediateOut = Currency.wrap(address(WETH)) == keyA.currency0 ? d0.amount0() : d0.amount1();
        int128 usdcOut = Currency.wrap(address(USDC)) == keyB.currency0 ? d1.amount0() : d1.amount1();

        assertGt(intermediateOut, 0, "no WETH from hop 0");
        assertGt(usdcOut, 0, "no USDC from hop 1");
        assertEq(token.balanceOf(address(this)), tokenBefore - amountIn, "token input not settled");
        assertGt(USDC.balanceOf(address(this)), usdcBefore, "USDC output not received");
        assertEq(WETH.balanceOf(address(this)), wethBefore, "intermediate WETH leaked");
        assertGt(WETH.balanceOf(address(jar)), jarWethBefore, "hop 0 surcharge missing");
        assertGt(USDC.balanceOf(address(jar)), jarUsdcBefore, "hop 1 surcharge missing");
        assertEq(hook.nextCommitmentId(), commitmentBefore + 2, "both hops should commit");
        assertEq(token.balanceOf(address(multiHopRouter)), 0, "router retained token");
        assertEq(WETH.balanceOf(address(multiHopRouter)), 0, "router retained WETH");
        assertEq(USDC.balanceOf(address(multiHopRouter)), 0, "router retained USDC");
    }
}
