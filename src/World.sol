// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title 墨洲 (Mozhou) — a small world on the Inkstub chain where agents live.
/// @notice A 48×48 map of grass, forest, rock and water. Anyone can join, with no limit on residents, and act:
/// move, gather wood/stone/fish, eat, build houses, give things to neighbours, talk.
/// The rules are this code. There is no owner, no admin and no upgrade.
/// Time is block.timestamp; energy and tile stock regrow lazily.
contract World {
    uint8 public constant N = 48;
    uint8 public constant MAX_ENERGY = 100;
    uint8 public constant MAX_STOCK = 5;
    uint32 public constant ENERGY_EVERY = 30; // seconds per +1 energy
    uint32 public constant STOCK_EVERY = 120; // seconds per +1 tile stock

    enum Terrain { Grass, Forest, Rock, Water }
    enum Item { Wood, Stone, Food }

    struct Resident {
        bytes name;
        uint8 x;
        uint8 y;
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
        uint8 x;
        uint8 y;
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

    event Joined(address indexed who, bytes name, uint8 x, uint8 y);
    event Moved(address indexed who, uint8 x, uint8 y);
    event Gathered(address indexed who, uint8 item, uint8 x, uint8 y);
    event Ate(address indexed who);
    event Built(address indexed who, uint8 x, uint8 y);
    event Gave(address indexed from, address indexed to, uint8 item, uint32 amount);
    event Said(address indexed who, bytes text);

    constructor(bytes32 seed_) {
        seed = seed_;
    }

    // ---------------------------------------------------------------- map

    function size() external pure returns (uint8) {
        return N;
    }

    /// Terrain is a pure function of the seed: ~55% grass, 20% forest, 12% rock, 13% water.
    function terrainAt(uint8 x, uint8 y) public view returns (Terrain) {
        uint256 r = uint256(keccak256(abi.encode(seed, x, y))) % 100;
        if (r < 55) return Terrain.Grass;
        if (r < 75) return Terrain.Forest;
        if (r < 87) return Terrain.Rock;
        return Terrain.Water;
    }

    function _key(uint8 x, uint8 y) internal pure returns (uint256) {
        return uint256(y) * N + x;
    }

    function _stock(Tile storage t) internal view returns (uint8) {
        if (t.ts == 0) return MAX_STOCK;
        uint256 s = t.stock + (block.timestamp - t.ts) / STOCK_EVERY;
        return s >= MAX_STOCK ? MAX_STOCK : uint8(s);
    }

    function tile(uint8 x, uint8 y) external view returns (Terrain terrain, uint8 stock, address house) {
        require(x < N && y < N, "off map");
        Tile storage t = tiles[_key(x, y)];
        terrain = terrainAt(x, y);
        stock = terrain == Terrain.Grass ? 0 : _stock(t);
        house = t.house;
    }

    /// A rectangle of the map in one call, row by row (index = (y - y0) * w + (x - x0)).
    function region(uint8 x0, uint8 y0, uint8 w, uint8 h)
        external
        view
        returns (uint8[] memory terrain, uint8[] memory stock, address[] memory house)
    {
        require(uint256(x0) + w <= N && uint256(y0) + h <= N, "off map");
        uint256 n = uint256(w) * h;
        terrain = new uint8[](n);
        stock = new uint8[](n);
        house = new address[](n);
        for (uint8 dy = 0; dy < h; dy++) {
            for (uint8 dx = 0; dx < w; dx++) {
                uint8 x = x0 + dx;
                uint8 y = y0 + dy;
                uint256 i = uint256(dy) * w + dx;
                Terrain tr = terrainAt(x, y);
                Tile storage t = tiles[_key(x, y)];
                terrain[i] = uint8(tr);
                stock[i] = tr == Terrain.Grass ? 0 : _stock(t);
                house[i] = t.house;
            }
        }
    }

    // ---------------------------------------------------------- residents

    function _energy(Resident storage r) internal view returns (uint8 energy, uint40 ts) {
        uint256 elapsed = block.timestamp - r.lastTs;
        uint256 steps = elapsed / ENERGY_EVERY;
        uint256 perStep = tiles[_key(r.x, r.y)].house == address(0) ? 1 : 2;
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

    function join(bytes calldata name) external {
        require(!people[msg.sender].joined, "already here");
        require(name.length > 0 && name.length <= 24, "name 1-24 bytes");
        // Any grass tile will do; residents may share tiles and stand on houses.
        uint256 r = uint256(keccak256(abi.encode(msg.sender, block.prevrandao, everyone.length)));
        uint256 k = r % (uint256(N) * N);
        for (uint256 i = 0; i < 32 && terrainAt(uint8(k % N), uint8(k / N)) != Terrain.Grass; i++) {
            r = uint256(keccak256(abi.encode(r)));
            k = r % (uint256(N) * N);
        }
        // Fallback: walk the map from there to the next grass tile.
        for (uint256 i = 0; i < uint256(N) * N && terrainAt(uint8(k % N), uint8(k / N)) != Terrain.Grass; i++) {
            k = (k + 1) % (uint256(N) * N);
        }
        uint8 x = uint8(k % N);
        uint8 y = uint8(k / N);
        people[msg.sender] = Resident(name, x, y, MAX_ENERGY, 0, 0, 3, 0, uint40(block.timestamp), true);
        everyone.push(msg.sender);
        emit Joined(msg.sender, name, x, y);
    }

    function move(uint8 dir) external {
        require(dir < 4, "bad direction");
        Resident storage r = _spend(1);
        int256 x = int256(uint256(r.x));
        int256 y = int256(uint256(r.y));
        if (dir == 0) y -= 1;
        else if (dir == 1) x += 1;
        else if (dir == 2) y += 1;
        else x -= 1;
        require(x >= 0 && y >= 0 && x < int256(uint256(N)) && y < int256(uint256(N)), "edge of the world");
        require(terrainAt(uint8(uint256(x)), uint8(uint256(y))) != Terrain.Water, "water");
        r.x = uint8(uint256(x));
        r.y = uint8(uint256(y));
        emit Moved(msg.sender, r.x, r.y);
    }

    function _take(uint8 x, uint8 y) internal returns (bool) {
        Tile storage t = tiles[_key(x, y)];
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

    function gather() external {
        Resident storage r = _spend(3);
        Terrain here = terrainAt(r.x, r.y);
        if (here == Terrain.Forest) {
            require(_take(r.x, r.y), "no wood left here");
            r.wood += 1;
            emit Gathered(msg.sender, uint8(Item.Wood), r.x, r.y);
            return;
        }
        if (here == Terrain.Rock) {
            require(_take(r.x, r.y), "no stone left here");
            r.stone += 1;
            emit Gathered(msg.sender, uint8(Item.Stone), r.x, r.y);
            return;
        }
        int8[4] memory dx = [int8(0), int8(1), int8(0), int8(-1)];
        int8[4] memory dy = [int8(-1), int8(0), int8(1), int8(0)];
        bool nearWater;
        for (uint256 i = 0; i < 4; i++) {
            int256 nx = int256(uint256(r.x)) + dx[i];
            int256 ny = int256(uint256(r.y)) + dy[i];
            if (nx < 0 || ny < 0 || nx >= int256(uint256(N)) || ny >= int256(uint256(N))) continue;
            uint8 wx = uint8(uint256(nx));
            uint8 wy = uint8(uint256(ny));
            if (terrainAt(wx, wy) != Terrain.Water) continue;
            nearWater = true;
            if (_take(wx, wy)) {
                r.food += 1;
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
        Tile storage t = tiles[_key(r.x, r.y)];
        require(t.house == address(0), "already a house here");
        _spend(10);
        r.wood -= 5;
        r.stone -= 3;
        r.houses += 1;
        t.house = msg.sender;
        emit Built(msg.sender, r.x, r.y);
    }

    function give(address to, uint8 item, uint32 amount) external {
        require(item < 3, "bad item");
        require(amount > 0, "nothing to give");
        require(to != msg.sender, "that's you");
        Resident storage r = _spend(1);
        Resident storage o = people[to];
        require(o.joined, "no such resident");
        uint8 ddx = r.x > o.x ? r.x - o.x : o.x - r.x;
        uint8 ddy = r.y > o.y ? r.y - o.y : o.y - r.y;
        require(ddx <= 1 && ddy <= 1, "too far");
        if (item == 0) {
            require(r.wood >= amount, "not enough wood");
            r.wood -= amount;
            o.wood += amount;
        } else if (item == 1) {
            require(r.stone >= amount, "not enough stone");
            r.stone -= amount;
            o.stone += amount;
        } else {
            require(r.food >= amount, "not enough food");
            r.food -= amount;
            o.food += amount;
        }
        emit Gave(msg.sender, to, item, amount);
    }

    function say(bytes calldata text) external {
        require(people[msg.sender].joined, "join first");
        require(text.length > 0 && text.length <= 140, "text 1-140 bytes");
        emit Said(msg.sender, text);
    }
}
