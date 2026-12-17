// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {World} from "../src/World.sol";

/// Test-only: put a resident on a chosen tile and set its bag.
contract TestWorld is World {
    constructor(bytes32 s) World(s) {}

    function place(address who, uint8 x, uint8 y) external {
        people[who].x = x;
        people[who].y = y;
    }

    function setBag(address who, uint32 wood, uint32 stone, uint32 food) external {
        people[who].wood = wood;
        people[who].stone = stone;
        people[who].food = food;
    }

    function setEnergy(address who, uint8 e) external {
        people[who].energy = e;
        people[who].lastTs = uint40(block.timestamp);
    }
}

contract WorldTest is Test {
    TestWorld w;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_000_000);
        w = new TestWorld(keccak256("mozhou"));
        vm.prank(alice);
        w.join("alice");
        vm.prank(bob);
        w.join("bob");
    }

    function find(World.Terrain t) internal view returns (uint8, uint8) {
        for (uint8 y = 0; y < 48; y++) {
            for (uint8 x = 0; x < 48; x++) {
                if (w.terrainAt(x, y) == t) return (x, y);
            }
        }
        revert("terrain not found");
    }

    /// A grass tile with water as a 4-neighbour.
    function shore() internal view returns (uint8, uint8, uint8, uint8) {
        for (uint8 y = 1; y < 47; y++) {
            for (uint8 x = 1; x < 47; x++) {
                if (w.terrainAt(x, y) != World.Terrain.Grass) continue;
                if (w.terrainAt(x, y - 1) == World.Terrain.Water) return (x, y, x, y - 1);
                if (w.terrainAt(x + 1, y) == World.Terrain.Water) return (x, y, x + 1, y);
                if (w.terrainAt(x, y + 1) == World.Terrain.Water) return (x, y, x, y + 1);
                if (w.terrainAt(x - 1, y) == World.Terrain.Water) return (x, y, x - 1, y);
            }
        }
        revert("no shore");
    }

    /// A grass tile with no water among its 4-neighbours.
    function inland() internal view returns (uint8, uint8) {
        for (uint8 y = 1; y < 47; y++) {
            for (uint8 x = 1; x < 47; x++) {
                if (w.terrainAt(x, y) != World.Terrain.Grass) continue;
                if (
                    w.terrainAt(x, y - 1) != World.Terrain.Water && w.terrainAt(x + 1, y) != World.Terrain.Water
                        && w.terrainAt(x, y + 1) != World.Terrain.Water && w.terrainAt(x - 1, y) != World.Terrain.Water
                ) return (x, y);
            }
        }
        revert("no inland");
    }

    function testTerrainMix() public view {
        uint256[4] memory c;
        for (uint8 y = 0; y < 48; y++) {
            for (uint8 x = 0; x < 48; x++) {
                c[uint8(w.terrainAt(x, y))]++;
            }
        }
        assertGt(c[0], 1100); // ~55% of 2304
        assertGt(c[1], 350);
        assertGt(c[2], 200);
        assertGt(c[3], 200);
    }

    function testJoin() public view {
        World.View memory a = w.resident(alice);
        assertEq(a.name, bytes("alice"));
        assertEq(a.energy, 100);
        assertEq(a.food, 3);
        assertEq(uint8(w.terrainAt(a.x, a.y)), uint8(World.Terrain.Grass));
        assertEq(w.residentsCount(), 2);
        World.View[] memory p = w.residentsPage(1, 10);
        assertEq(p.length, 1);
        assertEq(p[0].addr, bob);
        assertEq(w.residentsPage(5, 10).length, 0);
        assertEq(w.score(alice), 3);
    }

    function testManyResidentsAllJoin() public {
        for (uint160 i = 100; i < 400; i++) {
            vm.prank(address(i));
            w.join("r");
            World.View memory v = w.resident(address(i));
            assertEq(uint8(w.terrainAt(v.x, v.y)), uint8(World.Terrain.Grass));
        }
        assertEq(w.residentsCount(), 302);
        assertEq(w.residentsPage(300, 50).length, 2);
    }

    function testJoinTwiceReverts() public {
        vm.prank(alice);
        vm.expectRevert("already here");
        w.join("again");
    }

    function testJoinNameLength() public {
        vm.prank(address(1));
        vm.expectRevert("name 1-24 bytes");
        w.join("");
        vm.prank(address(1));
        vm.expectRevert("name 1-24 bytes");
        w.join("0123456789012345678901234");
    }

    function testActBeforeJoinReverts() public {
        vm.startPrank(address(7));
        vm.expectRevert("join first");
        w.move(0);
        vm.expectRevert("join first");
        w.gather();
        vm.expectRevert("join first");
        w.eat();
        vm.expectRevert("join first");
        w.build();
        vm.expectRevert("join first");
        w.say("hi");
        vm.stopPrank();
    }

    function testMove() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        vm.prank(alice);
        w.move(2); // south, onto a non-water tile
        World.View memory a = w.resident(alice);
        assertEq(a.x, x);
        assertEq(a.y, y + 1);
        assertEq(a.energy, 99);
    }

    function testMoveIntoWaterReverts() public {
        (uint8 x, uint8 y, uint8 wx, uint8 wy) = shore();
        w.place(alice, x, y);
        uint8 dir = wy < y ? 0 : wx > x ? 1 : wy > y ? 2 : 3;
        vm.prank(alice);
        vm.expectRevert("water");
        w.move(dir);
    }

    function testMoveOffMapReverts() public {
        w.place(alice, 0, 0);
        vm.startPrank(alice);
        vm.expectRevert("edge of the world");
        w.move(0);
        vm.expectRevert("edge of the world");
        w.move(3);
        vm.expectRevert("bad direction");
        w.move(4);
        vm.stopPrank();
    }

    function testGatherWoodAndStock() public {
        (uint8 x, uint8 y) = find(World.Terrain.Forest);
        w.place(alice, x, y);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 5; i++) w.gather();
        vm.expectRevert("no wood left here");
        w.gather();
        vm.stopPrank();
        assertEq(w.resident(alice).wood, 5);
        (, uint8 stock,) = w.tile(x, y);
        assertEq(stock, 0);
        vm.warp(block.timestamp + 120);
        (, stock,) = w.tile(x, y);
        assertEq(stock, 1);
        vm.warp(block.timestamp + 10_000);
        (, stock,) = w.tile(x, y);
        assertEq(stock, 5);
    }

    function testStockKeepsPartialRegrowth() public {
        (uint8 x, uint8 y) = find(World.Terrain.Forest);
        w.place(alice, x, y);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 5; i++) w.gather(); // stock 0 at t0
        vm.warp(block.timestamp + 200); // stock 1, 80 s towards the next
        w.gather(); // stock 0, anchor at t0+120
        vm.warp(block.timestamp + 40); // t0+240 -> 1 again
        vm.stopPrank();
        (, uint8 stock,) = w.tile(x, y);
        assertEq(stock, 1);
    }

    function testGatherStone() public {
        (uint8 x, uint8 y) = find(World.Terrain.Rock);
        w.place(alice, x, y);
        vm.prank(alice);
        w.gather();
        World.View memory a = w.resident(alice);
        assertEq(a.stone, 1);
        assertEq(a.energy, 97);
    }

    function testFish() public {
        (uint8 x, uint8 y, uint8 wx, uint8 wy) = shore();
        w.place(alice, x, y);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit World.Gathered(alice, 2, wx, wy);
        w.gather();
        assertEq(w.resident(alice).food, 4);
    }

    function testGatherNothingReverts() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        vm.prank(alice);
        vm.expectRevert("nothing to gather here");
        w.gather();
    }

    function testTooTired() public {
        (uint8 x, uint8 y) = find(World.Terrain.Forest);
        w.place(alice, x, y);
        w.setEnergy(alice, 2);
        vm.prank(alice);
        vm.expectRevert("too tired");
        w.gather();
    }

    function testEnergyRegen() public {
        w.setEnergy(alice, 10);
        vm.warp(block.timestamp + 95); // 3 steps
        assertEq(w.resident(alice).energy, 13);
        vm.warp(block.timestamp + 100_000);
        assertEq(w.resident(alice).energy, 100);
    }

    function testEnergyRegenKeepsRemainder() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        w.setEnergy(alice, 10);
        vm.warp(block.timestamp + 45); // +1, 15 s carried
        vm.prank(alice);
        w.say("hi"); // no spend, no change
        vm.prank(alice);
        w.move(2); // 11 - 1 = 10, anchor at +30
        assertEq(w.resident(alice).energy, 10);
        vm.warp(block.timestamp + 15); // +60 since start -> one more step
        assertEq(w.resident(alice).energy, 11);
    }

    function testEat() public {
        w.setEnergy(alice, 50);
        vm.prank(alice);
        w.eat();
        World.View memory a = w.resident(alice);
        assertEq(a.energy, 75);
        assertEq(a.food, 2);
        w.setEnergy(alice, 90);
        vm.prank(alice);
        w.eat();
        assertEq(w.resident(alice).energy, 100);
        w.setBag(alice, 0, 0, 0);
        vm.prank(alice);
        vm.expectRevert("no food");
        w.eat();
    }

    function testBuildAndHouseRegen() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        w.setBag(alice, 6, 3, 0);
        vm.prank(alice);
        w.build();
        World.View memory a = w.resident(alice);
        assertEq(a.houses, 1);
        assertEq(a.wood, 1);
        assertEq(a.stone, 0);
        assertEq(a.energy, 90);
        assertEq(w.score(alice), 11);
        (,, address house) = w.tile(x, y);
        assertEq(house, alice);
        vm.warp(block.timestamp + 60); // 2 steps, doubled at home
        assertEq(w.resident(alice).energy, 94);
    }

    function testBuildReverts() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        vm.prank(alice);
        vm.expectRevert("need 5 wood and 3 stone");
        w.build();
        w.setBag(alice, 10, 6, 0);
        vm.prank(alice);
        w.build();
        vm.prank(alice);
        vm.expectRevert("already a house here");
        w.build();
        (uint8 fx, uint8 fy) = find(World.Terrain.Forest);
        w.place(alice, fx, fy);
        vm.prank(alice);
        vm.expectRevert("build on grass");
        w.build();
    }

    function testGive() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        w.place(bob, x, y + 1);
        w.setBag(alice, 4, 2, 3);
        vm.startPrank(alice);
        w.give(bob, 0, 3);
        w.give(bob, 1, 2);
        w.give(bob, 2, 1);
        vm.stopPrank();
        World.View memory b = w.resident(bob);
        assertEq(b.wood, 3);
        assertEq(b.stone, 2);
        assertEq(b.food, 4);
        assertEq(w.resident(alice).wood, 1);
        assertEq(w.resident(alice).energy, 97);
    }

    function testGiveReverts() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        w.place(bob, x, y);
        vm.startPrank(alice);
        vm.expectRevert("not enough wood");
        w.give(bob, 0, 1);
        vm.expectRevert("bad item");
        w.give(bob, 3, 1);
        vm.expectRevert("nothing to give");
        w.give(bob, 2, 0);
        vm.expectRevert("that's you");
        w.give(alice, 2, 1);
        vm.expectRevert("no such resident");
        w.give(address(9), 2, 1);
        vm.stopPrank();
        w.place(bob, x + 2 < 48 ? x + 2 : x - 2, y);
        vm.prank(alice);
        vm.expectRevert("too far");
        w.give(bob, 2, 1);
    }

    function testSay() public {
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit World.Said(alice, bytes(unicode"你好"));
        w.say(unicode"你好");
        vm.prank(alice);
        vm.expectRevert("text 1-140 bytes");
        w.say("");
        bytes memory long = new bytes(141);
        vm.prank(alice);
        vm.expectRevert("text 1-140 bytes");
        w.say(long);
    }

    function testRegionWholeMap() public {
        (uint8 x, uint8 y) = inland();
        w.place(alice, x, y);
        w.setBag(alice, 5, 3, 0);
        vm.prank(alice);
        w.build();
        uint256 g = gasleft();
        (uint8[] memory t, uint8[] memory s, address[] memory h) = w.region(0, 0, 48, 48);
        emit log_named_uint("region 48x48 gas", g - gasleft());
        assertLt(g - gasleft(), 25_000_000);
        assertEq(t.length, 2304);
        uint256 i = uint256(y) * 48 + x;
        assertEq(h[i], alice);
        assertEq(t[i], 0);
        assertEq(s[i], 0);
        (uint8 fx, uint8 fy) = find(World.Terrain.Forest);
        assertEq(s[uint256(fy) * 48 + fx], 5);
        vm.expectRevert("off map");
        w.region(1, 0, 48, 1);
    }
}
