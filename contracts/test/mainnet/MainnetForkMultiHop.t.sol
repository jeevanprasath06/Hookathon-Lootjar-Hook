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
import { LootJarHook } from "../../src/LootJarHook.sol";
import { TokenJar } from "../../src/tjar/TokenJar.sol";
import { MockERC20 } from "../../src/mocks/MockERC20.sol";
import { MultiHopRouter } from "./MultiHopRouter.sol";

/// @title MainnetForkMultiHopTest
/// @notice Atomic two-hop swap on a mainnet fork: PEPE -> WETH -> USDC through two hooked v4 pools.
/// @dev Proves that per-pool transient surcharge/quest data does not collide across hops and that
///      the intermediate token can be netted inside a single PoolManager unlock.
contract MainnetForkMultiHopTest is Test {
    using PoolIdLibrary for PoolKey;

    IPoolManager internal constant MANAGER = IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90);
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 internal constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address internal constant HOOK_ADDRESS = address(0x2AC4);
    uint256 internal constant DEFAULT_FORK_BLOCK = 26_471_480;

    int24 internal constant WETH_USDC_TICK = 196_020;
    int24 internal constant PEPE_WETH_TICK = 0;
    int128 internal constant POOL_B_LIQUIDITY = 1e15;
    int128 internal constant POOL_A_LIQUIDITY = 1e18;
    uint256 internal constant PEPE_IN = 1.2e16;

    LootJarHook internal hook;
    TokenJar internal jar;
    MockERC20 internal pepe;
    PoolModifyLiquidityTest internal modifyRouter;
    MultiHopRouter internal multiHopRouter;

    PoolKey internal keyA; // PEPE/WETH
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
        multiHopRouter = new MultiHopRouter(MANAGER);
        vm.deal(address(modifyRouter), 0);
        vm.deal(address(multiHopRouter), 0);

        pepe = new MockERC20("Pepe", "PEPE", 18);
        pepe.mint(address(this), 100e18);
        deal(address(USDC), address(this), 10_000_000e6);
        deal(address(WETH), address(this), 10_000e18);

        USDC.approve(address(modifyRouter), type(uint256).max);
        WETH.approve(address(modifyRouter), type(uint256).max);
        pepe.approve(address(modifyRouter), type(uint256).max);
        USDC.approve(address(multiHopRouter), type(uint256).max);
        WETH.approve(address(multiHopRouter), type(uint256).max);
        pepe.approve(address(multiHopRouter), type(uint256).max);

        (Currency a0, Currency a1) = address(pepe) < address(WETH)
            ? (Currency.wrap(address(pepe)), Currency.wrap(address(WETH)))
            : (Currency.wrap(address(WETH)), Currency.wrap(address(pepe)));
        keyA = PoolKey({
            currency0: a0,
            currency1: a1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(HOOK_ADDRESS)
        });
        keyB = PoolKey({
            currency0: Currency.wrap(address(USDC)),
            currency1: Currency.wrap(address(WETH)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(HOOK_ADDRESS)
        });

        hook.authorizePool(keyA, curator, 0, 1);
        hook.authorizePool(keyB, curator, 0, 1);
        hook.setWethUsdcPool(keyB);

        MANAGER.initialize(keyA, TickMath.getSqrtPriceAtTick(PEPE_WETH_TICK));
        MANAGER.initialize(keyB, TickMath.getSqrtPriceAtTick(WETH_USDC_TICK));

        modifyRouter.modifyLiquidity(
            keyA,
            ModifyLiquidityParams({
                tickLower: PEPE_WETH_TICK - 600,
                tickUpper: PEPE_WETH_TICK + 600,
                liquidityDelta: POOL_A_LIQUIDITY,
                salt: bytes32(0)
            }),
            ""
        );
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

        uint8 pepeIndex = Currency.unwrap(keyA.currency0) == address(pepe) ? 0 : 1;
        hook.setPoolPricing(keyA, 3, pepeIndex, keyA, Currency.wrap(address(pepe)));
    }

    struct Before {
        uint256 pepe;
        uint256 usdc;
        uint256 weth;
        uint256 jarWeth;
        uint256 jarUsdc;
        uint256 commitments;
    }

    function _before() internal view returns (Before memory b) {
        b.pepe = pepe.balanceOf(address(this));
        b.usdc = USDC.balanceOf(address(this));
        b.weth = WETH.balanceOf(address(this));
        b.jarWeth = WETH.balanceOf(address(jar));
        b.jarUsdc = USDC.balanceOf(address(jar));
        b.commitments = hook.nextCommitmentId();
    }

    function _params() internal view returns (MultiHopRouter.TwoHopParams memory p) {
        bool pepeIsCurrency0 = Currency.unwrap(keyA.currency0) == address(pepe);
        bool wethIsCurrency0B = Currency.unwrap(keyB.currency0) == address(WETH);
        p = MultiHopRouter.TwoHopParams({
            key0: keyA,
            params0: SwapParams({
                zeroForOne: pepeIsCurrency0,
                // PEPE_IN is a test constant far below int256 max.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(PEPE_IN),
                sqrtPriceLimitX96: pepeIsCurrency0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            hookData0: abi.encode(address(this)),
            key1: keyB,
            sqrtPriceLimit1: wethIsCurrency0B ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1,
            hookData1: abi.encode(address(this)),
            intermediate: Currency.wrap(address(WETH)),
            payer: address(this),
            recipient: address(this)
        });
    }

    function test_Fork_MultiHop_PepeWethUsdc_Atomic() public {
        Before memory before = _before();
        (BalanceDelta d0, BalanceDelta d1) = multiHopRouter.swapExactInTwoHops(_params());

        int128 intermediateOut = Currency.wrap(address(WETH)) == keyA.currency0 ? d0.amount0() : d0.amount1();
        int128 usdcOut = Currency.wrap(address(USDC)) == keyB.currency0 ? d1.amount0() : d1.amount1();

        assertGt(intermediateOut, 0, "no WETH from hop 0");
        assertGt(usdcOut, 0, "no USDC from hop 1");
        assertEq(pepe.balanceOf(address(this)), before.pepe - PEPE_IN, "PEPE input not settled");
        assertGt(USDC.balanceOf(address(this)), before.usdc, "USDC output not received");
        assertEq(WETH.balanceOf(address(this)), before.weth, "intermediate WETH leaked");
        assertGt(WETH.balanceOf(address(jar)), before.jarWeth, "hop 0 surcharge missing");
        assertGt(USDC.balanceOf(address(jar)), before.jarUsdc, "hop 1 surcharge missing");
        assertEq(hook.nextCommitmentId(), before.commitments + 2, "both hops should commit");
        assertEq(WETH.balanceOf(address(multiHopRouter)), 0, "router retained WETH");
        assertEq(USDC.balanceOf(address(multiHopRouter)), 0, "router retained USDC");
        assertEq(pepe.balanceOf(address(multiHopRouter)), 0, "router retained PEPE");
    }

    function test_Fork_MultiHop_RevertIsAtomic() public {
        Before memory before = _before();
        MultiHopRouter.TwoHopParams memory p = _params();
        p.key1 = keyB;
        p.key1.tickSpacing = 10; // never authorized/initialized
        p.sqrtPriceLimit1 = TickMath.MAX_SQRT_PRICE - 1;

        vm.expectRevert();
        multiHopRouter.swapExactInTwoHops(p);

        assertEq(pepe.balanceOf(address(this)), before.pepe, "hop 0 was not reverted");
        assertEq(USDC.balanceOf(address(this)), before.usdc, "USDC changed after revert");
    }
}
