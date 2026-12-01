// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { MockERC20 } from "../src/mocks/MockERC20.sol";
import { PricingLib } from "../src/libraries/PricingLib.sol";
import { LootJarConstants } from "../src/interfaces/ILootJarHook.sol";

/// @title LootPricingTest
/// @notice Verifies liquidity-gated valuation and wash-trade disqualification.
contract LootPricingTest is LootJarTestBase {
    MockERC20 internal pepe;
    MockERC20 internal doge;
    PoolKey internal exoticKey;

    function setUp() public override {
        super.setUp();

        pepe = new MockERC20("Pepe", "PEPE", 18);
        doge = new MockERC20("Doge", "DOGE", 18);

        (Currency c0, Currency c1) = address(pepe) < address(doge)
            ? (Currency.wrap(address(pepe)), Currency.wrap(address(doge)))
            : (Currency.wrap(address(doge)), Currency.wrap(address(pepe)));

        exoticKey = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });

        hook.authorizePool(exoticKey, curator, 0, 1);
        manager.initialize(exoticKey, SQRT_PRICE_1_1);

        pepe.mint(address(this), 1_000_000_000e18);
        doge.mint(address(this), 1_000_000_000e18);
        pepe.mint(trader, 1_000_000_000e18);
        doge.mint(trader, 1_000_000_000e18);

        pepe.approve(address(modifyLiquidityRouter), type(uint256).max);
        doge.approve(address(modifyLiquidityRouter), type(uint256).max);

        vm.startPrank(trader);
        pepe.approve(address(swapRouter), type(uint256).max);
        doge.approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();

        modifyLiquidityRouter.modifyLiquidity(
            exoticKey,
            ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600, liquidityDelta: BASE_LIQUIDITY, salt: bytes32(0)
            }),
            ""
        );
    }

    function test_ClassifyDirectAndDisqualified() public view {
        (uint8 directTier,) = PricingLib.classify(key, usdc);
        assertEq(directTier, LootJarConstants.TIER_DIRECT_USD);

        (uint8 exoticTier,) = PricingLib.classify(exoticKey, usdc);
        assertEq(exoticTier, LootJarConstants.TIER_DISQUALIFIED);
    }

    /// @notice An unanchored PEPE/DOGE pool executes but earns zero volume, pity, XP and rolls.
    function test_UnanchoredExoticPoolYieldsZeroNotional() public {
        uint256 commitmentsBefore = hook.nextCommitmentId();
        bool pepeIsCurrency0 = address(pepe) < address(doge);

        vm.prank(trader, trader);
        swapRouter.swap(exoticKey, _exoticSwapParams(pepeIsCurrency0), _settings(), _userData(trader));

        assertEq(hook.nextCommitmentId(), commitmentsBefore, "exotic swap committed a roll");
        (uint16 pity, uint32 streak,,, uint128 xp) = hook.userProfiles(trader);
        assertEq(pity, 0, "exotic swap accrued pity");
        assertEq(streak, 0, "exotic swap advanced streak");
        assertEq(xp, 0, "exotic swap accrued XP");
        assertEq(hook.claimableUsdc(trader), 0, "exotic swap earned cash");

        (uint128 volume) = _exoticVolume();
        assertEq(volume, 0, "exotic volume was not disqualified");

        assertEq(pepe.balanceOf(address(jar)), 0, "jar received PEPE");
        assertEq(doge.balanceOf(address(jar)), 0, "jar received DOGE");
    }

    /// @notice A direct USDC pool below the active-liquidity floor is treated as disqualified.
    function test_ShallowDirectUsdcPoolPaysTaxButYieldsNoReward() public {
        PoolKey memory shallow = PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 10,
            hooks: IHooks(address(hook))
        });
        hook.authorizePool(shallow, curator, 0, 1);
        manager.initialize(shallow, SQRT_PRICE_1_1);

        modifyLiquidityRouter.modifyLiquidity(
            shallow,
            ModifyLiquidityParams({
                tickLower: -600,
                tickUpper: 600,
                liquidityDelta: 10_000_000_000, // 1e10 < MIN_BENCHMARK_LIQUIDITY (1e11)
                salt: bytes32(0)
            }),
            ""
        );

        uint256 commitmentsBefore = hook.nextCommitmentId();
        bool wethIsCurrency0 = Currency.unwrap(weth) == Currency.unwrap(shallow.currency0);

        vm.prank(trader, trader);
        swapRouter.swap(
            shallow,
            SwapParams({
                zeroForOne: wethIsCurrency0,
                amountSpecified: -31_000_000,
                sqrtPriceLimitX96: wethIsCurrency0 ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            _settings(),
            _userData(trader)
        );

        (, uint128 volume,) = hook.poolDecayState(shallow.toId());
        assertGt(volume, 0, "shallow pool did not advance tax volume");
        assertEq(hook.nextCommitmentId(), commitmentsBefore, "shallow pool committed a roll");
    }

    /// @notice A direct USDC pool does accrue volume and commits a roll.
    function test_DirectUsdcPoolQualifies() public {
        vm.roll(block.number + 1);
        uint256 commitmentsBefore = hook.nextCommitmentId();

        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        assertEq(hook.nextCommitmentId(), commitmentsBefore + 1, "USDC pool did not qualify");
        (uint128 volume) = _directVolume();
        assertGt(volume, 0, "direct USDC volume not recorded");
    }

    function _exoticSwapParams(bool pepeIsCurrency0) internal pure returns (SwapParams memory) {
        return SwapParams({
            zeroForOne: pepeIsCurrency0,
            amountSpecified: -1_000_000e18,
            sqrtPriceLimitX96: pepeIsCurrency0 ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
        });
    }

    function _settings() internal pure returns (PoolSwapTest.TestSettings memory) {
        return PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false });
    }

    function _exoticVolume() internal view returns (uint128 volume) {
        (, volume,) = hook.poolDecayState(exoticKey.toId());
    }

    function _directVolume() internal view returns (uint128 volume) {
        (, volume,) = hook.poolDecayState(poolId);
    }
}
