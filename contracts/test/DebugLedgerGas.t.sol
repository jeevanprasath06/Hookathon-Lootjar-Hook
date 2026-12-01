// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import "../src/LootPositionCustody.sol";
import "@uniswap/v4-core/src/types/PoolKey.sol";
import "@uniswap/v4-core/src/types/Currency.sol";
import "@uniswap/v4-core/src/interfaces/IHooks.sol";

interface IERC20Min {
    function approve(address, uint256) external returns (bool);
}

contract DebugLedgerGasTest is Test {
    function test_OpenPositionForkWithGas() public {
        string memory rpc = vm.envOr("SEPOLIA_AUDIT_RPC", string("https://ethereum-sepolia-rpc.publicnode.com"));
        vm.createSelectFork(rpc, 12236150);
        LootPositionCustody custody = LootPositionCustody(0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd);
        address user = 0x7858A367123752C6a87ad8c67315277C651aDcFC;

        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83),
            currency1: Currency.wrap(0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C),
            fee: 8388608,
            tickSpacing: 60,
            hooks: IHooks(0xEF6DC7A942D87681aE68C81EDA297b79B720aAC4)
        });

        vm.startPrank(user);
        IERC20Min(0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83).approve(address(custody), type(uint256).max);
        IERC20Min(0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C).approve(address(custody), type(uint256).max);

        uint256 tokenId = custody.openPosition{gas: 2_500_000}(
            key,
            -265440,
            -265080,
            35000000000000000,
            250 ether,
            3000 * 1e6,
            block.timestamp + 1800
        );
        vm.stopPrank();

        emit log_named_uint("Token ID:", tokenId);
        emit log_named_string("Accounting disabled after:", custody.accountingDisabled() ? "true" : "false");
    }
}
