// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import { Test } from "forge-std/Test.sol";
import { SimpleMultisig } from "../../src/access/multisig.sol";

contract MultisigRotationTest is Test {
    SimpleMultisig m;
    address a = address(11);
    address b = address(12);
    address c = address(13);

    function setUp() public {
        address[] memory owners = new address[](2);
        owners[0] = a;
        owners[1] = b;
        m = new SimpleMultisig(owners, 2);
    }

    function approveAndExecute(bytes memory data) internal {
        vm.prank(a);
        uint256 id = m.submit(address(m), 0, data);
        vm.prank(b);
        m.confirm(id);
        vm.prank(a);
        m.execute(id);
    }

    function test_RotationInvalidatesPendingApprovals() public {
        vm.prank(a);
        uint256 oldId = m.submit(address(99), 0, "");
        vm.prank(b);
        m.confirm(oldId);
        approveAndExecute(abi.encodeCall(m.replaceOwner, (b, c)));
        assertFalse(m.isOwner(b));
        assertTrue(m.isOwner(c));
        vm.prank(a);
        vm.expectRevert(SimpleMultisig.StaleTransaction.selector);
        m.execute(oldId);
        vm.prank(b);
        vm.expectRevert(SimpleMultisig.NotOwner.selector);
        m.submit(address(99), 0, "");
        vm.prank(a);
        uint256 id = m.submit(address(99), 0, "");
        vm.prank(c);
        m.confirm(id);
        vm.prank(a);
        m.execute(id);
    }

    function test_OwnerChangesRequireThresholdAndValidConfiguration() public {
        vm.expectRevert(SimpleMultisig.OnlySelf.selector);
        m.addOwner(c);
        approveAndExecute(abi.encodeCall(m.addOwner, (c)));
        assertEq(m.ownerCount(), 3);
        approveAndExecute(abi.encodeCall(m.changeThreshold, (3)));
        vm.prank(a);
        uint256 id = m.submit(address(m), 0, abi.encodeCall(m.removeOwner, (c)));
        vm.prank(b);
        m.confirm(id);
        vm.prank(a);
        vm.expectRevert(SimpleMultisig.NotEnoughConfirmations.selector);
        m.execute(id);
        vm.prank(c);
        m.confirm(id);
        vm.prank(a);
        vm.expectRevert();
        m.execute(id);
        assertTrue(m.isOwner(c));
    }
}
