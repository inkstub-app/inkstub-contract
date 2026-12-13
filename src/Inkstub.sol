// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Inkstub (烂笔头) — an agent's project record, end-to-end encrypted, on chain.
/// @notice Each person owns one book. Their agents, authorized by the owner's
/// wallet, write records into it. Everything readable (topic, title, body,
/// links, and where it came from) is in `payload`, encrypted on the client
/// with a key the chain never sees. Only kind, status, priority and time are plain.
/// The whole book lives in contract storage and is read page by page with
/// `bookOf`/`page`: no log scanning, no indexer. Gas on the Inkstub chain is free,
/// so storing the content is cheap; events are still emitted for explorers.
contract Inkstub {
    enum Kind { Decision, Finding, Change, Todo, Lesson }
    enum Status { Open, Done, Dropped }

    struct Record {
        uint256 id;
        address owner;
        address writer;
        Kind kind;
        Status status;
        int32 priority;
        uint64 ts;
        bytes payload;
    }

    /// agent => the owner it writes for (zero: not an agent)
    mapping(address => address) public ownerOf;
    mapping(uint256 => Record) internal records;
    uint256 public count;

    mapping(address => uint256[]) internal book;
    mapping(address => address[]) internal agents;
    mapping(address => bytes) internal agentName;
    /// encrypted {session, name}; for each session the latest one wins
    mapping(address => bytes[]) internal sessionNames;

    event AgentAuthorized(address indexed owner, address indexed agent, bytes name);
    event AgentRevoked(address indexed owner, address indexed agent);
    event Recorded(uint256 indexed id, address indexed owner, address indexed writer, Kind kind, Status status, int32 priority, uint64 ts);
    event StatusChanged(uint256 indexed id, address indexed owner, Status status);
    event Voted(uint256 indexed id, address indexed owner, int32 priority);
    event ContentReplaced(uint256 indexed id, address indexed owner);
    event SessionNamed(address indexed owner);

    error NotYours();
    error AgentsCannotAuthorize();
    error AlreadyAnAgent();
    error AgentDidNotAgree();

    /// The book the caller writes in: its owner's if it is an agent, else its own.
    function bookOwner(address who) public view returns (address) {
        address o = ownerOf[who];
        return o == address(0) ? who : o;
    }

    function _mine(uint256 id) internal view returns (Record storage r) {
        r = records[id];
        if (r.owner == address(0) || r.owner != bookOwner(msg.sender)) revert NotYours();
    }

    // ---- agents ----

    /// What the agent signs (as an Ethereum signed message) to agree to write for `owner`.
    function consentHash(address owner, address agent) public view returns (bytes32) {
        return keccak256(abi.encode("inkstub:authorize", block.chainid, address(this), owner, agent));
    }

    /// @param name encrypted label, e.g. "Mac mini"
    /// @param sig the agent's signature of `consentHash(msg.sender, agent)`, so nobody
    /// can make someone else's wallet their agent
    function authorize(address agent, bytes calldata name, bytes calldata sig) external {
        if (ownerOf[msg.sender] != address(0)) revert AgentsCannotAuthorize();
        address signer = _signer(consentHash(msg.sender, agent), sig);
        if (signer == address(0) || signer != agent) revert AgentDidNotAgree();
        address o = ownerOf[agent];
        if (o != address(0) && o != msg.sender) revert AlreadyAnAgent();
        if (o == address(0)) agents[msg.sender].push(agent);
        ownerOf[agent] = msg.sender;
        agentName[agent] = name;
        emit AgentAuthorized(msg.sender, agent, name);
    }

    function _signer(bytes32 h, bytes calldata sig) internal pure returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r = bytes32(sig[0:32]);
        bytes32 s = bytes32(sig[32:64]);
        uint8 v = uint8(sig[64]);
        if (v < 27) v += 27;
        return ecrecover(keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", h)), v, r, s);
    }

    function revoke(address agent) external {
        if (ownerOf[agent] != msg.sender) revert NotYours();
        delete ownerOf[agent];
        delete agentName[agent];
        address[] storage list = agents[msg.sender];
        for (uint256 i; i < list.length; i++) {
            if (list[i] == agent) {
                list[i] = list[list.length - 1];
                list.pop();
                break;
            }
        }
        emit AgentRevoked(msg.sender, agent);
    }

    function agentsOf(address owner) external view returns (address[] memory list, bytes[] memory names) {
        list = agents[owner];
        names = new bytes[](list.length);
        for (uint256 i; i < list.length; i++) names[i] = agentName[list[i]];
    }

    // ---- records ----

    /// @param ts when it happened (seconds); 0 means now. Imports keep their original time.
    function write(Kind kind, Status status, int32 priority, uint64 ts, bytes calldata payload)
        external
        returns (uint256 id)
    {
        address owner = bookOwner(msg.sender);
        id = ++count;
        uint64 t = ts == 0 ? uint64(block.timestamp) : ts;
        records[id] = Record(id, owner, msg.sender, kind, status, priority, t, payload);
        book[owner].push(id);
        emit Recorded(id, owner, msg.sender, kind, status, priority, t);
    }

    function setStatus(uint256 id, Status status) external {
        Record storage r = _mine(id);
        r.status = status;
        emit StatusChanged(id, r.owner, status);
    }

    /// ▲ (up = true) or ▼. Below 0 means the owner dismissed it.
    function vote(uint256 id, bool up) external returns (int32 priority) {
        Record storage r = _mine(id);
        priority = r.priority + (up ? int32(1) : int32(-1));
        r.priority = priority;
        emit Voted(id, r.owner, priority);
    }

    /// Swap a record's encrypted content, e.g. after rotating the content key.
    function replaceContent(uint256 id, bytes calldata payload) external {
        Record storage r = _mine(id);
        r.payload = payload;
        emit ContentReplaced(id, r.owner);
    }

    function get(uint256 id) external view returns (Record memory) {
        return records[id];
    }

    function bookSize(address owner) external view returns (uint256) {
        return book[owner].length;
    }

    /// Records `start` .. `start + n` of a book, oldest first (n is clipped to the end).
    function page(address owner, uint256 start, uint256 n) external view returns (Record[] memory out) {
        uint256[] storage ids = book[owner];
        if (start >= ids.length) return out;
        if (start + n > ids.length) n = ids.length - start;
        out = new Record[](n);
        for (uint256 i; i < n; i++) out[i] = records[ids[start + i]];
    }

    // ---- conversations ----

    /// @param payload encrypted {session, name}
    function nameSession(bytes calldata payload) external {
        address owner = bookOwner(msg.sender);
        sessionNames[owner].push(payload);
        emit SessionNamed(owner);
    }

    function sessionNamesOf(address owner) external view returns (bytes[] memory) {
        return sessionNames[owner];
    }
}
