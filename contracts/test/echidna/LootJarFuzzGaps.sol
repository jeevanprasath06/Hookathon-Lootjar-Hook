// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarEchidna, LootJarEchidnaActor } from "./LootJarEchidna.sol";
import { MockERC20 } from "../../src/mocks/MockERC20.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { PoolConfig } from "../../src/interfaces/ILootJarHook.sol";

/// @notice Tier 2 trader: DAI/WETH target against a DAI/USDC benchmark.
contract LootJarTier2Actor {
    MockERC20 public immutable dai;
    MockERC20 public immutable weth;
    PoolSwapTest public immutable swapRouter;
    PoolKey public key;
    address public immutable hook;

    uint160 internal constant MIN_LIMIT = TickMath.MIN_SQRT_PRICE + 1;
    uint160 internal constant MAX_LIMIT = TickMath.MAX_SQRT_PRICE - 1;

    constructor(MockERC20 _dai, MockERC20 _weth, PoolSwapTest _router, PoolKey memory _key, address _hook) {
        dai = _dai;
        weth = _weth;
        swapRouter = _router;
        key = _key;
        hook = _hook;
        _dai.approve(address(_router), type(uint256).max);
        _weth.approve(address(_router), type(uint256).max);
    }

    function swapDaiForWeth(uint256 amount) external {
        _swap(Currency.unwrap(key.currency0) == address(dai), amount);
    }

    function swapWethForDai(uint256 amount) external {
        _swap(Currency.unwrap(key.currency0) == address(weth), amount);
    }

    function _swap(bool zeroForOne, uint256 amount) private {
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                // Bounded test amount far below int256 max.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: zeroForOne ? MIN_LIMIT : MAX_LIMIT
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            abi.encode(address(this))
        );
    }
}

/// @notice Additional stateful coverage for shallow-pool tax and pool isolation.
/// @dev Separate from the original harness so neither production contracts nor existing tests change.
contract LootJarFuzzGaps is LootJarEchidna {
    using PoolIdLibrary for PoolKey;

    PoolKey public shallowKey;
    PoolId public shallowId;
    LootJarEchidnaActor public shallowActor;
    bool private shallowReady;
    bool public gapViolation;
    uint256 public successfulShallowSwaps;
    uint256 public rejectedShallowSwaps;

    MockERC20 public dai;
    PoolKey public tier2Key;
    PoolId public tier2Id;
    LootJarTier2Actor public tier2Actor;
    bool private tier2Ready;
    bool public tier2Violation;
    uint256 public tier2Checks;

    function setupShallow() public {
        if (shallowReady) return;
        setup();
        shallowReady = true;
        shallowKey = PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: key.fee,
            tickSpacing: 10,
            hooks: IHooks(address(this))
        });
        shallowId = shallowKey.toId();
        this.authorizePool(shallowKey, curator, 0, 1);
        poolManager.initialize(shallowKey, SQRT_PRICE_1_1);
        uint256 originalUsdc = usdcToken.balanceOf(address(this));
        uint256 originalWeth = wethToken.balanceOf(address(this));
        usdcToken.mint(address(this), 1_000_000e6);
        wethToken.mint(address(this), 1_000_000e18);
        modifyRouter.modifyLiquidity(
            shallowKey,
            ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600, liquidityDelta: 10_000_000_000, salt: bytes32(0)
            }),
            ""
        );
        shallowActor =
            new LootJarEchidnaActor(usdcToken, wethToken, swapRouter, modifyRouter, shallowKey, address(this));
        require(usdcToken.transfer(address(shallowActor), usdcToken.balanceOf(address(this)) - originalUsdc));
        require(wethToken.transfer(address(shallowActor), wethToken.balanceOf(address(this)) - originalWeth));
        wethToken.mint(address(shallowActor), 1_000e18);
        this.syncUsdc();
    }

    /// @notice One-time Tier 2 fixture: DAI/WETH target, DAI/USDC benchmark.
    function setupTier2() public {
        if (tier2Ready) return;
        setupShallow();
        tier2Ready = true;

        dai = new MockERC20("Dai", "DAI", 18);
        dai.mint(address(this), 1_000_000e18);
        usdcToken.mint(address(this), 1_000_000e6);
        wethToken.mint(address(this), 1_000_000e18);
        dai.approve(address(modifyRouter), type(uint256).max);
        usdcToken.approve(address(modifyRouter), type(uint256).max);
        wethToken.approve(address(modifyRouter), type(uint256).max);

        (Currency t0, Currency t1) = address(dai) < address(wethToken)
            ? (Currency.wrap(address(dai)), Currency.wrap(address(wethToken)))
            : (Currency.wrap(address(wethToken)), Currency.wrap(address(dai)));
        bool daiIsTarget0 = Currency.unwrap(t0) == address(dai);
        int24 targetTick = daiIsTarget0 ? int24(-80_280) : int24(80_280);
        tier2Key = PoolKey({
            currency0: t0,
            currency1: t1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(this))
        });
        tier2Id = tier2Key.toId();
        this.authorizePool(tier2Key, curator, 0, 1);
        poolManager.initialize(tier2Key, TickMath.getSqrtPriceAtTick(targetTick));
        modifyRouter.modifyLiquidity(
            tier2Key,
            ModifyLiquidityParams({
                tickLower: targetTick - 6_000,
                tickUpper: targetTick + 6_000,
                liquidityDelta: 1e18,
                salt: bytes32(uint256(0x7202))
            }),
            ""
        );

        (Currency b0, Currency b1) = address(dai) < address(usdcToken)
            ? (Currency.wrap(address(dai)), Currency.wrap(address(usdcToken)))
            : (Currency.wrap(address(usdcToken)), Currency.wrap(address(dai)));
        bool daiIsBench0 = Currency.unwrap(b0) == address(dai);
        int24 benchTick = daiIsBench0 ? int24(-276_000) : int24(276_000);
        PoolKey memory bench = PoolKey({
            currency0: b0, currency1: b1, fee: LPFeeLibrary.DYNAMIC_FEE_FLAG, tickSpacing: 60, hooks: IHooks(address(0))
        });
        poolManager.initialize(bench, TickMath.getSqrtPriceAtTick(benchTick));
        modifyRouter.modifyLiquidity(
            bench,
            ModifyLiquidityParams({
                tickLower: benchTick - 6_000,
                tickUpper: benchTick + 6_000,
                liquidityDelta: 1e14,
                salt: bytes32(uint256(0x7203))
            }),
            ""
        );
        uint8 baseIndex = daiIsBench0 ? 0 : 1;
        this.setPoolPricing(tier2Key, 2, baseIndex, bench, Currency.wrap(address(dai)));

        tier2Actor = new LootJarTier2Actor(dai, wethToken, swapRouter, tier2Key, address(this));
        dai.mint(address(tier2Actor), 1_000_000e18);
        wethToken.mint(address(tier2Actor), 1_000e18);

        uint256 usdcLeft = usdcToken.balanceOf(address(this));
        uint256 wethLeft = wethToken.balanceOf(address(this));
        uint256 daiLeft = dai.balanceOf(address(this));
        if (usdcLeft > 0) require(usdcToken.transfer(address(tier2Actor), usdcLeft));
        if (wethLeft > 0) require(wethToken.transfer(address(tier2Actor), wethLeft));
        if (daiLeft > 0) require(dai.transfer(address(tier2Actor), daiLeft));
        this.syncUsdc();
    }

    /// @notice SP-05: both directions on a Tier 2 pool must advance volume and collect tax.
    function tier2Swap(uint256 seed, bool daiIn) external {
        setupTier2();
        uint64 beforeBlock = poolDecayState[tier2Id].lastBlockNumber;
        uint128 beforeVolume = poolDecayState[tier2Id].blockVolume;
        uint256 jarBefore = dai.balanceOf(address(tokenJar)) + wethToken.balanceOf(address(tokenJar));
        bool succeeded;
        if (daiIn) {
            try tier2Actor.swapDaiForWeth(1e18 + seed % 5e18) {
                succeeded = true;
            } catch { }
        } else {
            try tier2Actor.swapWethForDai(1e12 + seed % 1e15) {
                succeeded = true;
            } catch { }
        }
        if (!succeeded) return;
        tier2Checks++;
        uint64 afterBlock = poolDecayState[tier2Id].lastBlockNumber;
        uint128 afterVolume = poolDecayState[tier2Id].blockVolume;
        uint256 jarAfter = dai.balanceOf(address(tokenJar)) + wethToken.balanceOf(address(tokenJar));
        if (afterBlock != block.number || afterVolume == 0 || jarAfter <= jarBefore) tier2Violation = true;
        if (afterBlock == beforeBlock && afterVolume <= beforeVolume) tier2Violation = true;
    }

    /// @dev Enforce behavioral checks only on successful swaps; rejected actions are counted.
    function shallowSwap(uint256 seed, bool usdcIn) external {
        setupShallow();
        (uint64 shallowBlock, uint128 shallowVolume,) = this.poolDecayState(shallowId);
        (uint64 deepBlock, uint128 deepVolume, uint64 deepTime) = this.poolDecayState(poolId);
        uint256 commitments = nextCommitmentId;
        uint256 jarBalance = usdcToken.balanceOf(address(tokenJar)) + wethToken.balanceOf(address(tokenJar));
        uint256 amount = 31e6 + seed % 10e6;
        bool succeeded;
        if (usdcIn) {
            try shallowActor.swapUsdcForWeth(amount) {
                succeeded = true;
            } catch { }
        } else {
            try shallowActor.swapWethForUsdc(amount) {
                succeeded = true;
            } catch { }
        }
        if (!succeeded) {
            rejectedShallowSwaps++;
            return;
        }
        successfulShallowSwaps++;
        (uint64 afterBlock, uint128 afterVolume,) = this.poolDecayState(shallowId);
        (uint64 otherBlock, uint128 otherVolume, uint64 otherTime) = this.poolDecayState(poolId);
        uint128 previousVolume = shallowBlock == block.number ? shallowVolume : 0;
        if (afterBlock != block.number || afterVolume <= previousVolume || nextCommitmentId != commitments) {
            gapViolation = true;
        }
        if (deepBlock != otherBlock || deepVolume != otherVolume || deepTime != otherTime) gapViolation = true;
        // This conservative bound is far below the decay scale, so a successful non-dust swap
        // must collect a positive surcharge in one of the pool currencies.
        if (
            previousVolume < 100_000_000
                && usdcToken.balanceOf(address(tokenJar)) + wethToken.balanceOf(address(tokenJar)) <= jarBalance
        ) gapViolation = true;
    }

    function echidna_shallow_tax_and_pool_isolation() external view returns (bool) {
        return !gapViolation;
    }

    /// @notice Pity can never exceed the canonical 20-point cap.
    function echidna_pity_cap() external view returns (bool) {
        return userStreaks[address(actor)].pityPoints <= PITY_CAP;
    }

    /// @notice Every authorized pool keeps a valid lock, pricing tier, and reward gate.
    function echidna_pool_config_bounds() external view returns (bool) {
        PoolConfig memory cfg = poolConfigs[poolId];
        if (!cfg.authorized) return true;
        return
            cfg.lockBlocks >= 1 && cfg.lockBlocks <= MAX_LOCK_BLOCKS && cfg.pricingTier <= 3
                && cfg.minQualifyingSwap > 0;
    }

    /// @notice Both Tier 2 swap directions must advance volume and collect tax.
    function echidna_tier2_both_directions_taxed() external view returns (bool) {
        return !tier2Violation;
    }
}
