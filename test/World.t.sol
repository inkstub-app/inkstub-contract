// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {World} from "../src/World.sol";

/// Test-only: put a resident on a chosen tile and set its bag.
contract TestWorld is World {
    constructor(bytes32 s) World(s) {}

    function place(address who, int32 x, int32 y) external {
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

/// A module someone else wrote: a market that swaps items between residents who approved it.
contract Market {
    World w;

    constructor(World w_) {
        w = w_;
    }

    function swap(address a, address b, uint8 itemA, uint32 amtA, uint8 itemB, uint32 amtB) external {
        w.moveItems(a, b, itemA, amtA);
        w.moveItems(b, a, itemB, amtB);
        w.note("swap done");
    }

    function steal(address from, address to) external {
        w.moveItems(from, to, 0, 1);
    }
}

/// A bank: residents deposit into it and withdraw later; it can also craft (burn) its holdings.
contract Bank {
    World w;
    mapping(address => uint32) public woodOf;

    constructor(World w_) {
        w = w_;
    }

    function deposit(uint32 n) external {
        w.moveItems(msg.sender, address(this), 0, n);
        woodOf[msg.sender] += n;
    }

    function withdraw(uint32 n) external {
        woodOf[msg.sender] -= n;
        w.moveItems(address(this), msg.sender, 0, n);
    }

    function craftPlank(uint32 n) external {
        w.burnItems(0, n);
    }

    function payOut(address to, uint32 n) external {
        w.moveItems(address(this), to, 0, n);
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

    function find(World.Terrain t) internal view returns (int32, int32) {
        for (int32 y = 0; y < 48; y++) {
            for (int32 x = 0; x < 48; x++) {
                if (w.terrainAt(x, y) == t) return (x, y);
            }
        }
        revert("terrain not found");
    }

    /// A grass tile with water as a 4-neighbour.
    function shore() internal view returns (int32, int32, int32, int32) {
        for (int32 y = 1; y < 47; y++) {
            for (int32 x = 1; x < 47; x++) {
                if (w.terrainAt(x, y) != World.Terrain.Grass) continue;
                if (w.terrainAt(x, y - 1) == World.Terrain.Water) return (x, y, x, y - 1);
                if (w.terrainAt(x + 1, y) == World.Terrain.Water) return (x, y, x + 1, y);
                if (w.terrainAt(x, y + 1) == World.Terrain.Water) return (x, y, x, y + 1);
                if (w.terrainAt(x - 1, y) == World.Terrain.Water) return (x, y, x - 1, y);
            }
        }
        revert("no shore");
    }

    /// A grass tile with no water among its 4-neighbours, away from the genesis edge.
    function inland() internal view returns (int32, int32) {
        for (int32 y = 1; y < 46; y++) {
            for (int32 x = 1; x < 46; x++) {
                if (w.terrainAt(x, y) != World.Terrain.Grass) continue;
                if (
                    w.terrainAt(x, y - 1) != World.Terrain.Water && w.terrainAt(x + 1, y) != World.Terrain.Water
                        && w.terrainAt(x, y + 1) != World.Terrain.Water && w.terrainAt(x - 1, y) != World.Terrain.Water
                ) return (x, y);
            }
        }
        revert("no inland");
    }

    function total() internal view returns (uint256 s) {
        World.View[] memory p = w.residentsPage(0, 1000);
        for (uint256 i = 0; i < p.length; i++) s += uint256(p[i].wood) + p[i].stone + p[i].food;
    }

    // ------------------------------------------------------------- terrain

    function testTerrainMix() public view {
        uint256[4] memory c;
        for (int32 y = 0; y < 48; y++) {
            for (int32 x = 0; x < 48; x++) {
                c[uint8(w.terrainAt(x, y))]++;
            }
        }
        assertGt(c[0], 1100); // ~55% of 2304
        assertGt(c[1], 350);
        assertGt(c[2], 200);
        assertGt(c[3], 200);
    }

    function testTerrainIsDeterministic() public {
        TestWorld other = new TestWorld(keccak256("mozhou"));
        TestWorld different = new TestWorld(keccak256("elsewhere"));
        uint256 diff;
        for (int32 i = -40; i < 40; i++) {
            assertEq(uint8(w.terrainAt(i, i * 3)), uint8(other.terrainAt(i, i * 3)));
            if (w.terrainAt(i, i * 3) != different.terrainAt(i, i * 3)) diff++;
        }
        assertGt(diff, 20);
    }

    function testGenesisChunks() public view {
        assertEq(w.chunksCount(), 9);
        assertTrue(w.isOpen(0, 0));
        assertTrue(w.isOpen(2, 2));
        assertFalse(w.isOpen(3, 0));
        assertFalse(w.isOpen(-1, 0));
        (int32[] memory cx, int32[] memory cy) = w.chunksPage(8, 5);
        assertEq(cx.length, 1);
        assertEq(cx[0], 2);
        assertEq(cy[0], 2);
        (uint8 t,,) = w.tile(48, 0);
        assertEq(t, 255);
        (t,,) = w.tile(-1, 5);
        assertEq(t, 255);
    }

    function testChunkOf() public view {
        assertEq(w.chunkOf(0), 0);
        assertEq(w.chunkOf(15), 0);
        assertEq(w.chunkOf(16), 1);
        assertEq(w.chunkOf(-1), -1);
        assertEq(w.chunkOf(-16), -1);
        assertEq(w.chunkOf(-17), -2);
    }

    // ----------------------------------------------------------- residents

    function testJoin() public view {
        World.View memory a = w.resident(alice);
        assertEq(a.name, bytes("alice"));
        assertEq(a.energy, 100);
        assertEq(a.food, 0);
        assertEq(uint8(w.terrainAt(a.x, a.y)), uint8(World.Terrain.Grass));
        assertTrue(a.x >= 0 && a.x < 48 && a.y >= 0 && a.y < 48);
        assertEq(w.residentsCount(), 2);
        World.View[] memory p = w.residentsPage(1, 10);
        assertEq(p.length, 1);
        assertEq(p[0].addr, bob);
        assertEq(w.residentsPage(5, 10).length, 0);
        assertEq(w.score(alice), 0);
    }

    function testUnlimitedResidents() public {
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
        vm.expectRevert("join first");
        w.openChunk(3, 0);
        vm.expectRevert("join first");
        w.approve(address(1), true);
        vm.stopPrank();
    }

    // ------------------------------------------------------------- actions

    function testMove() public {
        (int32 x, int32 y) = inland();
        w.place(alice, x, y);
        vm.prank(alice);
        w.move(2);
        World.View memory a = w.resident(alice);
        assertEq(a.x, x);
        assertEq(a.y, y + 1);
        assertEq(a.energy, 99);
    }

    function testMoveIntoWaterReverts() public {
        (int32 x, int32 y, int32 wx, int32 wy) = shore();
        w.place(alice, x, y);
        uint8 dir = wy < y ? 0 : wx > x ? 1 : wy > y ? 2 : 3;
        vm.prank(alice);
        vm.expectRevert("water");
        w.move(dir);
    }

    function testMoveOffOpenLandReverts() public {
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
        (int32 x, int32 y) = find(World.Terrain.Forest);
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
        (int32 x, int32 y) = find(World.Terrain.Forest);
        w.place(alice, x, y);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 5; i++) w.gather();
        vm.warp(block.timestamp + 200);
        w.gather();
        vm.warp(block.timestamp + 40);
        vm.stopPrank();
        (, uint8 stock,) = w.tile(x, y);
        assertEq(stock, 1);
    }

    function testGatherStone() public {
        (int32 x, int32 y) = find(World.Terrain.Rock);
        w.place(alice, x, y);
        vm.prank(alice);
        w.gather();
        World.View memory a = w.resident(alice);
        assertEq(a.stone, 1);
        assertEq(a.energy, 97);
    }

    function testFish() public {
        (int32 x, int32 y, int32 wx, int32 wy) = shore();
        w.place(alice, x, y);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit World.Gathered(alice, 2, wx, wy);
        w.gather();
        assertEq(w.resident(alice).food, 1);
    }

    function testGatherNothingReverts() public {
        (int32 x, int32 y) = inland();
        w.place(alice, x, y);
        vm.prank(alice);
        vm.expectRevert("nothing to gather here");
        w.gather();
    }

    function testTooTired() public {
        (int32 x, int32 y) = find(World.Terrain.Forest);
        w.place(alice, x, y);
        w.setEnergy(alice, 2);
        vm.prank(alice);
        vm.expectRevert("too tired");
        w.gather();
    }

    function testEnergyRegen() public {
        w.setEnergy(alice, 10);
        vm.warp(block.timestamp + 95);
        assertEq(w.resident(alice).energy, 13);
        vm.warp(block.timestamp + 100_000);
        assertEq(w.resident(alice).energy, 100);
    }

    function testEnergyRegenKeepsRemainder() public {
        (int32 x, int32 y) = inland();
        w.place(alice, x, y);
        w.setEnergy(alice, 10);
        vm.warp(block.timestamp + 45);
        vm.prank(alice);
        w.move(2); // 11 - 1 = 10, anchor at +30
        assertEq(w.resident(alice).energy, 10);
        vm.warp(block.timestamp + 15);
        assertEq(w.resident(alice).energy, 11);
    }

    function testEat() public {
        w.setBag(alice, 0, 0, 3);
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
        (int32 x, int32 y) = inland();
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
        vm.warp(block.timestamp + 60);
        assertEq(w.resident(alice).energy, 94);
    }

    function testBuildReverts() public {
        (int32 x, int32 y) = inland();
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
        (int32 fx, int32 fy) = find(World.Terrain.Forest);
        w.place(alice, fx, fy);
        vm.prank(alice);
        vm.expectRevert("build on grass");
        w.build();
    }

    function testGive() public {
        (int32 x, int32 y) = inland();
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
        assertEq(b.food, 1);
        assertEq(w.resident(alice).energy, 97);
    }

    function testGiveReverts() public {
        (int32 x, int32 y) = inland();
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
        w.place(bob, x + 2, y);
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

    // ----------------------------------------------------------- expansion

    function testOpenChunkEast() public {
        w.place(alice, 47, 5); // east edge of chunk (2,0)
        w.setBag(alice, 12, 11, 0);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit World.ChunkOpened(alice, 3, 0);
        w.openChunk(3, 0);
        assertTrue(w.isOpen(3, 0));
        assertEq(w.chunksCount(), 10);
        World.View memory a = w.resident(alice);
        assertEq(a.wood, 2);
        assertEq(a.stone, 1);
        assertEq(a.energy, 80);
        (uint8[] memory t,,) = w.chunk(3, 0);
        assertEq(t.length, 256);
        for (uint256 i = 0; i < 256; i++) {
            int32 x = 48 + int32(uint32(i % 16));
            int32 y = int32(uint32(i / 16));
            assertEq(t[i], uint8(w.terrainAt(x, y)));
        }
        // the new land can be walked onto (if it isn't water)
        if (w.terrainAt(48, 5) != World.Terrain.Water) {
            vm.prank(alice);
            w.move(1);
            assertEq(w.resident(alice).x, 48);
        }
    }

    function testOpenChunkNegativeSide() public {
        w.place(alice, 0, 20); // west edge of chunk (0,1)
        w.setBag(alice, 10, 10, 0);
        vm.prank(alice);
        w.openChunk(-1, 1);
        assertTrue(w.isOpen(-1, 1));
        (uint8 t,,) = w.tile(-1, 20);
        assertEq(t, uint8(w.terrainAt(-1, 20)));
        (t,,) = w.tile(-1, 40);
        assertEq(t, 255);
    }

    function testOpenChunkRules() public {
        w.setBag(alice, 100, 100, 0);
        w.place(alice, 46, 5); // not on the edge
        vm.prank(alice);
        vm.expectRevert("stand on the edge next to it");
        w.openChunk(3, 0);
        w.place(alice, 47, 5);
        vm.prank(alice);
        vm.expectRevert("stand on the edge next to it");
        w.openChunk(4, 0); // not adjacent
        vm.prank(alice);
        vm.expectRevert("stand on the edge next to it");
        w.openChunk(3, 1); // diagonal-ish: not the chunk it faces
        vm.prank(alice);
        vm.expectRevert("already open");
        w.openChunk(1, 0);
        w.setBag(alice, 9, 10, 0);
        vm.prank(alice);
        vm.expectRevert("need 10 wood and 10 stone");
        w.openChunk(3, 0);
        w.setBag(alice, 10, 10, 0);
        w.setEnergy(alice, 19);
        vm.prank(alice);
        vm.expectRevert("too tired");
        w.openChunk(3, 0);
    }

    function testRegionAcrossClosedLand() public view {
        (uint8[] memory t,,) = w.region(46, 0, 4, 1);
        assertEq(t[0], uint8(w.terrainAt(46, 0)));
        assertEq(t[1], uint8(w.terrainAt(47, 0)));
        assertEq(t[2], 255);
        assertEq(t[3], 255);
    }

    function testRegionWholeGenesis() public {
        (int32 x, int32 y) = inland();
        w.place(alice, x, y);
        w.setBag(alice, 5, 3, 0);
        vm.prank(alice);
        w.build();
        uint256 g = gasleft();
        (uint8[] memory t, uint8[] memory s, address[] memory h) = w.region(0, 0, 48, 48);
        emit log_named_uint("region 48x48 gas", g - gasleft());
        assertLt(g - gasleft(), 25_000_000);
        assertEq(t.length, 2304);
        uint256 i = uint256(uint32(y)) * 48 + uint256(uint32(x));
        assertEq(h[i], alice);
        assertEq(s[i], 0);
        vm.expectRevert("at most 2304 tiles");
        w.region(0, 0, 49, 48);
    }

    // ---------------------------------------------------------- extensions

    function testModuleNeedsApproval() public {
        Market m = new Market(w);
        w.setBag(alice, 5, 0, 0);
        vm.expectRevert("not approved by the owner of the items");
        m.steal(alice, bob);
        vm.prank(alice);
        w.approve(address(m), true);
        m.steal(alice, bob); // alice approved: her wood can move
        assertEq(w.resident(bob).wood, 1);
        vm.expectRevert("not approved by the owner of the items");
        m.steal(bob, alice); // bob did not
        vm.prank(alice);
        w.approve(address(m), false);
        vm.expectRevert("not approved by the owner of the items");
        m.steal(alice, bob);
        // approval is per module: another contract gets nothing
        Market other = new Market(w);
        vm.prank(alice);
        w.approve(address(m), true);
        vm.expectRevert("not approved by the owner of the items");
        other.steal(alice, bob);
    }

    function testModuleSwapConservesItems() public {
        Market m = new Market(w);
        w.setBag(alice, 7, 0, 1);
        w.setBag(bob, 0, 4, 2);
        vm.prank(alice);
        w.approve(address(m), true);
        vm.prank(bob);
        w.approve(address(m), true);
        uint256 before = total();
        vm.expectEmit(true, false, false, true);
        emit World.Noted(address(m), "swap done");
        m.swap(alice, bob, 0, 5, 1, 3);
        assertEq(total(), before);
        World.View memory a = w.resident(alice);
        World.View memory b = w.resident(bob);
        assertEq(a.wood, 2);
        assertEq(a.stone, 3);
        assertEq(b.wood, 5);
        assertEq(b.stone, 1);
        // positions and energy untouched
        assertEq(a.energy, 100);
        assertEq(b.energy, 100);
    }

    function testModuleCannotOverdraw() public {
        Market m = new Market(w);
        w.setBag(alice, 1, 0, 0);
        vm.prank(alice);
        w.approve(address(m), true);
        uint256 before = total();
        vm.expectRevert("not enough wood");
        m.swap(alice, bob, 0, 2, 1, 0);
        vm.prank(address(m));
        vm.expectRevert("nothing to move");
        w.moveItems(alice, bob, 0, 0);
        assertEq(total(), before);
    }

    function testDirectCallerIsTheModule() public {
        // an EOA can be a "module" too, but only for residents who approved that EOA
        w.setBag(alice, 3, 0, 0);
        vm.prank(bob);
        vm.expectRevert("not approved by the owner of the items");
        w.moveItems(alice, bob, 0, 1);
        vm.prank(alice);
        w.approve(bob, true);
        vm.prank(bob);
        w.moveItems(alice, address(0xB0B), 0, 2); // to == caller: into its module balance
        (uint32 held,,) = w.moduleItems(bob);
        assertEq(held, 2);
        assertEq(w.resident(bob).wood, 0);
        vm.prank(bob);
        w.moveItems(bob, alice, 0, 1); // pay one back out
        assertEq(w.resident(alice).wood, 2);
    }

    /// The world's books balance: residents + modules + burned == gathered, through every kind of action.
    function books() internal view returns (bool) {
        World.View[] memory p = w.residentsPage(0, 1000);
        for (uint8 item = 0; item < 3; item++) {
            uint256 s;
            for (uint256 i = 0; i < p.length; i++) {
                s += item == 0 ? p[i].wood : item == 1 ? p[i].stone : p[i].food;
            }
            s += w.burned(item);
            if (s + heldBy(item) != w.gathered(item)) return false;
        }
        return true;
    }

    address[] modules;

    function heldBy(uint8 item) internal view returns (uint256 s) {
        for (uint256 i = 0; i < modules.length; i++) {
            (uint32 a, uint32 b, uint32 c) = w.moduleItems(modules[i]);
            s += item == 0 ? a : item == 1 ? b : c;
        }
    }

    function testConservationLedger() public {
        Market m = new Market(w);
        Bank bank = new Bank(w);
        modules.push(address(m));
        modules.push(address(bank));
        vm.prank(alice);
        w.approve(address(m), true);
        vm.prank(bob);
        w.approve(address(m), true);
        vm.prank(alice);
        w.approve(address(bank), true);
        assertTrue(books());

        (int32 fx, int32 fy) = find(World.Terrain.Forest);
        (int32 rx, int32 ry) = find(World.Terrain.Rock);
        (int32 sx, int32 sy,,) = shore();
        vm.startPrank(alice);
        w.place(alice, fx, fy);
        for (uint256 i = 0; i < 5; i++) w.gather();
        w.place(alice, rx, ry);
        for (uint256 i = 0; i < 4; i++) w.gather();
        vm.stopPrank();
        vm.warp(block.timestamp + 600);
        w.place(bob, sx, sy);
        vm.startPrank(bob);
        w.gather();
        w.gather();
        vm.stopPrank();
        assertTrue(books());
        assertEq(w.gathered(0), 5);
        assertEq(w.gathered(1), 4);
        assertEq(w.gathered(2), 2);

        m.swap(alice, bob, 1, 1, 2, 1); // stone for fish
        vm.prank(bob);
        w.eat();
        vm.prank(alice);
        w.eat();
        assertTrue(books());

        vm.prank(alice);
        bank.deposit(3); // escrow into the module
        (uint32 held,,) = w.moduleItems(address(bank));
        assertEq(held, 3);
        bank.craftPlank(1); // burned by the module
        bank.payOut(bob, 1); // paid out of its own balance
        vm.prank(alice);
        bank.withdraw(1);
        assertTrue(books());
        (held,,) = w.moduleItems(address(bank));
        assertEq(held, 0);

        assertEq(w.burned(0), 1);
        assertEq(w.burned(2), 2);
        assertTrue(books());
    }

    function testModuleBalanceRules() public {
        Bank bank = new Bank(w);
        // nothing to pay out: modules start empty and cannot mint
        vm.expectRevert("module has too few");
        bank.payOut(bob, 1);
        vm.expectRevert("module has too few");
        bank.craftPlank(1);
        // deposit needs approval
        w.setBag(alice, 2, 0, 0);
        vm.prank(alice);
        vm.expectRevert("not approved by the owner of the items");
        bank.deposit(1);
        vm.prank(alice);
        w.approve(address(bank), true);
        vm.prank(alice);
        bank.deposit(2);
        // another module cannot touch the bank's holdings
        Bank other = new Bank(w);
        vm.expectRevert("not approved by the owner of the items");
        vm.prank(address(other));
        w.moveItems(address(bank), bob, 0, 1);
        // the bank can only pay out to residents
        vm.prank(address(bank));
        vm.expectRevert("no such resident");
        w.moveItems(address(bank), address(0xdead), 0, 1);
    }
}
