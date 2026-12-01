// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import { LootPositionCustodyTest } from "./LootPositionCustody.t.sol";
import { JudgeJitProbe, IProbeCustody } from "../src/JudgeJitProbe.sol";

contract JudgeJitProbeTest is LootPositionCustodyTest {
    function test_ProbeRevertsAtAntiJitAndRollsBackPrincipal() public {
        JudgeJitProbe probe = new JudgeJitProbe(IProbeCustody(address(custody)));
        vm.startPrank(trader);
        usdcToken.approve(address(probe), 1e12);
        wethToken.approve(address(probe), 1e12);
        uint256 before0 = usdcToken.balanceOf(trader);
        uint256 before1 = wethToken.balanceOf(trader);
        try probe.run(key, -600, 600, 1e10, 1e12, 1e12) { fail("probe unexpectedly succeeded"); }
        catch (bytes memory reason) {
            bytes4 expected = bytes4(keccak256("AntiJIT_HardRevertSameBlock()"));
            bool found;
            for (uint256 i; i + 4 <= reason.length; ++i) {
                bytes4 selector;
                assembly { selector := mload(add(add(reason, 32), i)) }
                if (selector == expected) found = true;
            }
            assertTrue(found, "must reach the hook's anti-JIT rejection");
        }
        assertEq(usdcToken.balanceOf(trader), before0);
        assertEq(wethToken.balanceOf(trader), before1);
        vm.stopPrank();
    }
}
