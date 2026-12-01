// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarHook } from "../../src/LootJarHook.sol";
import { TokenJar } from "../../src/tjar/TokenJar.sol";
import { MockERC20 } from "../../src/mocks/MockERC20.sol";
import { ILootJarHook, UserStreak } from "../../src/interfaces/ILootJarHook.sol";
import { ITokenJar } from "../../src/interfaces/ITokenJar.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolManager } from "@uniswap/v4-core/src/PoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { PoolModifyLiquidityTest } from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";

/// @notice Separate trader actor so the hook address never holds trader funds.
contract LootJarEchidnaActor {
    MockERC20 public immutable usdc;
    MockERC20 public immutable weth;
    PoolSwapTest public immutable swapRouter;
    PoolModifyLiquidityTest public immutable modifyRouter;
    PoolKey public key;
    address public immutable hook;

    uint160 internal constant MIN_LIMIT = TickMath.MIN_SQRT_PRICE + 1;
    uint160 internal constant MAX_LIMIT = TickMath.MAX_SQRT_PRICE - 1;

    constructor(
        MockERC20 _usdc,
        MockERC20 _weth,
        PoolSwapTest _swapRouter,
        PoolModifyLiquidityTest _modifyRouter,
        PoolKey memory _key,
        address _hook
    ) {
        usdc = _usdc;
        weth = _weth;
        swapRouter = _swapRouter;
        modifyRouter = _modifyRouter;
        key = _key;
        hook = _hook;

        _usdc.approve(address(_swapRouter), type(uint256).max);
        _weth.approve(address(_swapRouter), type(uint256).max);
        _usdc.approve(address(_modifyRouter), type(uint256).max);
        _weth.approve(address(_modifyRouter), type(uint256).max);
    }

    function swapUsdcForWeth(uint256 amount) external {
        _swap(Currency.unwrap(key.currency0) == address(usdc), amount);
    }

    function swapWethForUsdc(uint256 amount) external {
        _swap(Currency.unwrap(key.currency0) == address(weth), amount);
    }

    function swapUsdcForWethFor(uint256 amount, address user) external {
        _swapFor(Currency.unwrap(key.currency0) == address(usdc), amount, user);
    }

    function swapWethForUsdcFor(uint256 amount, address user) external {
        _swapFor(Currency.unwrap(key.currency0) == address(weth), amount, user);
    }

    function addLiquidity(uint256 saltSeed) external {
        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600, liquidityDelta: int256(1e9), salt: bytes32(saltSeed)
            }),
            ""
        );
    }

    function removeLiquidity(uint256 saltSeed) external {
        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600, liquidityDelta: -int256(1e9), salt: bytes32(saltSeed)
            }),
            ""
        );
    }

    function claim() external {
        ILootJarHook(hook).claimUsdc();
    }

    function _swap(bool zeroForOne, uint256 amount) private {
        _swapFor(zeroForOne, amount, address(this));
    }

    function _swapFor(bool zeroForOne, uint256 amount, address user) private {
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
            abi.encode(user)
        );
    }
}

/// @title LootJarEchidna
/// @notice Stateful Echidna harness for the LootJar hook, vault accounting, gacha commits and anti-JIT.
/// @dev Deployed at 0x2AC4 by Echidna so the inherited hook satisfies its address-flag invariant.
contract LootJarEchidna is LootJarHook {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant SQRT_PRICE_1_1 = 1 << 96;
    int256 internal constant BASE_LIQUIDITY = 1e12;
    uint128 internal constant QUALIFYING_SWAP = 30_000_000;

    MockERC20 public usdcToken;
    MockERC20 public wethToken;
    PoolSwapTest public swapRouter;
    PoolModifyLiquidityTest public modifyRouter;
    LootJarEchidnaActor public actor;
    LootJarEchidnaActor public victim;

    bool public taxBasisViolation;
    uint256 public taxBasisChecks;
    bool public jitViolation;
    uint256 public jitBlocked;
    bool public commitWindowViolation;
    uint256 public commitWindowChecks;
    bool public streakAuthViolation;
    uint256 public streakAuthChecks;
    uint64 public twapSeedTimestamp;

    PoolKey public key;
    PoolId public poolId;
    address public curator;

    bool private _initialized;

    receive() external payable { }

    constructor()
        LootJarHook(
            IPoolManager(address(new PoolManager(address(this)))),
            ITokenJar(address(new TokenJar(address(this)))),
            address(this),
            Currency.wrap(address(new MockERC20("USD Coin", "USDC", 6))),
            QUALIFYING_SWAP
        )
    {
        usdcToken = MockERC20(Currency.unwrap(usdc));
        wethToken = new MockERC20("Wrapped Ether", "WETH", 18);
        swapRouter = new PoolSwapTest(poolManager);
        modifyRouter = new PoolModifyLiquidityTest(poolManager);

        (Currency c0, Currency c1) = address(usdcToken) < address(wethToken)
            ? (Currency.wrap(address(usdcToken)), Currency.wrap(address(wethToken)))
            : (Currency.wrap(address(wethToken)), Currency.wrap(address(usdcToken)));

        key = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(this))
        });
        poolId = key.toId();
        curator = address(this);

        actor = new LootJarEchidnaActor(usdcToken, wethToken, swapRouter, modifyRouter, key, address(this));
        victim = new LootJarEchidnaActor(usdcToken, wethToken, swapRouter, modifyRouter, key, address(this));
        usdcToken.mint(address(actor), 100_000_000e6);
        wethToken.mint(address(actor), 100_000e18);
        usdcToken.mint(address(victim), 10_000_000e6);
        wethToken.mint(address(victim), 10_000e18);
    }

    /// @notice One-time fixture setup; safe to call from any action because it is idempotent.
    function setup() public {
        if (_initialized) return;
        _initialized = true;

        usdcToken.mint(address(this), 1_000_000e6);
        wethToken.mint(address(this), 1_000_000e18);
        usdcToken.approve(address(modifyRouter), type(uint256).max);
        wethToken.approve(address(modifyRouter), type(uint256).max);

        this.authorizePool(key, curator, 0, 1);
        poolManager.initialize(key, SQRT_PRICE_1_1);
        twapSeedTimestamp = uint64(block.timestamp);
        // Lock the jar releaser so the TokenJar latch is exercised by the campaign.
        TokenJar(address(tokenJar)).setReleaser(address(0xBEEF));
        modifyRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600, liquidityDelta: BASE_LIQUIDITY, salt: bytes32(0)
            }),
            ""
        );

        // The hook must not hold trader funds. Move all leftovers to the actor, then sync any dust.
        uint256 usdcLeft = usdcToken.balanceOf(address(this));
        uint256 wethLeft = wethToken.balanceOf(address(this));
        if (usdcLeft > 0) require(usdcToken.transfer(address(actor), usdcLeft), "USDC transfer");
        if (wethLeft > 0) require(wethToken.transfer(address(actor), wethLeft), "WETH transfer");
        this.syncUsdc();
    }

    function _ensureSetup() private {
        if (!_initialized) setup();
    }

    // --------------------------------------------------------------------------------------
    // Bounded actions
    // --------------------------------------------------------------------------------------

    function swapUsdcForWeth(uint256 seed) external {
        _ensureSetup();
        uint256 amount = 1e6 + (seed % 100e6);
        try actor.swapUsdcForWeth(amount) { } catch { }
    }

    function swapWethForUsdc(uint256 seed) external {
        _ensureSetup();
        uint256 amount = 1e6 + (seed % 100e6);
        try actor.swapWethForUsdc(amount) { } catch { }
    }

    function addLiquidity(uint256 seed) external {
        _ensureSetup();
        try actor.addLiquidity(seed % 8) { } catch { }
    }

    function removeLiquidity(uint256 seed) external {
        _ensureSetup();
        try actor.removeLiquidity(seed % 8) { } catch { }
    }

    function sync() external {
        _ensureSetup();
        this.syncUsdc();
    }

    /// @dev Mints USDC directly to the hook, simulating a TJAR sweep or direct donation.
    function donateUsdc(uint256 seed) external {
        _ensureSetup();
        uint256 amount = 1e6 + (seed % 1e9);
        usdcToken.mint(address(this), amount);
        this.syncUsdc();
    }

    function donateReserve(uint256 seed) external {
        _ensureSetup();
        uint256 reserve = curatedLpReserveUsdc;
        if (reserve == 0) return;
        uint256 amount = 1 + (seed % reserve);
        try this.donateLpReserve(key, amount) { } catch { }
    }

    function claim() external {
        _ensureSetup();
        try actor.claim() { } catch { }
    }

    function claimRollAction(uint256 seed) external {
        _ensureSetup();
        uint256 next = nextCommitmentId;
        if (next == 0) return;
        uint256 id = seed % next;
        try this.claimRoll(id) { } catch { }
    }

    function setTargetTickAction(uint256 seed) external {
        _ensureSetup();
        // forge-lint: disable-next-line(unsafe-typecast)
        int24 target = int24(int256(seed % 1_001)) - 500;
        try this.setTargetTick(poolId, target) { } catch { }
    }

    function refillActor() external {
        usdcToken.mint(address(actor), 1_000_000e6);
        wethToken.mint(address(actor), 1_000e18);
    }

    // --------------------------------------------------------------------------------------
    // Fizz coverage actions
    // --------------------------------------------------------------------------------------

    /// @notice SP-04: a successful deep-pool swap must advance the tax volume and jar balance.
    function taxBasisSwap(uint256 seed) external {
        _ensureSetup();
        uint128 beforeVolume = poolDecayState[poolId].blockVolume;
        uint64 beforeBlock = poolDecayState[poolId].lastBlockNumber;
        uint256 jarBefore = wethToken.balanceOf(address(tokenJar)) + usdcToken.balanceOf(address(tokenJar));
        uint256 amount = 31e6 + (seed % 50e6);

        try actor.swapUsdcForWeth(amount) {
            taxBasisChecks++;
            uint64 afterBlock = poolDecayState[poolId].lastBlockNumber;
            uint128 afterVolume = poolDecayState[poolId].blockVolume;
            uint256 jarAfter = wethToken.balanceOf(address(tokenJar)) + usdcToken.balanceOf(address(tokenJar));
            if (afterBlock != block.number || afterVolume == 0 || jarAfter <= jarBefore) taxBasisViolation = true;
            if (afterBlock == beforeBlock && afterVolume <= beforeVolume) taxBasisViolation = true;
        } catch { }
    }

    /// @notice SP-06: add and remove in the same transaction must hit the anti-JIT lock.
    function jitAddRemove(uint256 seed) external {
        _ensureSetup();
        uint256 salt = seed % 8;
        try actor.addLiquidity(salt) {
            try actor.removeLiquidity(salt) {
                jitViolation = true;
            } catch {
                jitBlocked++;
            }
        } catch { }
    }

    /// @notice SP-07: a commitment cannot be claimed in its commit block.
    function commitAndSameBlockClaim(uint256 seed) external {
        _ensureSetup();
        uint256 next = nextCommitmentId;
        try actor.swapUsdcForWeth(31e6 + (seed % 50e6)) {
            if (nextCommitmentId > next) {
                commitWindowChecks++;
                try this.claimRoll(next) {
                    commitWindowViolation = true;
                } catch { }
            }
        } catch { }
    }

    /// @notice SP-08: seed or advance the victim's streak.
    function victimSwap(uint256 seed) external {
        _ensureSetup();
        try victim.swapUsdcForWeth(31e6 + (seed % 50e6)) { } catch { }
    }

    /// @notice SP-08: a third party cannot wipe an expired victim streak.
    function thirdPartySwapForVictim(uint256 seed) external {
        _ensureSetup();
        UserStreak memory before = userStreaks[address(victim)];
        try actor.swapUsdcForWethFor(31e6 + (seed % 50e6), address(victim)) {
            UserStreak memory afterStreak = userStreaks[address(victim)];
            // The fuzz property intentionally uses the chain timestamp to model an expired streak.
            // forge-lint: disable-next-line(block-timestamp)
            if (before.lastActiveTimestamp != 0 && block.timestamp > uint256(before.lastActiveTimestamp) + 2 days) {
                streakAuthChecks++;
                if (
                    afterStreak.currentStreak != before.currentStreak || afterStreak.pityPoints != before.pityPoints
                        || afterStreak.lastActiveTimestamp != before.lastActiveTimestamp
                ) {
                    streakAuthViolation = true;
                }
            }
        } catch { }
    }

    // --------------------------------------------------------------------------------------
    // Properties
    // --------------------------------------------------------------------------------------

    function echidna_vault_identity() public view returns (bool) {
        uint256 outflows = totalUsdcPaidOut + totalUsdcDonated;
        if (totalUsdcReceived < outflows) return false;
        uint256 accounted = lootVaultUsdc + curatedLpReserveUsdc + reservedForClaims;
        return accounted == totalUsdcReceived - outflows && usdcToken.balanceOf(address(this)) == accounted;
    }

    function echidna_split_bounds() public view returns (bool) {
        if (totalUsdcReceived == 0) return true;
        uint256 vaultSide = lootVaultUsdc + reservedForClaims + totalUsdcPaidOut;
        uint256 lpSide = curatedLpReserveUsdc + totalUsdcDonated;
        return vaultSide <= (totalUsdcReceived * 7_000) / 10_000 && lpSide >= (totalUsdcReceived * 3_000) / 10_000;
    }

    function echidna_reserved_solvent() public view returns (bool) {
        uint256 claimable = claimableUsdc[address(actor)];
        return claimable <= reservedForClaims && reservedForClaims <= usdcToken.balanceOf(address(this));
    }

    function echidna_router_clean() public view returns (bool) {
        return usdcToken.balanceOf(address(swapRouter)) == 0 && wethToken.balanceOf(address(swapRouter)) == 0
            && usdcToken.balanceOf(address(modifyRouter)) == 0 && wethToken.balanceOf(address(modifyRouter)) == 0;
    }

    function echidna_pool_authorized() public view returns (bool) {
        return !_initialized || poolConfigs[poolId].authorized;
    }

    function echidna_tax_basis_advances() public view returns (bool) {
        return !taxBasisViolation;
    }

    function echidna_jit_same_block_blocked() public view returns (bool) {
        return !jitViolation;
    }

    function echidna_commit_window_same_block_blocked() public view returns (bool) {
        return !commitWindowViolation;
    }

    function echidna_streak_auth() public view returns (bool) {
        return !streakAuthViolation;
    }

    /// @notice The 30-minute TWAP gate must not open before the full window.
    function echidna_twap_gate() public view returns (bool) {
        if (!this.hasTwapWindow(poolId)) return true;
        // The property intentionally compares against the chain timestamp.
        // forge-lint: disable-next-line(block-timestamp)
        return block.timestamp >= uint256(twapSeedTimestamp) + uint256(TWAP_PERIOD);
    }

    /// @notice The TokenJar releaser is one-shot and non-zero after setup.
    function echidna_jar_releaser_locked() public view returns (bool) {
        if (!_initialized) return true;
        TokenJar jar = TokenJar(address(tokenJar));
        return jar.releaserLocked() && jar.releaser() != address(0);
    }
}
