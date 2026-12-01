// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Deployers } from "@uniswap/v4-core/test/utils/Deployers.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { PoolModifyLiquidityTest } from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";

import { LootJarHook } from "../src/LootJarHook.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";
import { MockERC20 } from "../src/mocks/MockERC20.sol";

/// @title LootJarTestBase
/// @notice Shared Foundry harness: USDC/WETH pool, 0x2AC4 hook deployment, liquidity and swap helpers.
/// @dev Set `LOOTJAR_FORK=1` together with `MAINNET_RPC_URL` to run the same suite against a
///      pinned mainnet fork using the canonical USDC/WETH tokens and the live v4 PoolManager.
abstract contract LootJarTestBase is Deployers {
    using PoolIdLibrary for PoolKey;

    uint128 internal constant THIRTY_USDC = 30_000_000;
    uint128 internal constant QUALIFYING_SWAP = 31_000_000;
    int256 internal constant BASE_LIQUIDITY = 1_000_000_000_000;

    IERC20 internal constant MAINNET_USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 internal constant MAINNET_WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address internal constant MAINNET_POOL_MANAGER = 0x000000000004444c5dc75cB358380D2e3dE08A90;
    uint256 internal constant DEFAULT_FORK_BLOCK = 26_471_480;

    LootJarHook internal hook;
    TokenJar internal jar;
    IERC20 internal usdcToken;
    IERC20 internal wethToken;

    Currency internal usdc;
    Currency internal weth;

    PoolId internal poolId;

    bool internal forkMode;

    address internal curator = makeAddr("curator");
    address internal trader = makeAddr("trader");
    address internal attacker = makeAddr("attacker");

    function setUp() public virtual {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (vm.envOr("LOOTJAR_FORK", uint256(0)) != 0) {
            require(bytes(rpc).length != 0, "LOOTJAR_FORK requires MAINNET_RPC_URL");
            _setUpFork(rpc);
        } else {
            _setUpLocal();
        }
    }

    function _setUpLocal() private {
        deployFreshManagerAndRouters();

        usdcToken = IERC20(address(new MockERC20("USD Coin", "USDC", 6)));
        wethToken = IERC20(address(new MockERC20("Wrapped Ether", "WETH", 18)));

        _setUpPool();
    }

    function _setUpFork(string memory rpc) private {
        vm.createSelectFork(rpc, vm.envOr("MAINNET_FORK_BLOCK", DEFAULT_FORK_BLOCK));
        forkMode = true;

        manager = IPoolManager(MAINNET_POOL_MANAGER);
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);
        // Deterministic deployment addresses may already hold wei on mainnet; clear it so the
        // routers do not try to refund third-party ETH to this test contract.
        vm.deal(address(swapRouter), 0);
        vm.deal(address(modifyLiquidityRouter), 0);

        usdcToken = MAINNET_USDC;
        wethToken = MAINNET_WETH;

        _setUpPool();
    }

    function _setUpPool() private {
        usdc = Currency.wrap(address(usdcToken));
        weth = Currency.wrap(address(wethToken));

        (Currency currency0, Currency currency1) = address(usdcToken) < address(wethToken) ? (usdc, weth) : (weth, usdc);

        jar = new TokenJar(address(this));

        uint160 flags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
                | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );

        address hookAddress = address(flags);
        deployCodeTo(
            "LootJarHook.sol:LootJarHook", abi.encode(manager, jar, address(this), usdc, THIRTY_USDC), hookAddress
        );
        hook = LootJarHook(hookAddress);

        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        poolId = key.toId();

        hook.authorizePool(key, curator, 0, 1);
        manager.initialize(key, SQRT_PRICE_1_1);

        _mintAndApprove(address(this));
        _mintAndApprove(trader);

        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600, liquidityDelta: BASE_LIQUIDITY, salt: bytes32(0)
            }),
            ""
        );
    }

    function _mintUsdc(address to, uint256 amount) internal {
        if (forkMode) {
            deal(address(usdcToken), to, usdcToken.balanceOf(to) + amount);
        } else {
            MockERC20(address(usdcToken)).mint(to, amount);
        }
    }

    function _mintWeth(address to, uint256 amount) internal {
        if (forkMode) {
            deal(address(wethToken), to, wethToken.balanceOf(to) + amount);
        } else {
            MockERC20(address(wethToken)).mint(to, amount);
        }
    }

    function _mintAndApprove(address account) internal {
        _mintUsdc(account, 1_000_000e6);
        _mintWeth(account, 1_000_000e18);

        vm.startPrank(account);
        usdcToken.approve(address(swapRouter), type(uint256).max);
        wethToken.approve(address(swapRouter), type(uint256).max);
        usdcToken.approve(address(modifyLiquidityRouter), type(uint256).max);
        wethToken.approve(address(modifyLiquidityRouter), type(uint256).max);
        vm.stopPrank();
    }

    function _swap(address who, bool zeroForOne, int256 amountSpecified, bytes memory hookData)
        internal
        returns (BalanceDelta delta)
    {
        vm.prank(who, who);
        delta = swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amountSpecified,
                sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            hookData
        );
    }

    function _swapWethForUsdc(address who, uint256 wethAmount, bytes memory hookData) internal returns (BalanceDelta) {
        bool wethIsCurrency0 = Currency.unwrap(weth) == Currency.unwrap(key.currency0);
        // Test amounts are far below int256 max.
        // forge-lint: disable-next-line(unsafe-typecast)
        return _swap(who, wethIsCurrency0, -int256(wethAmount), hookData);
    }

    function _swapUsdcForWeth(address who, uint256 usdcAmount, bytes memory hookData) internal returns (BalanceDelta) {
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);
        // Test amounts are far below int256 max.
        // forge-lint: disable-next-line(unsafe-typecast)
        return _swap(who, usdcIsCurrency0, -int256(usdcAmount), hookData);
    }

    function _userData(address user) internal pure returns (bytes memory) {
        return abi.encode(user);
    }

    /// @dev Stack-safe field accessors replacing the removed convenience ABI getters.
    function _poolAuthorized(PoolId id) internal view returns (bool v) {
        (v,,,,,,,,,) = hook.poolConfigs(id);
    }

    function _poolCurator(PoolId id) internal view returns (address v) {
        (, v,,,,,,,,) = hook.poolConfigs(id);
    }

    function _poolTargetTick(PoolId id) internal view returns (int24 v) {
        (,, v,,,,,,,) = hook.poolConfigs(id);
    }

    function _poolPricingTier(PoolId id) internal view returns (uint8 v) {
        (,,,, v,,,,,) = hook.poolConfigs(id);
    }

    function _poolMinQualifyingSwap(PoolId id) internal view returns (uint128 v) {
        (,,,,,, v,,,) = hook.poolConfigs(id);
    }

    function _poolLockBlocks(PoolId id) internal view returns (uint32 v) {
        (,,,,,,,, v,) = hook.poolConfigs(id);
    }

    function _commitmentThreshold(uint256 id) internal view returns (uint16 v) {
        (,,, v,,,,,) = hook.rollCommitments(id);
    }

    function _commitmentBlock(uint256 id) internal view returns (uint48 v) {
        (,, v,,,,,,) = hook.rollCommitments(id);
    }

    function _commitmentClaimed(uint256 id) internal view returns (bool v) {
        (,,,,, v,,,) = hook.rollCommitments(id);
    }
}
