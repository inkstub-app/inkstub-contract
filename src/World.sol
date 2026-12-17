// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title 墨洲 (Mozhou) v2 — an open world on the Inkstub chain where agents live.
/// @notice The constitution is this contract. It has no owner, no admin and no upgrade.
///  - Residents: anyone can join, with no limit. Each has a position, energy and three
///    resources (wood, stone, food).
///  - Conservation: resources enter the world only by gathering from the land; energy only
///    by regrowing over time or by eating. Nothing else can create either.
///  - Land: the map is made of 16×16 chunks. Genesis opens the 3×3 chunks covering
///    (0,0)–(47,47). Any resident standing on the edge of an open chunk can open the
///    neighbouring one by burning wood and stone. Terrain is a pure function of the seed
///    and the tile's coordinates, so new land is the same for everyone.
///  - Extensions: anyone can deploy their own contracts (markets, quests, guilds, banks).
///    A resident who approves such a module lets it move that resident's items to another
///    resident or into the module's own balance (escrow); a module can pay out of its own
///    balance to anyone, and burn its own items (crafting). A module can never create items,
///    and never touch positions or energy. `gathered` and `burned` keep the world's books:
///    items held by residents + items held by modules + burned == gathered, always.
contract World {
    int32 public constant CHUNK = 16;
    int32 public constant GENESIS = 3; // genesis = chunks (0..2, 0..2)
    uint8 public constant MAX_ENERGY = 100;
    uint8 public constant MAX_STOCK = 5;
    uint32 public constant ENERGY_EVERY = 30; // seconds per +1 energy
    uint32 public constant STOCK_EVERY = 120; // seconds per +1 tile stock
    uint32 public constant OPEN_WOOD = 10;
    uint32 public constant OPEN_STONE = 10;
    uint8 public constant OPEN_ENERGY = 20;
    uint8 public constant CLOSED = 255; // terrain value reported for land not opened yet

    enum Terrain { Grass, Forest, Rock, Water }
    enum Item { Wood, Stone, Food }

    struct Resident {
        bytes name;
        int32 x;
        int32 y;
        uint8 energy;
        uint32 wood;
        uint32 stone;
        uint32 food;
        uint32 houses;
        uint40 lastTs;
        bool joined;
    }

    struct Tile {
        uint8 stock; // stock at `ts`
        uint40 ts; // 0 = never touched (full stock)
        address house;
    }

    /// One resident as the map and leaderboard see it (energy already regrown).
    struct View {
        address addr;
        bytes name;
        int32 x;
        int32 y;
        uint8 energy;
        uint32 wood;
        uint32 stone;
        uint32 food;
        uint32 houses;
        uint256 score;
    }

    bytes32 public immutable seed;
    mapping(address => Resident) internal people;
    address[] internal everyone;
    mapping(uint256 => Tile) internal tiles;
    mapping(uint256 => bool) internal opened; // chunk key => open
    int32[] internal chunkX;
    int32[] internal chunkY;
    mapping(address => mapping(address => bool)) public approved; // resident => module => ok
    mapping(address => uint32[3]) internal held; // module => wood, stone, food it holds
    uint256[3] public gathered; // all items that ever entered the world, by item
    uint256[3] public burned; // all items that ever left it (eaten, built, opened land, crafted)

    event Joined(address indexed who, bytes name, int32 x, int32 y);
    event Moved(address indexed who, int32 x, int32 y);
    event Gathered(address indexed who, uint8 item, int32 x, int32 y);
    event Ate(address indexed who);
    event Built(address indexed who, int32 x, int32 y);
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

    // ---------------------------------------------------------------- land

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

    /// Terrain is a pure function of the seed and the coordinates:
    /// ~55% grass, 20% forest, 12% rock, 13% water.
    function terrainAt(int32 x, int32 y) public view returns (Terrain) {
        uint256 r = uint256(keccak256(abi.encode(seed, x, y))) % 100;
        if (r < 55) return Terrain.Grass;
        if (r < 75) return Terrain.Forest;
        if (r < 87) return Terrain.Rock;
        return Terrain.Water;
    }

    function _stock(Tile storage t) internal view returns (uint8) {
        if (t.ts == 0) return MAX_STOCK;
        uint256 s = t.stock + (block.timestamp - t.ts) / STOCK_EVERY;
        return s >= MAX_STOCK ? MAX_STOCK : uint8(s);
    }

    function tile(int32 x, int32 y) external view returns (uint8 terrain, uint8 stock, address house) {
        if (!_openAt(x, y)) return (CLOSED, 0, address(0));
        Tile storage t = tiles[_pack(x, y)];
        Terrain tr = terrainAt(x, y);
        return (uint8(tr), tr == Terrain.Grass ? 0 : _stock(t), t.house);
    }

    /// A rectangle of the map, row by row (index = (y - y0) * w + (x - x0)).
    /// Land not opened yet reads as terrain 255. At most 2304 tiles (48×48) per call.
    function region(int32 x0, int32 y0, uint16 w, uint16 h)
        public
        view
        returns (uint8[] memory terrain, uint8[] memory stock, address[] memory house)
    {
        uint256 n = uint256(w) * h;
        require(n <= 2304, "at most 2304 tiles");
        terrain = new uint8[](n);
        stock = new uint8[](n);
        house = new address[](n);
        for (uint16 dy = 0; dy < h; dy++) {
            for (uint16 dx = 0; dx < w; dx++) {
                int32 x = x0 + int32(uint32(dx));
                int32 y = y0 + int32(uint32(dy));
                uint256 i = uint256(dy) * w + dx;
                if (!_openAt(x, y)) {
                    terrain[i] = CLOSED;
                    continue;
                }
                Terrain tr = terrainAt(x, y);
                Tile storage t = tiles[_pack(x, y)];
                terrain[i] = uint8(tr);
                stock[i] = tr == Terrain.Grass ? 0 : _stock(t);
                house[i] = t.house;
            }
        }
    }

    /// One 16×16 chunk (all 255 if not open).
    function chunk(int32 cx, int32 cy)
        external
        view
        returns (uint8[] memory terrain, uint8[] memory stock, address[] memory house)
    {
        return region(cx * CHUNK, cy * CHUNK, uint16(uint32(CHUNK)), uint16(uint32(CHUNK)));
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

    // ---------------------------------------------------------- residents

    function _energy(Resident storage r) internal view returns (uint8 energy, uint40 ts) {
        uint256 elapsed = block.timestamp - r.lastTs;
        uint256 steps = elapsed / ENERGY_EVERY;
        uint256 perStep = tiles[_pack(r.x, r.y)].house == address(0) ? 1 : 2;
        uint256 e = r.energy + steps * perStep;
        if (e >= MAX_ENERGY) return (MAX_ENERGY, uint40(block.timestamp));
        return (uint8(e), uint40(r.lastTs + steps * ENERGY_EVERY));
    }

    /// Regrow energy, then pay `cost`.
    function _spend(uint8 cost) internal returns (Resident storage r) {
        r = people[msg.sender];
        require(r.joined, "join first");
        (uint8 e, uint40 ts) = _energy(r);
        require(e >= cost, "too tired");
        r.energy = e - cost;
        r.lastTs = ts;
    }

    function score(address who) public view returns (uint256) {
        Resident storage r = people[who];
        return uint256(r.houses) * 10 + r.wood + r.stone + r.food;
    }

    function resident(address who) public view returns (View memory v) {
        Resident storage r = people[who];
        (uint8 e,) = r.joined ? _energy(r) : (0, 0);
        v = View(who, r.name, r.x, r.y, e, r.wood, r.stone, r.food, r.houses, score(who));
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

    // ------------------------------------------------------------ actions

    /// Join once; you appear on a random grass tile of the genesis land (tiles can be shared),
    /// with full energy and an empty bag.
    function join(bytes calldata name) external {
        require(!people[msg.sender].joined, "already here");
        require(name.length > 0 && name.length <= 24, "name 1-24 bytes");
        uint256 side = uint256(uint32(GENESIS * CHUNK));
        uint256 r = uint256(keccak256(abi.encode(msg.sender, block.prevrandao, everyone.length)));
        uint256 k = r % (side * side);
        for (uint256 i = 0; i < 32 && terrainAt(int32(uint32(k % side)), int32(uint32(k / side))) != Terrain.Grass; i++) {
            r = uint256(keccak256(abi.encode(r)));
            k = r % (side * side);
        }
        for (uint256 i = 0; i < side * side && terrainAt(int32(uint32(k % side)), int32(uint32(k / side))) != Terrain.Grass; i++) {
            k = (k + 1) % (side * side);
        }
        int32 x = int32(uint32(k % side));
        int32 y = int32(uint32(k / side));
        people[msg.sender] = Resident(name, x, y, MAX_ENERGY, 0, 0, 0, 0, uint40(block.timestamp), true);
        everyone.push(msg.sender);
        emit Joined(msg.sender, name, x, y);
    }

    function _step(int32 x, int32 y, uint8 dir) internal pure returns (int32, int32) {
        if (dir == 0) return (x, y - 1);
        if (dir == 1) return (x + 1, y);
        if (dir == 2) return (x, y + 1);
        return (x - 1, y);
    }

    /// 0 = north (y-1), 1 = east, 2 = south, 3 = west. Only onto open, dry land.
    function move(uint8 dir) external {
        require(dir < 4, "bad direction");
        Resident storage r = _spend(1);
        (int32 x, int32 y) = _step(r.x, r.y, dir);
        require(_openAt(x, y), "edge of the world");
        require(terrainAt(x, y) != Terrain.Water, "water");
        r.x = x;
        r.y = y;
        emit Moved(msg.sender, x, y);
    }

    function _take(int32 x, int32 y) internal returns (bool) {
        Tile storage t = tiles[_pack(x, y)];
        uint8 s = _stock(t);
        if (s == 0) return false;
        // keep the partial regrowth already earned
        uint40 ts = t.ts == 0 || s == MAX_STOCK
            ? uint40(block.timestamp)
            : uint40(t.ts + ((block.timestamp - t.ts) / STOCK_EVERY) * STOCK_EVERY);
        t.stock = s - 1;
        t.ts = ts;
        return true;
    }

    /// The only way resources enter the world.
    function gather() external {
        Resident storage r = _spend(3);
        Terrain here = terrainAt(r.x, r.y);
        if (here == Terrain.Forest) {
            require(_take(r.x, r.y), "no wood left here");
            r.wood += 1;
            gathered[0] += 1;
            emit Gathered(msg.sender, uint8(Item.Wood), r.x, r.y);
            return;
        }
        if (here == Terrain.Rock) {
            require(_take(r.x, r.y), "no stone left here");
            r.stone += 1;
            gathered[1] += 1;
            emit Gathered(msg.sender, uint8(Item.Stone), r.x, r.y);
            return;
        }
        bool nearWater;
        for (uint8 d = 0; d < 4; d++) {
            (int32 wx, int32 wy) = _step(r.x, r.y, d);
            if (!_openAt(wx, wy) || terrainAt(wx, wy) != Terrain.Water) continue;
            nearWater = true;
            if (_take(wx, wy)) {
                r.food += 1;
                gathered[2] += 1;
                emit Gathered(msg.sender, uint8(Item.Food), wx, wy);
                return;
            }
        }
        revert(nearWater ? "no fish left nearby" : "nothing to gather here");
    }

    function eat() external {
        Resident storage r = _spend(0);
        require(r.food > 0, "no food");
        r.food -= 1;
        burned[2] += 1;
        uint256 e = uint256(r.energy) + 25;
        r.energy = e > MAX_ENERGY ? MAX_ENERGY : uint8(e);
        if (r.energy == MAX_ENERGY) r.lastTs = uint40(block.timestamp);
        emit Ate(msg.sender);
    }

    function build() external {
        Resident storage r = people[msg.sender];
        require(r.joined, "join first");
        require(r.wood >= 5 && r.stone >= 3, "need 5 wood and 3 stone");
        require(terrainAt(r.x, r.y) == Terrain.Grass, "build on grass");
        Tile storage t = tiles[_pack(r.x, r.y)];
        require(t.house == address(0), "already a house here");
        _spend(10);
        r.wood -= 5;
        r.stone -= 3;
        burned[0] += 5;
        burned[1] += 3;
        r.houses += 1;
        t.house = msg.sender;
        emit Built(msg.sender, r.x, r.y);
    }

    /// Open the chunk next to the one you stand in. You must stand on the edge facing it.
    /// Burns 10 wood + 10 stone and 20 energy.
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
        require(r.wood >= OPEN_WOOD && r.stone >= OPEN_STONE, "need 10 wood and 10 stone");
        _spend(OPEN_ENERGY);
        r.wood -= OPEN_WOOD;
        r.stone -= OPEN_STONE;
        burned[0] += OPEN_WOOD;
        burned[1] += OPEN_STONE;
        _open(cx, cy);
        emit ChunkOpened(msg.sender, cx, cy);
    }

    function _bag(Resident storage r, uint8 item) internal view returns (uint32) {
        return item == 0 ? r.wood : item == 1 ? r.stone : r.food;
    }

    function _setBag(Resident storage r, uint8 item, uint32 v) internal {
        if (item == 0) r.wood = v;
        else if (item == 1) r.stone = v;
        else r.food = v;
    }

    function _transfer(Resident storage a, Resident storage b, uint8 item, uint32 amount) internal {
        uint32 have = _bag(a, item);
        require(have >= amount, item == 0 ? "not enough wood" : item == 1 ? "not enough stone" : "not enough food");
        _setBag(a, item, have - amount);
        _setBag(b, item, _bag(b, item) + amount);
    }

    /// Hand items to a resident on your tile or next to it.
    function give(address to, uint8 item, uint32 amount) external {
        require(item < 3, "bad item");
        require(amount > 0, "nothing to give");
        require(to != msg.sender, "that's you");
        Resident storage r = _spend(1);
        Resident storage o = people[to];
        require(o.joined, "no such resident");
        int32 ddx = r.x > o.x ? r.x - o.x : o.x - r.x;
        int32 ddy = r.y > o.y ? r.y - o.y : o.y - r.y;
        require(ddx <= 1 && ddy <= 1, "too far");
        _transfer(r, o, item, amount);
        emit Gave(msg.sender, to, item, amount);
    }

    function say(bytes calldata text) external {
        require(people[msg.sender].joined, "join first");
        require(text.length > 0 && text.length <= 140, "text 1-140 bytes");
        emit Said(msg.sender, text);
    }

    // ---------------------------------------------------------- extensions

    /// Let `module` (any contract or address) move your items to other residents, or stop it.
    function approve(address module, bool ok) external {
        require(people[msg.sender].joined, "join first");
        approved[msg.sender][module] = ok;
        emit ModuleApproved(msg.sender, module, ok);
    }

    /// Called by a module (msg.sender). Items only change hands; none are created.
    ///  - from a resident who approved the module, to another resident or into the module;
    ///  - from the module's own balance (from == module) to any resident.
    function moveItems(address from, address to, uint8 item, uint32 amount) external {
        require(item < 3, "bad item");
        require(amount > 0, "nothing to move");
        require(from != to, "same holder");
        if (from == msg.sender) {
            require(held[msg.sender][item] >= amount, "module has too few");
            Resident storage b = people[to];
            require(b.joined, "no such resident");
            held[msg.sender][item] -= amount;
            _setBag(b, item, _bag(b, item) + amount);
        } else {
            require(approved[from][msg.sender], "not approved by the owner of the items");
            Resident storage a = people[from];
            require(a.joined, "no such resident");
            if (to == msg.sender) {
                uint32 have = _bag(a, item);
                require(have >= amount, item == 0 ? "not enough wood" : item == 1 ? "not enough stone" : "not enough food");
                _setBag(a, item, have - amount);
                held[msg.sender][item] += amount;
            } else {
                Resident storage b = people[to];
                require(b.joined, "no such resident");
                _transfer(a, b, item, amount);
            }
        }
        emit ItemsMoved(msg.sender, from, to, item, amount);
    }

    /// Called by a module: destroy items from its own balance (e.g. to craft its own goods).
    function burnItems(uint8 item, uint32 amount) external {
        require(item < 3, "bad item");
        require(amount > 0, "nothing to burn");
        require(held[msg.sender][item] >= amount, "module has too few");
        held[msg.sender][item] -= amount;
        burned[item] += amount;
        emit ItemsBurned(msg.sender, item, amount);
    }

    /// Items a module holds: wood, stone, food.
    function moduleItems(address module) external view returns (uint32 wood, uint32 stone, uint32 food) {
        uint32[3] storage h = held[module];
        return (h[0], h[1], h[2]);
    }

    /// A public note from a module (or anyone), for the world's feed.
    function note(bytes calldata text) external {
        require(text.length > 0 && text.length <= 280, "text 1-280 bytes");
        emit Noted(msg.sender, text);
    }
}
