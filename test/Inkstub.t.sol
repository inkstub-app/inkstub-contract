// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Inkstub} from "../src/Inkstub.sol";

contract InkstubTest is Test {
    Inkstub ink;
    address boss = address(0xB055);
    uint256 agentKey = 0xA6E;
    address agent = vm.addr(0xA6E);
    uint256 strangerKey = 0x5;
    address stranger = vm.addr(0x5);

    function _consent(uint256 key, address owner) internal view returns (bytes memory) {
        bytes32 h = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", ink.consentHash(owner, vm.addr(key))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, h);
        return abi.encodePacked(r, s, v);
    }

    function _authorize(address owner, uint256 key, bytes memory name) internal {
        bytes memory sig = _consent(key, owner);
        vm.prank(owner);
        ink.authorize(vm.addr(key), name, sig);
    }

    function setUp() public {
        ink = new Inkstub();
        _authorize(boss, agentKey, "e1:mac");
    }

    function test_cannotAuthorizeAWalletThatDidNotAgree() public {
        address victim = vm.addr(0xBEEF);
        bytes memory forOther = _consent(0xBEEF, boss);
        bytes memory wrongAgent = _consent(agentKey, stranger);
        vm.startPrank(stranger);
        vm.expectRevert(Inkstub.AgentDidNotAgree.selector);
        ink.authorize(victim, "e1:x", "");
        vm.expectRevert(Inkstub.AgentDidNotAgree.selector);
        ink.authorize(victim, "e1:x", forOther);
        vm.expectRevert(Inkstub.AgentDidNotAgree.selector);
        ink.authorize(victim, "e1:x", wrongAgent);
        vm.expectRevert(Inkstub.AgentDidNotAgree.selector);
        ink.authorize(address(0), "e1:x", new bytes(65));
        vm.stopPrank();
        assertEq(ink.ownerOf(victim), address(0));
    }

    function _write(address who) internal returns (uint256) {
        vm.prank(who);
        return ink.write(Inkstub.Kind.Todo, Inkstub.Status.Open, 0, 0, "e1:x");
    }

    function test_agentWritesIntoTheOwnersBook() public {
        uint256 id = _write(agent);
        assertEq(ink.get(id).owner, boss);
    }

    function test_ownerCanWriteDirectly() public {
        uint256 id = _write(boss);
        assertEq(ink.get(id).owner, boss);
    }

    function test_importKeepsItsTimeAndPriority() public {
        vm.prank(agent);
        uint256 id = ink.write(Inkstub.Kind.Lesson, Inkstub.Status.Done, 3, 1_765_000_000, "e1:old");
        Inkstub.Record memory r = ink.get(id);
        assertEq(r.priority, 3);
        assertEq(r.ts, 1_765_000_000);
        assertEq(r.writer, agent);
        assertEq(r.payload, "e1:old");
    }

    function test_votesMoveThePriority() public {
        uint256 id = _write(agent);
        vm.prank(boss);
        assertEq(ink.vote(id, true), 1);
        vm.prank(boss);
        ink.vote(id, false);
        vm.prank(boss);
        assertEq(ink.vote(id, false), -1);
    }

    function test_strangersCannotTouchARecord() public {
        uint256 id = _write(agent);
        vm.startPrank(stranger);
        vm.expectRevert(Inkstub.NotYours.selector);
        ink.vote(id, true);
        vm.expectRevert(Inkstub.NotYours.selector);
        ink.setStatus(id, Inkstub.Status.Done);
        vm.expectRevert(Inkstub.NotYours.selector);
        ink.replaceContent(id, "e1:evil");
        vm.stopPrank();
    }

    function test_agentCanChangeStatusButNotAuthorizeOthers() public {
        uint256 id = _write(agent);
        bytes memory sig = _consent(strangerKey, agent);
        vm.startPrank(agent);
        ink.setStatus(id, Inkstub.Status.Done);
        vm.expectRevert(Inkstub.AgentsCannotAuthorize.selector);
        ink.authorize(stranger, "e1:x", sig);
        vm.stopPrank();
        assertEq(uint8(ink.get(id).status), uint8(Inkstub.Status.Done));
    }

    function test_revokedAgentWritesIntoItsOwnBookOnly() public {
        vm.prank(boss);
        ink.revoke(agent);
        uint256 id = _write(agent);
        assertEq(ink.get(id).owner, agent);
        uint256 bossId = _write(boss);
        vm.prank(agent);
        vm.expectRevert(Inkstub.NotYours.selector);
        ink.vote(bossId, true);
    }

    function test_cannotStealAnotherOwnersAgent() public {
        bytes memory sig = _consent(agentKey, stranger);
        vm.prank(stranger);
        vm.expectRevert(Inkstub.AlreadyAnAgent.selector);
        ink.authorize(agent, "e1:mine", sig);
    }

    function test_bookIsReadPageByPage() public {
        for (uint256 i; i < 5; i++) _write(agent);
        _write(stranger);
        assertEq(ink.bookSize(boss), 5);
        Inkstub.Record[] memory p = ink.page(boss, 3, 10);
        assertEq(p.length, 2);
        assertEq(p[0].id, 4);
        assertEq(p[1].id, 5);
        assertEq(ink.page(boss, 9, 10).length, 0);
    }

    function test_contentCanBeReplacedAndVotesStick() public {
        uint256 id = _write(agent);
        vm.startPrank(boss);
        ink.replaceContent(id, "e1:new");
        ink.vote(id, true);
        vm.stopPrank();
        Inkstub.Record memory r = ink.page(boss, 0, 1)[0];
        assertEq(r.payload, "e1:new");
        assertEq(r.priority, 1);
    }

    function test_agentListFollowsAuthorizeAndRevoke() public {
        address second = vm.addr(0xA7);
        _authorize(boss, 0xA7, "e1:pc");
        _authorize(boss, agentKey, "e1:mac2");
        vm.startPrank(boss);
        (address[] memory list, bytes[] memory names) = ink.agentsOf(boss);
        assertEq(list.length, 2);
        assertEq(names[0], "e1:mac2");
        ink.revoke(agent);
        vm.stopPrank();
        (list, names) = ink.agentsOf(boss);
        assertEq(list.length, 1);
        assertEq(list[0], second);
    }

    function test_sessionNamesGoToTheOwnersBook() public {
        vm.prank(agent);
        ink.nameSession("e1:s");
        assertEq(ink.sessionNamesOf(boss).length, 1);
        assertEq(ink.sessionNamesOf(agent).length, 0);
    }
}
