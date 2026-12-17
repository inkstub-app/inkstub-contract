// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {World} from "../src/World.sol";

contract DeployWorld is Script {
    function run() external returns (World w) {
        vm.startBroadcast();
        w = new World(keccak256(unicode"墨洲 v1"));
        vm.stopBroadcast();
    }
}
