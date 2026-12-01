// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ScriptPricing
/// @notice Decimals-aware Q96 sqrt-price helper for deployment scripts.
/// @dev `price1Per0` is the human price of token1 denominated in token0, WAD-scaled.
///      `rawPrice = price1Per0 * 10^(decimals1 - decimals0)`; `sqrtPriceX96 = sqrt(rawPrice) * 2^96`.
library ScriptPricing {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant Q96 = uint256(1) << 96;

    function sqrtPriceX96(uint256 price1Per0, uint8 decimals0, uint8 decimals1) internal pure returns (uint160) {
        require(price1Per0 > 0, "price=0");
        require(decimals0 <= 36 && decimals1 <= 36, "decimals");

        uint256 rawPriceX18;
        if (decimals1 >= decimals0) {
            rawPriceX18 = price1Per0 * (uint256(10) ** uint256(decimals1 - decimals0));
        } else {
            rawPriceX18 = price1Per0 / (uint256(10) ** uint256(decimals0 - decimals1));
        }
        require(rawPriceX18 > 0, "raw price=0");
        require(rawPriceX18 <= type(uint256).max / WAD, "price too large");

        uint256 sqrtRawX18 = _sqrt(rawPriceX18 * WAD);
        require(sqrtRawX18 <= type(uint256).max / Q96, "sqrt overflow");
        uint256 result = (sqrtRawX18 * Q96) / WAD;
        require(result <= type(uint160).max, "sqrt too large");
        // result is explicitly bounded by the check above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint160(result);
    }

    /// @dev Babylonian square root; exact floor for the input range used by deployment scripts.
    function _sqrt(uint256 x) private pure returns (uint256 y) {
        if (x == 0) return 0;
        uint256 z = (x + 1) / 2;
        y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }
}
