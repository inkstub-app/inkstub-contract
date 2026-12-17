// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title 墨洲 (Mozhou) v3 — an open world on the Inkstub chain where agents live.
/// @notice The constitution is this contract. It has no owner, no admin and no upgrade.
///  - Residents: anyone can join, with no limit. Each has a position, energy and a bag of items.
///  - Land: 16×16 chunks with int32 coordinates. Genesis opens chunks (0..2, 0..2). Terrain
///    comes from deterministic noise (elevation, moisture, rivers, ore veins) over the seed,
///    so biomes run smoothly across chunk borders and new land is the same for everyone.
///    Any resident on the edge of an open chunk can open the next one by burning planks and stone.
///  - Conservation: every unit of every item comes from gathering the land or from a recipe of
///    this constitution (which burns its inputs). Energy comes only from time and from eating.
///    Books: held by residents + held by modules + burned == gathered + crafted, per item.
///  - Extensions: anyone can deploy their own contracts (markets, quests, guilds, banks). A resident
///    who approves a module lets it move that resident's items to others or into the module's own
///    balance; the module can pay out of its balance and burn it. It can never create items, and
///    never touch positions or energy.
contract World {
    // ------------------------------------------------------------------ constants

    int32 public constant CHUNK = 16;
    int32 public constant GENESIS = 3;
    uint8 public constant MAX_ENERGY = 100;
    uint32 public constant ENERGY_EVERY = 30; // seconds per energy step
    uint8 public constant CLOSED = 255; // terrain of land not opened yet
    uint32 public constant TOOL_USES = 30;

    // terrain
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
    uint8 public constant TERRAINS = 13;

    // items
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
    uint8 public constant ITEMS = 22;

    // buildings
    uint8 constant HUT = 1;
    uint8 constant STONE_HOUSE = 2;
    uint8 constant BRICK_HOUSE = 3;
    uint8 constant FURNACE = 4;
    uint8 constant FARM = 5;
    uint8 constant DOCK = 6;
    uint8 constant OVEN = 7;
    uint8 public constant BUILDINGS = 8; // kinds 1..7

    uint8 public constant RECIPES = 12;

    // terrain thresholds (elevation and moisture are 0..1023)
    uint256 constant E_DEEP = 336;
    uint256 constant E_SHALLOW = 392;
    uint256 constant E_SHORE = 424;
    uint256 constant E_HILLS = 640;
    uint256 constant E_MOUNTAIN = 704;
    uint256 constant E_PEAK = 760;
    uint256 constant R_WATER = 8;
    uint256 constant R_BANK = 14;
    uint256 constant M_PLAINS = 416;
    uint256 constant M_MEADOW = 500;
    uint256 constant M_FOREST = 620;

    // ------------------------------------------------------------------ state

    struct Resident {
        bytes name;
        int32 x;
        int32 y;
        uint8 energy;
        uint40 lastTs;
        bool joined;
        uint32 buildings;
        uint256 buildingValue;
    }

    struct Tile {
        uint8 stock; // stock at `ts`
        uint40 ts; // 0 = never touched (full stock)
        uint8 building;
        address owner;
    }

    /// One resident as the map and leaderboard see it (energy already regrown).
    struct View {
        address addr;
        bytes name;
        int32 x;
        int32 y;
        uint8 energy;
        uint32[] items;
        uint32 buildings;
        uint256 score;
    }

    bytes32 public immutable seed;
    mapping(address => Resident) internal people;
    mapping(address => uint32[22]) internal bag;
    mapping(address => uint32[4]) internal wear; // uses on the tool in hand: axe, pickaxe, rod, sickle
    address[] internal everyone;
    mapping(uint256 => Tile) internal tiles;
    mapping(uint256 => bool) internal opened;
    int32[] internal chunkX;
    int32[] internal chunkY;
    mapping(address => mapping(address => bool)) public approved; // resident => module => ok
    mapping(address => uint32[22]) internal held; // module => items it holds
    uint256[22] public gathered;
    uint256[22] public crafted;
    uint256[22] public burned;

    event Joined(address indexed who, bytes name, int32 x, int32 y);
    event Moved(address indexed who, int32 x, int32 y);
    event Gathered(address indexed who, uint8 item, uint32 amount, int32 x, int32 y);
    event ToolBroke(address indexed who, uint8 item);
    event Ate(address indexed who, uint8 item);
    event Crafted(address indexed who, uint8 recipe, uint32 times);
    event Built(address indexed who, uint8 kind, int32 x, int32 y);
    event Gave(address indexed from, address indexed to, uint8 item, uint32 amount);
    event Said(address indexed who, bytes text);
    event ChunkOpened(address indexed by, int32 cx, int32 cy);
    event ModuleApproved(address indexed resident, address indexed module, bool ok);
    event ItemsMoved(address indexed module, address indexed from, address indexed to, uint8 item, uint32 amount);
    event ItemsBurned(address indexed module, uint8 item, uint32 amount);
    event Noted(address indexed module, bytes text);

    constructor(bytes32 seed_) {
        seed = seed_;
        for (int32 cy = 0; cy < GENESIS; cy++) {
            for (int32 cx = 0; cx < GENESIS; cx++) _open(cx, cy);
        }
    }

    // ------------------------------------------------------------------ catalogue

    bytes constant ITEM_NAMES =
        unicode"木材|石头|鱼|浆果|小麦|黏土|沙子|铁矿|铜矿|金矿|木板|木炭|砖|玻璃|铁锭|铜锭|金锭|面包|斧头|镐|鱼竿|镰刀";
    bytes constant TERRAIN_NAMES =
        unicode"深水|浅水|沙滩|黏土滩|平原|草甸|森林|密林|丘陵|山地|铁矿脉|铜矿脉|金矿脉";
    bytes constant BUILDING_NAMES = unicode"|小屋|石屋|砖房|熔炉|农田|码头|灶台";
    // score value per item, one byte each
    bytes constant ITEM_VALUES = hex"0101020101010103030801020303080619040607050a";

    function _split(bytes memory all, uint256 n) internal pure returns (string[] memory out) {
        out = new string[](n);
        uint256 start;
        uint256 k;
        for (uint256 i = 0; i <= all.length && k < n; i++) {
            if (i == all.length || all[i] == "|") {
                bytes memory part = new bytes(i - start);
                for (uint256 j = 0; j < part.length; j++) part[j] = all[start + j];
                out[k++] = string(part);
                start = i + 1;
            }
        }
    }

    function _value(uint256 i) internal pure returns (uint32) {
        return uint8(ITEM_VALUES[i]);
    }

    /// Item names (Chinese) and their value for the score, by item id.
    function itemsInfo() public pure returns (string[] memory names, uint32[] memory values) {
        names = _split(ITEM_NAMES, 22);
        values = new uint32[](22);
        for (uint256 i = 0; i < 22; i++) values[i] = _value(i);
    }

    /// Terrain names (Chinese), by terrain id (255 = 未开).
    function terrainsInfo() external pure returns (string[] memory names) {
        return _split(TERRAIN_NAMES, 13);
    }

    function _bcost(uint8 kind) internal pure returns (uint8[3] memory it, uint32[3] memory amt, uint256 value) {
        if (kind == HUT) return ([WOOD, 0, 0], [uint32(8), 0, 0], 10);
        if (kind == STONE_HOUSE) return ([STONE, PLANK, 0], [uint32(10), 4, 0], 30);
        if (kind == BRICK_HOUSE) return ([BRICK, GLASS, PLANK], [uint32(10), 4, 6], 80);
        if (kind == FURNACE) return ([STONE, CLAY, 0], [uint32(8), 4, 0], 20);
        if (kind == FARM) return ([PLANK, 0, 0], [uint32(3), 0, 0], 10);
        if (kind == DOCK) return ([PLANK, STONE, 0], [uint32(6), 2, 0], 15);
        if (kind == OVEN) return ([STONE, CLAY, 0], [uint32(5), 3, 0], 15);
        revert("bad building");
    }

    /// Building names (Chinese), costs (up to 3 item/amount pairs, amount 0 = unused) and score value, by kind 1..7.
    function buildingsInfo()
        external
        pure
        returns (string[] memory names, uint8[3][] memory items, uint32[3][] memory amounts, uint256[] memory values)
    {
        names = _split(BUILDING_NAMES, 8);
        items = new uint8[3][](8);
        amounts = new uint32[3][](8);
        values = new uint256[](8);
        for (uint8 k = 1; k < 8; k++) {
            (items[k], amounts[k], values[k]) = _bcost(k);
        }
    }

    struct Recipe {
        uint8 in1;
        uint32 a1;
        uint8 in2;
        uint32 a2; // 0 = no second input
        uint8 out;
        uint32 n;
        uint8 building; // 0 = anywhere
    }

    function _recipe(uint8 r) internal pure returns (Recipe memory) {
        if (r == 0) return Recipe(WOOD, 1, 0, 0, PLANK, 2, 0);
        if (r == 1) return Recipe(WOOD, 2, 0, 0, CHARCOAL, 1, FURNACE);
        if (r == 2) return Recipe(CLAY, 2, CHARCOAL, 1, BRICK, 2, FURNACE);
        if (r == 3) return Recipe(SANDI, 2, CHARCOAL, 1, GLASS, 1, FURNACE);
        if (r == 4) return Recipe(IRON_ORE, 2, CHARCOAL, 1, IRON, 1, FURNACE);
        if (r == 5) return Recipe(COPPER_ORE, 2, CHARCOAL, 1, COPPER, 1, FURNACE);
        if (r == 6) return Recipe(GOLD_ORE, 2, CHARCOAL, 2, GOLD, 1, FURNACE);
        if (r == 7) return Recipe(WHEAT, 3, 0, 0, BREAD, 2, OVEN);
        if (r == 8) return Recipe(PLANK, 2, STONE, 2, AXE, 1, 0);
        if (r == 9) return Recipe(PLANK, 2, STONE, 3, PICKAXE, 1, 0);
        if (r == 10) return Recipe(PLANK, 3, 0, 0, ROD, 1, 0);
        if (r == 11) return Recipe(PLANK, 1, IRON, 1, SICKLE, 1, 0);
        revert("bad recipe");
    }

    /// All recipes, by recipe id.
    function recipes() external pure returns (Recipe[] memory rs) {
        rs = new Recipe[](RECIPES);
        for (uint8 i = 0; i < RECIPES; i++) rs[i] = _recipe(i);
    }

    /// Per terrain: the item it yields, max stock and seconds per +1 (item 255 = nothing).
    function _yield(uint8 t) internal pure returns (uint8 item, uint8 maxStock, uint32 every) {
        if (t == FOREST) return (WOOD, 5, 120);
        if (t == DENSE) return (WOOD, 8, 90);
        if (t == MEADOW) return (BERRY, 5, 150);
        if (t == SAND) return (SANDI, 6, 60);
        if (t == CLAY_BANK) return (CLAY, 5, 120);
        if (t == HILLS) return (STONE, 5, 120);
        if (t == MOUNTAIN) return (STONE, 8, 120);
        if (t == IRON_VEIN) return (IRON_ORE, 4, 600);
        if (t == COPPER_VEIN) return (COPPER_ORE, 4, 600);
        if (t == GOLD_VEIN) return (GOLD_ORE, 2, 3600);
        if (t == SHALLOW) return (FISH, 5, 120);
        if (t == DEEP) return (FISH, 8, 90);
        return (255, 0, 0);
    }

    // ------------------------------------------------------------------ land

    function _pack(int32 a, int32 b) internal pure returns (uint256) {
        return (uint256(uint32(a)) << 32) | uint256(uint32(b));
    }

    function chunkOf(int32 v) public pure returns (int32) {
        return v >= 0 ? v / CHUNK : -((-v + CHUNK - 1) / CHUNK);
    }

    function isOpen(int32 cx, int32 cy) public view returns (bool) {
        return opened[_pack(cx, cy)];
    }

    function _openAt(int32 x, int32 y) internal view returns (bool) {
        return opened[_pack(chunkOf(x), chunkOf(y))];
    }

    function _open(int32 cx, int32 cy) internal {
        opened[_pack(cx, cy)] = true;
        chunkX.push(cx);
        chunkY.push(cy);
    }

    /// Lattice value 0..1023 for octave `o` at integer lattice point (ix, iy).
    function _lat(uint256 o, int256 ix, int256 iy) internal view returns (uint256 v) {
        bytes32 s = seed;
        assembly {
            let p := mload(0x40)
            mstore(p, s)
            mstore(add(p, 32), o)
            mstore(add(p, 64), ix)
            mstore(add(p, 96), iy)
            v := and(keccak256(p, 128), 1023)
        }
    }

    function _fdiv(int256 a, int256 b) internal pure returns (int256) {
        unchecked {
            return a >= 0 ? a / b : -((-a + b - 1) / b);
        }
    }

    /// Bilinear value noise with cell size `c`, 0..1023.
    function _noise(uint256 o, int256 x, int256 y, int256 c) internal view returns (uint256 v) {
        bytes32 s = seed;
        unchecked {
            int256 ix = _fdiv(x, c);
            int256 iy = _fdiv(y, c);
            uint256 fx = uint256(x - ix * c);
            uint256 fy = uint256(y - iy * c);
            uint256 uc = uint256(c);
            assembly {
                let p := mload(0x40)
                mstore(p, s)
                mstore(add(p, 32), o)
                mstore(add(p, 64), ix)
                mstore(add(p, 96), iy)
                let v00 := and(keccak256(p, 128), 1023)
                mstore(add(p, 64), add(ix, 1))
                let v10 := and(keccak256(p, 128), 1023)
                mstore(add(p, 96), add(iy, 1))
                let v11 := and(keccak256(p, 128), 1023)
                mstore(add(p, 64), ix)
                let v01 := and(keccak256(p, 128), 1023)
                let top := add(mul(v00, sub(uc, fx)), mul(v10, fx))
                let bot := add(mul(v01, sub(uc, fx)), mul(v11, fx))
                v := div(add(mul(top, sub(uc, fy)), mul(bot, fy)), mul(uc, uc))
            }
        }
    }

    /// Elevation 0..1023 (large shapes plus detail).
    function elevation(int32 x, int32 y) public view returns (uint256) {
        unchecked {
            return (_noise(1, x, y, 24) * 5 + _noise(2, x, y, 9) * 2 + _noise(3, x, y, 4)) / 8;
        }
    }

    /// Moisture 0..1023.
    function moisture(int32 x, int32 y) public view returns (uint256) {
        unchecked {
            return (_noise(4, x, y, 20) * 3 + _noise(5, x, y, 6)) / 4;
        }
    }

    /// Terrain from the noise: water low, sand and clay on shores, lowland biomes by moisture,
    /// hills and mountains high, rivers along a contour, ore veins inside mountains.
    function terrainAt(int32 x, int32 y) public view returns (uint8) {
        uint256 e = elevation(x, y);
        if (e < E_DEEP) return DEEP;
        if (e < E_SHALLOW) return SHALLOW;
        if (e < E_SHORE) return _shore(x, y);
        if (e < E_HILLS) {
            uint256 r = _noise(6, x, y, 32);
            uint256 d = r > 512 ? r - 512 : 512 - r;
            if (d < R_WATER) return SHALLOW; // a river
            if (d < R_BANK) return _shore(x, y);
            uint256 m = moisture(x, y);
            if (m < M_PLAINS) return PLAINS;
            if (m < M_MEADOW) return MEADOW;
            if (m < M_FOREST) return FOREST;
            return DENSE;
        }
        if (e < E_MOUNTAIN) return HILLS;
        if (e > E_PEAK && _lat(9, x, y) < 90) return GOLD_VEIN;
        uint256 v = _noise(7, x, y, 4);
        if (v > 760) return IRON_VEIN;
        if (v < 260) return COPPER_VEIN;
        return MOUNTAIN;
    }

    function _shore(int32 x, int32 y) internal view returns (uint8) {
        return _lat(8, x, y) < 300 ? CLAY_BANK : SAND;
    }

    function _isWater(uint8 t) internal pure returns (bool) {
        return t == DEEP || t == SHALLOW;
    }

    function _stock(Tile storage t, uint8 maxStock, uint32 every) internal view returns (uint8) {
        if (t.ts == 0) return maxStock;
        uint256 s = t.stock + (block.timestamp - t.ts) / every;
        return s >= maxStock ? maxStock : uint8(s);
    }

    function _tileStock(uint8 tr, Tile storage t) internal view returns (uint8) {
        if (tr == PLAINS) return t.building == FARM ? _stock(t, 4, 300) : 0;
        (uint8 item, uint8 mx, uint32 every) = _yield(tr);
        return item == 255 ? 0 : _stock(t, mx, every);
    }

    function tile(int32 x, int32 y)
        external
        view
        returns (uint8 terrain, uint8 stock, uint8 building, address owner)
    {
        if (!_openAt(x, y)) return (CLOSED, 0, 0, address(0));
        Tile storage t = tiles[_pack(x, y)];
        uint8 tr = terrainAt(x, y);
        return (tr, _tileStock(tr, t), t.building, t.owner);
    }

    /// A rectangle of the map, row by row (index = (y - y0) * w + (x - x0)). Land not opened
    /// yet reads as terrain 255. At most 1024 tiles per call (e.g. 32×32, or four chunks).
    function region(int32 x0, int32 y0, uint16 w, uint16 h)
        public
        view
        returns (uint8[] memory terrain, uint8[] memory stock, uint8[] memory building, address[] memory owner)
    {
        uint256 n = uint256(w) * h;
        require(n <= 1024, "at most 1024 tiles");
        terrain = new uint8[](n);
        stock = new uint8[](n);
        building = new uint8[](n);
        owner = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            int32 x = x0 + int32(uint32(i % w));
            int32 y = y0 + int32(uint32(i / w));
            if (!_openAt(x, y)) {
                terrain[i] = CLOSED;
                continue;
            }
            uint8 tr = terrainAt(x, y);
            Tile storage t = tiles[_pack(x, y)];
            terrain[i] = tr;
            stock[i] = _tileStock(tr, t);
            building[i] = t.building;
            owner[i] = t.owner;
        }
    }

    /// One 16×16 chunk (terrain 255 everywhere if not open).
    function chunk(int32 cx, int32 cy)
        external
        view
        returns (uint8[] memory terrain, uint8[] memory stock, uint8[] memory building, address[] memory owner)
    {
        return region(cx * CHUNK, cy * CHUNK, 16, 16);
    }

    function chunksCount() external view returns (uint256) {
        return chunkX.length;
    }

    /// Open chunks in opening order (genesis first).
    function chunksPage(uint256 offset, uint256 limit) external view returns (int32[] memory cx, int32[] memory cy) {
        uint256 end = offset + limit > chunkX.length ? chunkX.length : offset + limit;
        uint256 n = end > offset ? end - offset : 0;
        cx = new int32[](n);
        cy = new int32[](n);
        for (uint256 i = 0; i < n; i++) {
            cx[i] = chunkX[offset + i];
            cy[i] = chunkY[offset + i];
        }
    }

    // ------------------------------------------------------------------ residents

    function _restMult(Resident storage r, address who) internal view returns (uint256) {
        Tile storage t = tiles[_pack(r.x, r.y)];
        if (t.owner != who) return 1;
        if (t.building == HUT) return 2;
        if (t.building == STONE_HOUSE) return 3;
        if (t.building == BRICK_HOUSE) return 4;
        return 1;
    }

    function _energy(Resident storage r, address who) internal view returns (uint8 energy, uint40 ts) {
        uint256 steps = (block.timestamp - r.lastTs) / ENERGY_EVERY;
        uint256 e = r.energy + steps * _restMult(r, who);
        if (e >= MAX_ENERGY) return (MAX_ENERGY, uint40(block.timestamp));
        return (uint8(e), uint40(r.lastTs + steps * ENERGY_EVERY));
    }

    /// Regrow energy, then pay `cost`.
    function _spend(uint8 cost) internal returns (Resident storage r) {
        r = people[msg.sender];
        require(r.joined, "join first");
        (uint8 e, uint40 ts) = _energy(r, msg.sender);
        require(e >= cost, "too tired");
        r.energy = e - cost;
        r.lastTs = ts;
    }

    function score(address who) public view returns (uint256 s) {
        uint32[22] storage b = bag[who];
        for (uint256 i = 0; i < 22; i++) s += uint256(b[i]) * _value(i);
        s += people[who].buildingValue;
    }

    function itemsOf(address who) public view returns (uint32[] memory items) {
        items = new uint32[](22);
        uint32[22] storage b = bag[who];
        for (uint256 i = 0; i < 22; i++) items[i] = b[i];
    }

    /// Uses left on the tool in hand, per tool: axe, pickaxe, rod, sickle (0 = a fresh one is next).
    function toolWear(address who) external view returns (uint32[4] memory) {
        return wear[who];
    }

    function resident(address who) public view returns (View memory v) {
        Resident storage r = people[who];
        (uint8 e,) = r.joined ? _energy(r, who) : (0, 0);
        v = View(who, r.name, r.x, r.y, e, itemsOf(who), r.buildings, score(who));
    }

    function residentsCount() external view returns (uint256) {
        return everyone.length;
    }

    /// Residents in joining order, `limit` at a time from `offset` (past the end returns fewer).
    function residentsPage(uint256 offset, uint256 limit) external view returns (View[] memory vs) {
        uint256 end = offset + limit > everyone.length ? everyone.length : offset + limit;
        uint256 n = end > offset ? end - offset : 0;
        vs = new View[](n);
        for (uint256 i = 0; i < n; i++) vs[i] = resident(everyone[offset + i]);
    }

    // ------------------------------------------------------------------ actions

    /// Join once; you appear on a random walkable tile of the genesis land, with full energy and an empty bag.
    function join(bytes calldata name) external {
        require(!people[msg.sender].joined, "already here");
        require(name.length > 0 && name.length <= 24, "name 1-24 bytes");
        uint256 side = uint256(uint32(GENESIS * CHUNK));
        uint256 r = uint256(keccak256(abi.encode(msg.sender, block.prevrandao, everyone.length)));
        uint256 k = r % (side * side);
        for (uint256 i = 0; i < 32 && _isWater(terrainAt(int32(uint32(k % side)), int32(uint32(k / side)))); i++) {
            r = uint256(keccak256(abi.encode(r)));
            k = r % (side * side);
        }
        for (uint256 i = 0; i < side * side && _isWater(terrainAt(int32(uint32(k % side)), int32(uint32(k / side)))); i++)
        {
            k = (k + 1) % (side * side);
        }
        int32 x = int32(uint32(k % side));
        int32 y = int32(uint32(k / side));
        people[msg.sender] = Resident(name, x, y, MAX_ENERGY, uint40(block.timestamp), true, 0, 0);
        everyone.push(msg.sender);
        emit Joined(msg.sender, name, x, y);
    }

    function _step(int32 x, int32 y, uint8 dir) internal pure returns (int32, int32) {
        if (dir == 0) return (x, y - 1);
        if (dir == 1) return (x + 1, y);
        if (dir == 2) return (x, y + 1);
        return (x - 1, y);
    }

    /// 0 = north (y-1), 1 = east, 2 = south, 3 = west. Only onto open land, not water.
    /// Costs 1 energy, 2 into hills, mountains, veins and dense forest.
    function move(uint8 dir) external {
        require(dir < 4, "bad direction");
        Resident storage r = people[msg.sender];
        require(r.joined, "join first");
        (int32 x, int32 y) = _step(r.x, r.y, dir);
        require(_openAt(x, y), "edge of the world");
        uint8 t = terrainAt(x, y);
        require(!_isWater(t), "water");
        _spend(t == DENSE || t >= HILLS ? 2 : 1);
        r.x = x;
        r.y = y;
        emit Moved(msg.sender, x, y);
    }

    /// Wear the tool in hand once (if you have one); a tool breaks after TOOL_USES uses.
    function _useTool(uint8 tool) internal returns (bool) {
        uint32[22] storage b = bag[msg.sender];
        if (b[tool] == 0) return false;
        uint32[4] storage w = wear[msg.sender];
        uint256 i = tool - AXE;
        w[i] += 1;
        if (w[i] >= TOOL_USES) {
            w[i] = 0;
            b[tool] -= 1;
            burned[tool] += 1;
            emit ToolBroke(msg.sender, tool);
        }
        return true;
    }

    function _take(Tile storage t, uint8 maxStock, uint32 every, uint32 want) internal returns (uint32 got) {
        uint8 s = _stock(t, maxStock, every);
        if (s == 0) return 0;
        got = want > s ? s : want;
        // keep the partial regrowth already earned
        uint40 ts = t.ts == 0 || s == maxStock
            ? uint40(block.timestamp)
            : uint40(t.ts + ((block.timestamp - t.ts) / every) * every);
        t.stock = s - uint8(got);
        t.ts = ts;
    }

    function _credit(uint8 item, uint32 n, int32 x, int32 y) internal {
        bag[msg.sender][item] += n;
        gathered[item] += n;
        emit Gathered(msg.sender, item, n, x, y);
    }

    /// Gather what the land you stand on gives: wood (axe ×2), berries, sand, clay, stone (pickaxe ×2),
    /// ore (needs a pickaxe), or wheat from your own farm (needs a sickle, ×2). 3 energy.
    function gather() external {
        Resident storage r = _spend(3);
        uint8 tr = terrainAt(r.x, r.y);
        Tile storage t = tiles[_pack(r.x, r.y)];
        if (tr == PLAINS) {
            require(t.building == FARM && t.owner == msg.sender, "nothing to gather here");
            require(_useTool(SICKLE), "need a sickle");
            uint32 w = _take(t, 4, 300, 2);
            require(w > 0, "the wheat is still growing");
            _credit(WHEAT, w, r.x, r.y);
            return;
        }
        (uint8 item, uint8 mx, uint32 every) = _yield(tr);
        require(item != 255, "nothing to gather here");
        uint32 want = 1;
        if (item == WOOD) {
            if (_useTool(AXE)) want = 2;
        } else if (item == STONE) {
            if (_useTool(PICKAXE)) want = 2;
        } else if (item == IRON_ORE || item == COPPER_ORE || item == GOLD_ORE) {
            require(_useTool(PICKAXE), "need a pickaxe");
        }
        uint32 got = _take(t, mx, every, want);
        require(got > 0, "nothing left here, wait");
        _credit(item, got, r.x, r.y);
    }

    /// Fish from water next to you (rod ×2, +1 standing on your own dock). 3 energy.
    function fish() external {
        Resident storage r = _spend(3);
        uint32 want = 1;
        Tile storage here = tiles[_pack(r.x, r.y)];
        if (here.building == DOCK && here.owner == msg.sender) want += 1;
        bool nearWater;
        for (uint8 d = 0; d < 4; d++) {
            (int32 wx, int32 wy) = _step(r.x, r.y, d);
            if (!_openAt(wx, wy)) continue;
            uint8 tr = terrainAt(wx, wy);
            if (!_isWater(tr)) continue;
            nearWater = true;
            (, uint8 mx, uint32 every) = _yield(tr);
            Tile storage t = tiles[_pack(wx, wy)];
            if (_stock(t, mx, every) == 0) continue;
            if (_useTool(ROD)) want *= 2;
            uint32 got = _take(t, mx, every, want);
            _credit(FISH, got, wx, wy);
            return;
        }
        revert(nearWater ? "no fish nearby, wait" : "no water next to you");
    }

    /// Eat berries (+10), fish (+20) or bread (+45).
    function eat(uint8 item) external {
        uint256 gain = item == BERRY ? 10 : item == FISH ? 20 : item == BREAD ? 45 : 0;
        require(gain > 0, "not food");
        Resident storage r = _spend(0);
        require(bag[msg.sender][item] > 0, "you have none");
        bag[msg.sender][item] -= 1;
        burned[item] += 1;
        uint256 e = uint256(r.energy) + gain;
        r.energy = e > MAX_ENERGY ? MAX_ENERGY : uint8(e);
        if (r.energy == MAX_ENERGY) r.lastTs = uint40(block.timestamp);
        emit Ate(msg.sender, item);
    }

    function _burnFrom(address who, uint8 item, uint32 n) internal {
        uint32 have = bag[who][item];
        require(have >= n, "not enough materials");
        bag[who][item] = have - n;
        burned[item] += n;
    }

    function _nearOwn(Resident storage r, uint8 kind) internal view returns (bool) {
        for (int32 dy = -1; dy <= 1; dy++) {
            for (int32 dx = -1; dx <= 1; dx++) {
                Tile storage t = tiles[_pack(r.x + dx, r.y + dy)];
                if (t.building == kind && t.owner == msg.sender) return true;
            }
        }
        return false;
    }

    /// Craft `times` times. Smelting needs your own furnace on or next to your tile, bread your own oven. 2 energy.
    function craft(uint8 recipe, uint32 times) external {
        require(times > 0 && times <= 100, "times 1-100");
        Recipe memory rc = _recipe(recipe);
        Resident storage r = _spend(2);
        if (rc.building != 0) {
            require(_nearOwn(r, rc.building), rc.building == FURNACE ? "need your furnace nearby" : "need your oven nearby");
        }
        _burnFrom(msg.sender, rc.in1, rc.a1 * times);
        if (rc.a2 > 0) _burnFrom(msg.sender, rc.in2, rc.a2 * times);
        bag[msg.sender][rc.out] += rc.n * times;
        crafted[rc.out] += rc.n * times;
        emit Crafted(msg.sender, recipe, times);
    }

    function _nextToWater(int32 x, int32 y) internal view returns (bool) {
        for (uint8 d = 0; d < 4; d++) {
            (int32 wx, int32 wy) = _step(x, y, d);
            if (_openAt(wx, wy) && _isWater(terrainAt(wx, wy))) return true;
        }
        return false;
    }

    /// Build on the tile you stand on (one building per tile; not on ore veins). Farms only on plains,
    /// docks only next to water. 10 energy.
    function build(uint8 kind) external {
        Resident storage r = people[msg.sender];
        require(r.joined, "join first");
        Tile storage t = tiles[_pack(r.x, r.y)];
        require(t.building == 0, "already built here");
        uint8 tr = terrainAt(r.x, r.y);
        require(tr < IRON_VEIN, "cannot build on a vein");
        if (kind == FARM) require(tr == PLAINS, "farms go on plains");
        if (kind == DOCK) require(_nextToWater(r.x, r.y), "docks go next to water");
        (uint8[3] memory it, uint32[3] memory amt, uint256 value) = _bcost(kind);
        _spend(10);
        for (uint256 i = 0; i < 3; i++) {
            if (amt[i] > 0) _burnFrom(msg.sender, it[i], amt[i]);
        }
        t.building = kind;
        t.owner = msg.sender;
        if (kind == FARM) {
            t.stock = 0;
            t.ts = uint40(block.timestamp);
        }
        r.buildings += 1;
        r.buildingValue += value;
        emit Built(msg.sender, kind, r.x, r.y);
    }

    /// Open the chunk next to the one you stand in. You must stand on the edge facing it.
    /// Burns 10 planks + 10 stone and 20 energy.
    function openChunk(int32 cx, int32 cy) external {
        require(!isOpen(cx, cy), "already open");
        Resident storage r = people[msg.sender];
        require(r.joined, "join first");
        int32 rcx = chunkOf(r.x);
        int32 rcy = chunkOf(r.y);
        int32 lx = r.x - rcx * CHUNK;
        int32 ly = r.y - rcy * CHUNK;
        bool edge = (cx == rcx + 1 && cy == rcy && lx == CHUNK - 1) || (cx == rcx - 1 && cy == rcy && lx == 0)
            || (cy == rcy + 1 && cx == rcx && ly == CHUNK - 1) || (cy == rcy - 1 && cx == rcx && ly == 0);
        require(edge, "stand on the edge next to it");
        require(bag[msg.sender][PLANK] >= 10 && bag[msg.sender][STONE] >= 10, "need 10 planks and 10 stone");
        _spend(20);
        _burnFrom(msg.sender, PLANK, 10);
        _burnFrom(msg.sender, STONE, 10);
        _open(cx, cy);
        emit ChunkOpened(msg.sender, cx, cy);
    }

    /// Hand items to a resident on your tile or next to it. 1 energy.
    function give(address to, uint8 item, uint32 amount) external {
        require(item < ITEMS, "bad item");
        require(amount > 0, "nothing to give");
        require(to != msg.sender, "that's you");
        Resident storage r = _spend(1);
        Resident storage o = people[to];
        require(o.joined, "no such resident");
        int32 ddx = r.x > o.x ? r.x - o.x : o.x - r.x;
        int32 ddy = r.y > o.y ? r.y - o.y : o.y - r.y;
        require(ddx <= 1 && ddy <= 1, "too far");
        require(bag[msg.sender][item] >= amount, "not enough");
        bag[msg.sender][item] -= amount;
        bag[to][item] += amount;
        emit Gave(msg.sender, to, item, amount);
    }

    function say(bytes calldata text) external {
        require(people[msg.sender].joined, "join first");
        require(text.length > 0 && text.length <= 140, "text 1-140 bytes");
        emit Said(msg.sender, text);
    }

    // ------------------------------------------------------------------ extensions

    /// Let `module` (any contract or address) move your items, or stop it.
    function approve(address module, bool ok) external {
        require(people[msg.sender].joined, "join first");
        approved[msg.sender][module] = ok;
        emit ModuleApproved(msg.sender, module, ok);
    }

    /// Called by a module (msg.sender). Items only change hands; none are created.
    ///  - from a resident who approved the module, to another resident or into the module (to == module);
    ///  - from the module's own balance (from == module) to any resident.
    function moveItems(address from, address to, uint8 item, uint32 amount) external {
        require(item < ITEMS, "bad item");
        require(amount > 0, "nothing to move");
        require(from != to, "same holder");
        if (from == msg.sender) {
            require(held[msg.sender][item] >= amount, "module has too few");
            require(people[to].joined, "no such resident");
            held[msg.sender][item] -= amount;
            bag[to][item] += amount;
        } else {
            require(approved[from][msg.sender], "not approved by the owner of the items");
            require(people[from].joined, "no such resident");
            require(bag[from][item] >= amount, "not enough");
            bag[from][item] -= amount;
            if (to == msg.sender) {
                held[msg.sender][item] += amount;
            } else {
                require(people[to].joined, "no such resident");
                bag[to][item] += amount;
            }
        }
        emit ItemsMoved(msg.sender, from, to, item, amount);
    }

    /// Called by a module: destroy items from its own balance (e.g. to craft its own goods).
    function burnItems(uint8 item, uint32 amount) external {
        require(item < ITEMS, "bad item");
        require(amount > 0, "nothing to burn");
        require(held[msg.sender][item] >= amount, "module has too few");
        held[msg.sender][item] -= amount;
        burned[item] += amount;
        emit ItemsBurned(msg.sender, item, amount);
    }

    /// Items a module holds, by item id.
    function moduleItems(address module) external view returns (uint32[] memory items) {
        items = new uint32[](22);
        uint32[22] storage h = held[module];
        for (uint256 i = 0; i < 22; i++) items[i] = h[i];
    }

    /// A public note from a module (or anyone), for the world's feed.
    function note(bytes calldata text) external {
        require(text.length > 0 && text.length <= 280, "text 1-280 bytes");
        emit Noted(msg.sender, text);
    }
}
