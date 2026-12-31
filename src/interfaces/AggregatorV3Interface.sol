// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev Chainlink data feed interface. Vendored from smartcontractkit/chainlink
/// (`shared/interfaces/AggregatorV3Interface.sol`) to avoid pulling the whole package for five signatures.
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);

    function description() external view returns (string memory);

    function version() external view returns (uint256);

    function getRoundData(uint80 roundId)
        external
        view
        returns (uint80 id, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}
