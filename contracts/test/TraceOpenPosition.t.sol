// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { console2 } from "forge-std/console2.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";

contract TraceOpenPositionTest is Test {
    function testTraceOpenPosition() public {
        vm.createSelectFork("https://ethereum-sepolia-rpc.publicnode.com", 12236150);
        address custodyAddr = 0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd;
        LootPositionCustody custody = LootPositionCustody(custodyAddr);

        address user = 0x7858A367123752C6a87ad8c67315277C651aDcFC;

        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83),
            currency1: Currency.wrap(0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C),
            fee: 8388608,
            tickSpacing: 60,
            hooks: IHooks(0xEF6DC7A942D87681aE68C81EDA297b79B720aAC4)
        });

        console2.log("accountingDisabled before:", custody.accountingDisabled());
        console2.log("ledger before:", address(custody.ledger()));

        vm.prank(user);
        uint256 id = custody.openPosition(
            key,
            -265440,
            -265080,
            35000000000000000,
            250 ether,
            3000 * 1e6,
            block.timestamp + 1800
        );

        console2.log("Minted id:", id);
        console2.log("accountingDisabled after:", custody.accountingDisabled());
        console2.log("bonusOf after:", custody.bonusOf(0x24d8fc7d814c81289f57cff65d37618ce9f4f045a4a37bafb1e0ffcb766acae0, user));
    }
}
