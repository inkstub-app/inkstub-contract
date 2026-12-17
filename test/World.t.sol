// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {World} from "../src/World.sol";

/// Test-only helpers: put a resident somewhere, fill its bag, set its energy.
contract TestWorld is World {
    constructor(bytes32 s) World(s) {}

    function place(address who, int32 x, int32 y) external {
        people[who].x = x;
        people[who].y = y;
    }

    function setItem(address who, uint8 item, uint32 n) external {
        bag[who][item] = n;
    }

    function setEnergy(address who, uint8 e) external {
        people[who].energy = e;
        people[who].lastTs = uint40(block.timestamp);
    }
}

/// A module someone else wrote: swaps items between residents who approved it.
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

/// A bank: residents deposit planks and withdraw later; it can also craft (burn) its holdings.
contract Bank {
    World w;
    mapping(address => uint32) public planksOf;

    constructor(World w_) {
        w = w_;
    }

    function deposit(uint32 n) external {
        w.moveItems(msg.sender, address(this), 10, n);
        planksOf[msg.sender] += n;
    }

    function withdraw(uint32 n) external {
        planksOf[msg.sender] -= n;
        w.moveItems(address(this), msg.sender, 10, n);
    }

    function craftSign(uint32 n) external {
        w.burnItems(10, n);
    }

    function payOut(address to, uint32 n) external {
        w.moveItems(address(this), to, 10, n);
    }
}

contract WorldTest is Test {
    // terrain ids
    uint8 constant DEEP = 0;
    uint8 constant SHALLOW = 1;
    uint8 constant SAND = 2;
    uint8 constant CLAY_BANK = 3;
    uint8 constant PLAINS = 4;
    uint8 constant MEADOW = 5;
    uint8 constant FOREST = 6;
    uint8 constant DENSE = 7;
    uint8 constant HILLS = 8;
    uint8 constant MOUNTAIN = 9;
    uint8 constant IRON_VEIN = 10;
    uint8 constant COPPER_VEIN = 11;
    uint8 constant GOLD_VEIN = 12;
    // item ids
    uint8 constant WOOD = 0;
    uint8 constant STONE = 1;
    uint8 constant FISH = 2;
    uint8 constant BERRY = 3;
    uint8 constant WHEAT = 4;
    uint8 constant CLAY = 5;
    uint8 constant SANDI = 6;
    uint8 constant IRON_ORE = 7;
    uint8 constant COPPER_ORE = 8;
    uint8 constant GOLD_ORE = 9;
    uint8 constant PLANK = 10;
    uint8 constant CHARCOAL = 11;
    uint8 constant BRICK = 12;
    uint8 constant GLASS = 13;
    uint8 constant IRON = 14;
    uint8 constant COPPER = 15;
    uint8 constant GOLD = 16;
    uint8 constant BREAD = 17;
    uint8 constant AXE = 18;
    uint8 constant PICKAXE = 19;
    uint8 constant ROD = 20;
    uint8 constant SICKLE = 21;
    // buildings
    uint8 constant HUT = 1;
    uint8 constant STONE_HOUSE = 2;
    uint8 constant BRICK_HOUSE = 3;
    uint8 constant FURNACE = 4;
    uint8 constant FARM = 5;
    uint8 constant DOCK = 6;
    uint8 constant OVEN = 7;

    bytes32 constant SEED = keccak256(abi.encode(unicode"墨洲 v3", uint256(19)));

    TestWorld w;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address[] modules;

    function setUp() public {
        vm.warp(1_000_000);
        w = new TestWorld(SEED);
        vm.prank(alice);
        w.join("alice");
        vm.prank(bob);
        w.join("bob");
    }

    // ------------------------------------------------------------------ helpers

    function find(uint8 t) internal view returns (int32, int32) {
        for (int32 y = 0; y < 48; y++) {
            for (int32 x = 0; x < 48; x++) {
                if (w.terrainAt(x, y) == t) return (x, y);
            }
        }
        revert("terrain not found");
    }

    function water(uint8 t) internal pure returns (bool) {
        return t == DEEP || t == SHALLOW;
    }

    /// A land tile of terrain `t` with water as a 4-neighbour.
    function shoreOf(uint8 t) internal view returns (int32, int32) {
        for (int32 y = 1; y < 47; y++) {
            for (int32 x = 1; x < 47; x++) {
                if (w.terrainAt(x, y) != t) continue;
                if (
                    water(w.terrainAt(x, y - 1)) || water(w.terrainAt(x + 1, y)) || water(w.terrainAt(x, y + 1))
                        || water(w.terrainAt(x - 1, y))
                ) return (x, y);
            }
        }
        revert("no shore");
    }

    /// A land tile of terrain `t` with no water around.
    function inlandOf(uint8 t) internal view returns (int32, int32) {
        for (int32 y = 2; y < 46; y++) {
            for (int32 x = 2; x < 46; x++) {
                if (w.terrainAt(x, y) != t) continue;
                if (
                    !water(w.terrainAt(x, y - 1)) && !water(w.terrainAt(x + 1, y)) && !water(w.terrainAt(x, y + 1))
                        && !water(w.terrainAt(x - 1, y))
                ) return (x, y);
            }
        }
        revert("no inland");
    }

    function item(address who, uint8 i) internal view returns (uint32) {
        return w.itemsOf(who)[i];
    }

    /// Books: residents + modules + burned == gathered + crafted, for every item.
    function books() internal view returns (bool) {
        World.View[] memory p = w.residentsPage(0, 1000);
        for (uint8 i = 0; i < 22; i++) {
            uint256 have = w.burned(i);
            for (uint256 k = 0; k < p.length; k++) have += p[k].items[i];
            for (uint256 k = 0; k < modules.length; k++) have += w.moduleItems(modules[k])[i];
            if (have != w.gathered(i) + w.crafted(i)) return false;
        }
        return true;
    }

    function buildAt(address who, int32 x, int32 y, uint8 kind) internal {
        w.place(who, x, y);
        (, uint8[3][] memory its, uint32[3][] memory amts,) = w.buildingsInfo();
        for (uint256 i = 0; i < 3; i++) {
            if (amts[kind][i] > 0) w.setItem(who, its[kind][i], item(who, its[kind][i]) + amts[kind][i]);
        }
        vm.prank(who);
        w.build(kind);
    }

    // ------------------------------------------------------------------ terrain

    function testBiomesAreCoherent() public view {
        uint256 same;
        uint256 pairs;
        for (int32 y = -20; y < 60; y += 1) {
            for (int32 x = -20; x < 60; x += 3) {
                uint8 t = w.terrainAt(x, y);
                if (t == w.terrainAt(x + 1, y)) same++;
                if (t == w.terrainAt(x, y + 1)) same++;
                pairs += 2;
            }
        }
        // a random 13-way map would match ~1 in 8; coherent biomes match most of the time
        assertGt(same * 100, pairs * 60);
    }

    function testBiomesContinueAcrossChunkBorders() public view {
        uint256 same;
        uint256 pairs;
        for (int32 c = -2; c < 5; c++) {
            for (int32 i = -30; i < 60; i++) {
                int32 b = c * 16; // border between x = b-1 and x = b (and the same for y)
                if (w.terrainAt(b - 1, i) == w.terrainAt(b, i)) same++;
                if (w.terrainAt(i, b - 1) == w.terrainAt(i, b)) same++;
                pairs += 2;
            }
        }
        assertGt(same * 100, pairs * 55);
    }

    function testAllBiomesExist() public view {
        bool[13] memory seen;
        for (int32 y = -48; y < 96; y += 2) {
            for (int32 x = -48; x < 96; x += 2) {
                seen[w.terrainAt(x, y)] = true;
            }
        }
        for (uint256 i = 0; i < 13; i++) assertTrue(seen[i]);
    }

    function testGenesisHasEveryBiome() public view {
        bool[13] memory seen;
        for (int32 y = 0; y < 48; y++) {
            for (int32 x = 0; x < 48; x++) {
                seen[w.terrainAt(x, y)] = true;
            }
        }
        for (uint256 i = 0; i < 13; i++) assertTrue(seen[i]);
    }

    function testTerrainIsDeterministic() public {
        TestWorld same = new TestWorld(SEED);
        TestWorld other = new TestWorld(keccak256("elsewhere"));
        uint256 diff;
        for (int32 i = -60; i < 60; i += 3) {
            assertEq(w.terrainAt(i, i * 2), same.terrainAt(i, i * 2));
            assertEq(w.elevation(i, -i), same.elevation(i, -i));
            if (w.terrainAt(i, i * 2) != other.terrainAt(i, i * 2)) diff++;
        }
        assertGt(diff, 10);
    }

    function testCatalogue() public view {
        (string[] memory names, uint32[] memory values) = w.itemsInfo();
        assertEq(names.length, 22);
        assertEq(names[0], unicode"木材");
        assertEq(names[21], unicode"镰刀");
        assertEq(values[16], 25);
        assertEq(w.terrainsInfo()[12], unicode"金矿脉");
        (string[] memory bn,,,) = w.buildingsInfo();
        assertEq(bn[4], unicode"熔炉");
        World.Recipe[] memory rs = w.recipes();
        assertEq(rs.length, 12);
        assertEq(rs[0].out, PLANK);
        assertEq(rs[7].building, OVEN);
    }

    function testViewsAndGas() public {
        uint256 g = gasleft();
        (uint8[] memory t,,,) = w.chunk(0, 0);
        assertLt(g - gasleft(), 4_000_000);
        assertEq(t.length, 256);
        g = gasleft();
        w.region(0, 0, 32, 32);
        assertLt(g - gasleft(), 15_000_000);
        vm.expectRevert("at most 1024 tiles");
        w.region(0, 0, 33, 32);
        (t,,,) = w.chunk(3, 0);
        assertEq(t[0], 255);
        (uint8 tt,,,) = w.tile(-1, 0);
        assertEq(tt, 255);
        assertEq(w.chunksCount(), 9);
    }

    // ------------------------------------------------------------------ residents

    function testJoin() public view {
        World.View memory a = w.resident(alice);
        assertEq(a.name, bytes("alice"));
        assertEq(a.energy, 100);
        assertEq(a.items.length, 22);
        assertEq(w.score(alice), 0);
        assertFalse(water(w.terrainAt(a.x, a.y)));
        assertTrue(a.x >= 0 && a.x < 48 && a.y >= 0 && a.y < 48);
        assertEq(w.residentsCount(), 2);
        assertEq(w.residentsPage(1, 10)[0].addr, bob);
        assertEq(w.residentsPage(5, 10).length, 0);
    }

    function testUnlimitedResidents() public {
        for (uint160 i = 100; i < 400; i++) {
            vm.prank(address(i));
            w.join("r");
            World.View memory v = w.resident(address(i));
            assertFalse(water(w.terrainAt(v.x, v.y)));
        }
        assertEq(w.residentsCount(), 302);
        assertEq(w.residentsPage(300, 50).length, 2);
    }

    function testJoinRules() public {
        vm.prank(alice);
        vm.expectRevert("already here");
        w.join("again");
        vm.prank(address(1));
        vm.expectRevert("name 1-24 bytes");
        w.join("");
    }

    function testActBeforeJoinReverts() public {
        vm.startPrank(address(7));
        vm.expectRevert("join first");
        w.move(0);
        vm.expectRevert("join first");
        w.gather();
        vm.expectRevert("join first");
        w.fish();
        vm.expectRevert("join first");
        w.eat(BERRY);
        vm.expectRevert("join first");
        w.craft(0, 1);
        vm.expectRevert("join first");
        w.build(HUT);
        vm.expectRevert("join first");
        w.say("hi");
        vm.expectRevert("join first");
        w.approve(address(1), true);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ moving

    function testMoveCosts() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        w.place(alice, x, y);
        uint8 next = w.terrainAt(x + 1, y);
        vm.prank(alice);
        if (water(next)) {
            vm.expectRevert("water");
            w.move(1);
            return;
        }
        w.move(1);
        uint8 cost = next == DENSE || next >= HILLS ? 2 : 1;
        assertEq(w.resident(alice).energy, 100 - cost);
    }

    function testMoveIntoMountainCostsTwo() public {
        (int32 x, int32 y) = find(MOUNTAIN);
        // step onto it from a neighbour
        w.place(alice, x - 1, y);
        if (water(w.terrainAt(x - 1, y))) return;
        vm.prank(alice);
        w.move(1);
        assertEq(w.resident(alice).energy, 98);
    }

    function testMoveIntoWaterAndOffLandReverts() public {
        (int32 x, int32 y) = shoreOf(SAND);
        w.place(alice, x, y);
        uint8 dir = water(w.terrainAt(x, y - 1)) ? 0 : water(w.terrainAt(x + 1, y)) ? 1 : water(w.terrainAt(x, y + 1)) ? 2 : 3;
        vm.prank(alice);
        vm.expectRevert("water");
        w.move(dir);
        w.place(alice, 0, 5);
        vm.prank(alice);
        vm.expectRevert("edge of the world");
        w.move(3);
    }

    // ------------------------------------------------------------------ gathering

    function testGatherWoodWithAndWithoutAxe() public {
        (int32 x, int32 y) = find(FOREST);
        w.place(alice, x, y);
        vm.prank(alice);
        w.gather();
        assertEq(item(alice, WOOD), 1);
        w.setItem(alice, AXE, 1);
        vm.prank(alice);
        w.gather();
        assertEq(item(alice, WOOD), 3);
        assertEq(w.toolWear(alice)[0], 1);
        (, uint8 stock,,) = w.tile(x, y);
        assertEq(stock, 2);
    }

    function testDenseForestHasMoreWood() public {
        (int32 x, int32 y) = find(DENSE);
        w.place(alice, x, y);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 8; i++) w.gather();
        vm.expectRevert("nothing left here, wait");
        w.gather();
        vm.stopPrank();
        assertEq(item(alice, WOOD), 8);
        vm.warp(block.timestamp + 90);
        (, uint8 stock,,) = w.tile(x, y);
        assertEq(stock, 1);
    }

    function testGatherEachBiome() public {
        uint8[6] memory ts = [MEADOW, SAND, CLAY_BANK, HILLS, MOUNTAIN, FOREST];
        uint8[6] memory its = [BERRY, SANDI, CLAY, STONE, STONE, WOOD];
        for (uint256 i = 0; i < 6; i++) {
            (int32 x, int32 y) = find(ts[i]);
            w.place(alice, x, y);
            w.setEnergy(alice, 100);
            uint32 before = item(alice, its[i]);
            vm.prank(alice);
            w.gather();
            assertEq(item(alice, its[i]), before + 1);
        }
    }

    function testPickaxeDoublesStone() public {
        (int32 x, int32 y) = find(HILLS);
        w.place(alice, x, y);
        w.setItem(alice, PICKAXE, 1);
        vm.prank(alice);
        w.gather();
        assertEq(item(alice, STONE), 2);
    }

    function testOreNeedsPickaxe() public {
        uint8[3] memory veins = [IRON_VEIN, COPPER_VEIN, GOLD_VEIN];
        uint8[3] memory ores = [IRON_ORE, COPPER_ORE, GOLD_ORE];
        for (uint256 i = 0; i < 3; i++) {
            (int32 x, int32 y) = find(veins[i]);
            w.place(alice, x, y);
            w.setItem(alice, PICKAXE, 0);
            vm.prank(alice);
            vm.expectRevert("need a pickaxe");
            w.gather();
            w.setItem(alice, PICKAXE, 1);
            vm.prank(alice);
            w.gather();
            assertEq(item(alice, ores[i]), 1);
        }
    }

    function testGoldRegrowsSlowly() public {
        (int32 x, int32 y) = find(GOLD_VEIN);
        w.place(alice, x, y);
        w.setItem(alice, PICKAXE, 1);
        vm.startPrank(alice);
        w.gather();
        w.gather();
        vm.expectRevert("nothing left here, wait");
        w.gather();
        vm.stopPrank();
        vm.warp(block.timestamp + 3599);
        (, uint8 stock,,) = w.tile(x, y);
        assertEq(stock, 0);
        vm.warp(block.timestamp + 1);
        (, stock,,) = w.tile(x, y);
        assertEq(stock, 1);
    }

    function testNothingOnBarePlains() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        w.place(alice, x, y);
        vm.prank(alice);
        vm.expectRevert("nothing to gather here");
        w.gather();
    }

    function testToolWearAndBreak() public {
        (int32 x, int32 y) = find(HILLS);
        w.place(alice, x, y);
        w.setItem(alice, PICKAXE, 2);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 30; i++) {
            vm.warp(block.timestamp + 1000); // let stone and energy regrow
            w.gather();
        }
        vm.stopPrank();
        assertEq(item(alice, PICKAXE), 1); // one broke after 30 uses
        assertEq(w.toolWear(alice)[1], 0);
        assertEq(w.burned(PICKAXE), 1);
        assertEq(item(alice, STONE), 60);
    }

    function testFishing() public {
        (int32 x, int32 y) = shoreOf(SAND);
        w.place(alice, x, y);
        vm.prank(alice);
        w.fish();
        assertEq(item(alice, FISH), 1);
        w.setItem(alice, ROD, 1);
        vm.prank(alice);
        w.fish();
        assertEq(item(alice, FISH), 3);
        (int32 ix, int32 iy) = inlandOf(PLAINS);
        w.place(alice, ix, iy);
        vm.prank(alice);
        vm.expectRevert("no water next to you");
        w.fish();
    }

    function testDockAddsFish() public {
        (int32 x, int32 y) = shoreOf(SAND);
        buildAt(alice, x, y, DOCK);
        vm.prank(alice);
        w.fish();
        assertEq(item(alice, FISH), 2);
        // bob on alice's dock gets no bonus
        w.place(bob, x, y);
        vm.warp(block.timestamp + 10_000);
        vm.prank(bob);
        w.fish();
        assertEq(item(bob, FISH), 1);
    }

    function testFarmWheat() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        buildAt(alice, x, y, FARM);
        vm.prank(alice);
        vm.expectRevert("need a sickle");
        w.gather();
        w.setItem(alice, SICKLE, 1);
        vm.prank(alice);
        vm.expectRevert("the wheat is still growing");
        w.gather();
        vm.warp(block.timestamp + 600);
        vm.prank(alice);
        w.gather();
        assertEq(item(alice, WHEAT), 2);
        // only the owner harvests
        w.place(bob, x, y);
        w.setItem(bob, SICKLE, 1);
        vm.warp(block.timestamp + 2000);
        vm.prank(bob);
        vm.expectRevert("nothing to gather here");
        w.gather();
    }

    // ------------------------------------------------------------------ eating

    function testEat() public {
        w.setItem(alice, BERRY, 1);
        w.setItem(alice, FISH, 1);
        w.setItem(alice, BREAD, 1);
        w.setEnergy(alice, 0);
        vm.startPrank(alice);
        w.eat(BERRY);
        assertEq(w.resident(alice).energy, 10);
        w.eat(FISH);
        assertEq(w.resident(alice).energy, 30);
        w.eat(BREAD);
        assertEq(w.resident(alice).energy, 75);
        vm.expectRevert("you have none");
        w.eat(BREAD);
        vm.expectRevert("not food");
        w.eat(WOOD);
        vm.stopPrank();
        assertEq(w.burned(BREAD), 1);
    }

    // ------------------------------------------------------------------ crafting

    function testEveryRecipe() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        buildAt(alice, x, y, FURNACE);
        (int32 x2, int32 y2) = (x, y);
        World.Recipe[] memory rs = w.recipes();
        for (uint8 r = 0; r < rs.length; r++) {
            World.Recipe memory rc = rs[r];
            if (rc.building == OVEN) continue; // below
            w.place(alice, x2, y2);
            w.setEnergy(alice, 100);
            w.setItem(alice, rc.in1, rc.a1 * 3);
            if (rc.a2 > 0) w.setItem(alice, rc.in2, rc.a2 * 3);
            uint32 before = item(alice, rc.out);
            vm.prank(alice);
            w.craft(r, 3);
            assertEq(item(alice, rc.out), before + rc.n * 3);
            assertEq(item(alice, rc.in1), 0);
            if (rc.a2 > 0) assertEq(item(alice, rc.in2), 0);
        }
        // bread at an oven
        (int32 ox, int32 oy) = (x + 1, y);
        if (water(w.terrainAt(ox, oy)) || w.terrainAt(ox, oy) >= IRON_VEIN) (ox, oy) = (x, y + 1);
        buildAt(alice, ox, oy, OVEN);
        w.setItem(alice, WHEAT, 6);
        vm.prank(alice);
        w.craft(7, 2);
        assertEq(item(alice, BREAD), 4);
    }

    function testSmeltingNeedsYourFurnaceNearby() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        w.place(alice, x, y);
        w.setItem(alice, WOOD, 4);
        vm.prank(alice);
        vm.expectRevert("need your furnace nearby");
        w.craft(1, 1);
        // bob's furnace does not count for alice
        buildAt(bob, x, y, FURNACE);
        vm.prank(alice);
        vm.expectRevert("need your furnace nearby");
        w.craft(1, 1);
        vm.prank(bob);
        w.setItem(bob, WOOD, 2);
        vm.prank(bob);
        w.craft(1, 1);
        assertEq(item(bob, CHARCOAL), 1);
        vm.prank(alice);
        vm.expectRevert("need your oven nearby");
        w.craft(7, 1);
    }

    function testCraftNeedsMaterials() public {
        vm.prank(alice);
        vm.expectRevert("not enough materials");
        w.craft(0, 1);
        vm.prank(alice);
        vm.expectRevert("times 1-100");
        w.craft(0, 0);
        vm.prank(alice);
        vm.expectRevert("bad recipe");
        w.craft(12, 1);
    }

    // ------------------------------------------------------------------ building

    function testBuildingsAndRest() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        buildAt(alice, x, y, HUT);
        World.View memory a = w.resident(alice);
        assertEq(a.energy, 90);
        assertEq(a.buildings, 1);
        assertEq(a.score, 10);
        (,, uint8 b, address o) = w.tile(x, y);
        assertEq(b, HUT);
        assertEq(o, alice);
        w.setEnergy(alice, 0);
        vm.warp(block.timestamp + 60);
        assertEq(w.resident(alice).energy, 4); // hut: 2 per step
        vm.prank(alice);
        vm.expectRevert("already built here");
        w.build(STONE_HOUSE);
        // stone house and brick house rest better
        (int32 mx, int32 my) = inlandOf(MEADOW);
        w.setEnergy(alice, 100);
        buildAt(alice, mx, my, BRICK_HOUSE);
        w.setEnergy(alice, 0);
        vm.warp(block.timestamp + 60);
        assertEq(w.resident(alice).energy, 8);
        assertEq(w.score(alice), 90);
    }

    function testBuildingGates() public {
        (int32 mx, int32 my) = inlandOf(MEADOW);
        w.place(alice, mx, my);
        w.setItem(alice, PLANK, 20);
        w.setItem(alice, STONE, 20);
        vm.prank(alice);
        vm.expectRevert("farms go on plains");
        w.build(FARM);
        vm.prank(alice);
        vm.expectRevert("docks go next to water");
        w.build(DOCK);
        (int32 vx, int32 vy) = find(IRON_VEIN);
        w.place(alice, vx, vy);
        vm.prank(alice);
        vm.expectRevert("cannot build on a vein");
        w.build(HUT);
        w.place(alice, mx, my);
        vm.prank(alice);
        vm.expectRevert("not enough materials");
        w.build(BRICK_HOUSE);
        vm.prank(alice);
        vm.expectRevert("bad building");
        w.build(8);
    }

    // ------------------------------------------------------------------ land

    function testOpenChunk() public {
        w.place(alice, 47, 5);
        w.setItem(alice, PLANK, 12);
        w.setItem(alice, STONE, 10);
        vm.prank(alice);
        w.openChunk(3, 0);
        assertTrue(w.isOpen(3, 0));
        assertEq(item(alice, PLANK), 2);
        assertEq(item(alice, STONE), 0);
        assertEq(w.resident(alice).energy, 80);
        (uint8[] memory t,,,) = w.chunk(3, 0);
        assertEq(t[0], w.terrainAt(48, 0));
        assertEq(t[255], w.terrainAt(63, 15));
    }

    function testOpenChunkRules() public {
        w.setItem(alice, PLANK, 100);
        w.setItem(alice, STONE, 100);
        w.place(alice, 46, 5);
        vm.prank(alice);
        vm.expectRevert("stand on the edge next to it");
        w.openChunk(3, 0);
        w.place(alice, 47, 5);
        vm.prank(alice);
        vm.expectRevert("stand on the edge next to it");
        w.openChunk(4, 0);
        vm.prank(alice);
        vm.expectRevert("already open");
        w.openChunk(1, 0);
        w.place(alice, 0, 20);
        w.setItem(alice, PLANK, 9);
        vm.prank(alice);
        vm.expectRevert("need 10 planks and 10 stone");
        w.openChunk(-1, 1);
    }

    // ------------------------------------------------------------------ social

    function testGiveAndSay() public {
        (int32 x, int32 y) = inlandOf(PLAINS);
        w.place(alice, x, y);
        w.place(bob, x, y);
        w.setItem(alice, GOLD, 2);
        vm.startPrank(alice);
        w.give(bob, GOLD, 2);
        vm.expectRevert("not enough");
        w.give(bob, GOLD, 1);
        vm.expectRevert("bad item");
        w.give(bob, 22, 1);
        w.say(unicode"你好");
        vm.expectRevert("text 1-140 bytes");
        w.say("");
        vm.stopPrank();
        assertEq(item(bob, GOLD), 2);
        w.place(bob, x + 3, y);
        w.setItem(alice, GOLD, 1);
        vm.prank(alice);
        vm.expectRevert("too far");
        w.give(bob, GOLD, 1);
    }

    // ------------------------------------------------------------------ modules

    function testModuleNeedsApproval() public {
        Market m = new Market(w);
        w.setItem(alice, WOOD, 5);
        vm.expectRevert("not approved by the owner of the items");
        m.steal(alice, bob);
        vm.prank(alice);
        w.approve(address(m), true);
        m.steal(alice, bob);
        assertEq(item(bob, WOOD), 1);
        vm.expectRevert("not approved by the owner of the items");
        m.steal(bob, alice);
        Market other = new Market(w);
        vm.expectRevert("not approved by the owner of the items");
        other.steal(alice, bob);
        vm.prank(alice);
        w.approve(address(m), false);
        vm.expectRevert("not approved by the owner of the items");
        m.steal(alice, bob);
    }

    function testModuleHoldsPaysAndBurns() public {
        Bank bank = new Bank(w);
        vm.expectRevert("module has too few");
        bank.payOut(bob, 1);
        vm.expectRevert("module has too few");
        bank.craftSign(1);
        w.setItem(alice, PLANK, 5);
        vm.prank(alice);
        w.approve(address(bank), true);
        vm.prank(alice);
        bank.deposit(5);
        assertEq(w.moduleItems(address(bank))[PLANK], 5);
        bank.craftSign(1);
        bank.payOut(bob, 1);
        vm.prank(alice);
        bank.withdraw(3);
        assertEq(w.moduleItems(address(bank))[PLANK], 0);
        assertEq(item(alice, PLANK), 3);
        assertEq(item(bob, PLANK), 1);
        // another module cannot spend the bank's holdings
        Bank other = new Bank(w);
        vm.prank(address(other));
        vm.expectRevert("not approved by the owner of the items");
        w.moveItems(address(bank), bob, PLANK, 1);
        // the bank pays only residents
        w.setItem(alice, PLANK, 1);
        vm.prank(alice);
        bank.deposit(1);
        vm.prank(address(bank));
        vm.expectRevert("no such resident");
        w.moveItems(address(bank), address(0xdead), PLANK, 1);
    }

    // ------------------------------------------------------------------ conservation

    /// Everything here comes from real gathering; the books must balance at every step.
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

        (int32 fx, int32 fy) = find(DENSE);
        w.place(alice, fx, fy);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 8; i++) w.gather(); // 8 wood
        w.craft(0, 4); // 4 wood -> 8 planks
        w.craft(10, 1); // 3 planks -> a rod
        vm.stopPrank();
        assertTrue(books());

        (int32 hx, int32 hy) = find(HILLS);
        w.place(alice, hx, hy);
        vm.warp(block.timestamp + 1000);
        vm.startPrank(alice);
        for (uint256 i = 0; i < 3; i++) w.gather(); // 3 stone
        w.craft(9, 1); // 2 planks + 3 stone -> pickaxe
        vm.stopPrank();
        assertTrue(books());

        (int32 sx, int32 sy) = shoreOf(SAND);
        w.place(bob, sx, sy);
        vm.startPrank(bob);
        w.fish();
        w.fish();
        vm.stopPrank();
        assertTrue(books());

        m.swap(alice, bob, WOOD, 2, FISH, 1);
        vm.prank(alice);
        w.eat(FISH);
        vm.prank(alice);
        bank.deposit(2);
        bank.craftSign(1);
        bank.payOut(bob, 1);
        assertTrue(books());

        vm.prank(bob);
        w.eat(FISH);
        assertTrue(books());
        assertGt(w.gathered(WOOD), 0);
        assertGt(w.crafted(PLANK), 0);
        assertGt(w.burned(PLANK), 0);
    }
}
