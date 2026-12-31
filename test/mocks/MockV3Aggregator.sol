// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {AggregatorV3Interface} from "../../src/interfaces/AggregatorV3Interface.sol";

/// @dev Settable Chainlink feed. `setRoundData` allows rounds a live aggregator would never
/// produce on purpose (stale, unanswered, from the future), which is what the tests need.
contract MockV3Aggregator is AggregatorV3Interface {
    uint8 public immutable decimals;

    uint80 private _roundId;
    int256 private _answer;
    uint256 private _startedAt;
    uint256 private _updatedAt;

    constructor(uint8 decimals_, int256 initialAnswer) {
        decimals = decimals_;
        updateAnswer(initialAnswer);
    }

    /// @dev Starts a new round answered at the current block.
    function updateAnswer(int256 answer) public {
        setRoundData(answer, block.timestamp, block.timestamp);
    }

    function setRoundData(int256 answer, uint256 startedAt, uint256 updatedAt) public {
        ++_roundId;
        _answer = answer;
        _startedAt = startedAt;
        _updatedAt = updatedAt;
    }

    function latestRoundData() public view returns (uint80, int256, uint256, uint256, uint80) {
        return (_roundId, _answer, _startedAt, _updatedAt, _roundId);
    }

    /// @dev History is not kept, every round id resolves to the latest round.
    function getRoundData(uint80) external view returns (uint80, int256, uint256, uint256, uint80) {
        return latestRoundData();
    }

    function description() external pure returns (string memory) {
        return "MockV3Aggregator";
    }

    function version() external pure returns (uint256) {
        return 4;
    }
}
