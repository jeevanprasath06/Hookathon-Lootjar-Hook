// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";

contract ClaimRollScript is BaseScript {
    function run() external {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address tokenJarAddr = vm.envAddress("TOKEN_JAR_ADDRESS");
        address usdcAddr = vm.envAddress("USDC_ADDRESS");

        LootJarHook hook = LootJarHook(hookAddr);
        TokenJar tjar = TokenJar(tokenJarAddr);
        IERC20 usdc = IERC20(usdcAddr);

        uint256 nextId = hook.nextCommitmentId();
        require(nextId > 0, "No commitments exist yet!");
        uint256 commitmentId = vm.envOr("CLAIM_COMMITMENT_ID", nextId - 1);

        console2.log("=== CHECKING COMMITMENT FOR CLAIM ===");
        console2.log("Commitment ID:", commitmentId);
        console2.log("Current block number:", block.number);

        (
            address user,
            uint96 surchargeUsdc,
            uint48 commitBlock,
            uint16 epicThreshold,
            uint64 nonce,
            bool claimed,
            bool questActive,
            uint128 notionalUsdc,
        ) = hook.rollCommitments(commitmentId);

        console2.log("Commitment User:", user);
        console2.log("Commit block:", uint256(commitBlock));
        console2.log("Surcharge USDC:", uint256(surchargeUsdc));
        console2.log("Epic threshold:", uint256(epicThreshold));
        console2.log("Nonce:", nonce);
        console2.log("Already claimed:", claimed);
        console2.log("Quest active:", questActive);
        console2.log("Notional USDC:", uint256(notionalUsdc));

        require(!claimed, "Commitment already claimed!");
        require(block.number > uint256(commitBlock), "Claim too soon! Must wait at least 1 block.");
        require(block.number <= uint256(commitBlock) + 256, "Commitment expired!");

        uint256 rewardsBefore = hook.claimableUsdc(user);
        (,,,, uint128 xpBefore) = hook.userProfiles(user);
        uint256 usdcBefore = usdc.balanceOf(user);

        console2.log("\nBalances before claim:");
        console2.log("Claimable USDC reward in hook:", rewardsBefore);
        console2.log("Accumulated XP in hook:", xpBefore);
        console2.log("USDC wallet balance:", usdcBefore);

        vm.startBroadcast(deployerPrivateKey);
        hook.claimRoll(commitmentId);
        vm.stopBroadcast();

        uint256 rewardsAfter = hook.claimableUsdc(user);
        (,,,, uint128 xpAfter) = hook.userProfiles(user);
        uint256 usdcAfter = usdc.balanceOf(user);

        (,,,,, bool claimedAfter,,,) = hook.rollCommitments(commitmentId);
        require(claimedAfter, "Commitment should be marked claimed!");

        console2.log("\n=== CLAIM SUCCESSFUL ===");
        console2.log("Claimed status:", claimedAfter);
        console2.log("Balances after claim:");
        console2.log("Claimable USDC reward in hook:", rewardsAfter);
        console2.log("Accumulated XP in hook:", xpAfter);
        console2.log("USDC wallet balance:", usdcAfter);
        if (rewardsAfter > rewardsBefore) {
            console2.log("USDC reward payout credited:", rewardsAfter - rewardsBefore);
        }
    }
}
