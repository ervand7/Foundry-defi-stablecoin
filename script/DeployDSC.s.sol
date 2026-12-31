// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {DSCEngine} from "../src/DSCEngine.sol";
import {NetworkConfig} from "./NetworkConfig.s.sol";

/// @notice Deploys the engine, which in turn deploys DSC. There is nothing to wire up afterwards.
/// @dev forge script script/DeployDSC.s.sol --rpc-url <rpc> --account <keystore> --broadcast
contract DeployDSC is NetworkConfig {
    function run() external returns (DSCEngine engine) {
        vm.startBroadcast();
        Config memory config = _config();
        engine = new DSCEngine(config.collaterals, config.sequencerUptimeFeed);
        vm.stopBroadcast();
    }
}
