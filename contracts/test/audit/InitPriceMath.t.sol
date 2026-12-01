// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { ScriptPricing } from "../../script/ScriptPricing.sol";

contract PricingCaller {
    function call(uint256 price, uint8 dec0, uint8 dec1) external pure returns (uint160) {
        return ScriptPricing.sqrtPriceX96(price, dec0, dec1);
    }
}

/// @notice Regression for RT-D4: the deployment price must be decimals-aware.
contract InitPriceMathTest is Test {
    uint256 internal constant WAD = 1e18;

    function _rawPriceX18(uint160 sqrtPriceX96) internal pure returns (uint256) {
        uint256 step = FullMath.mulDiv(uint256(sqrtPriceX96), uint256(sqrtPriceX96), 1 << 96);
        return FullMath.mulDiv(step, WAD, 1 << 96);
    }

    function testUsdcWethSortOrder() public pure {
        // token0 = USDC (6), token1 = WETH (18); 1 WETH = 3,000 USDC.
        // Human price (WETH per USDC) in WAD.
        uint256 price1Per0 = (uint256(1e18) * 1e6) / 3_000e6;
        uint160 sqrtP = ScriptPricing.sqrtPriceX96(price1Per0, 6, 18);
        uint256 rawPriceX18 = _rawPriceX18(sqrtP);
        // Human price = rawPrice * 10^(dec0 - dec1) = raw / 1e12.
        uint256 humanPriceWad = rawPriceX18 / 1e12;
        assertApproxEqRel(humanPriceWad, price1Per0, 1e15);
    }

    function testWethUsdcSortOrder() public pure {
        // token0 = WETH (18), token1 = USDC (6); human price (USDC per WETH) in WAD.
        uint256 price1Per0 = 3_000e18;
        uint160 sqrtP = ScriptPricing.sqrtPriceX96(price1Per0, 18, 6);
        uint256 rawPriceX18 = _rawPriceX18(sqrtP);
        // Human price = rawPrice * 10^(dec0 - dec1) = raw * 1e12.
        uint256 humanPriceWad = rawPriceX18 * 1e12;
        assertApproxEqRel(humanPriceWad, price1Per0, 1e15);
    }

    function testRejectsZeroPrice() public {
        PricingCaller caller = new PricingCaller();
        vm.expectRevert(bytes("price=0"));
        // forge-lint: disable-next-line(unchecked-call)
        caller.call(0, 6, 18);
    }
}
