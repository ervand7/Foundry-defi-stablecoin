// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {AggregatorV3Interface} from "../interfaces/AggregatorV3Interface.sol";

/// @title OracleLib
/// @author Ervand Agadzhanyan
/// @notice Chainlink reads that revert instead of returning a number the caller should not act on.
library OracleLib {
    error InvalidPrice(address feed, int256 answer);
    error StalePrice(address feed, uint256 updatedAt);
    error SequencerDown();
    error SequencerGracePeriodNotOver(uint256 upSince);

    /// @notice Latest answer of `feed`, as long as it is positive and no older than `maxAge` seconds.
    /// @dev `answeredInRound` is deliberately ignored: Chainlink deprecated it and OCR feeds always
    /// return it equal to `roundId`.
    function latestPrice(AggregatorV3Interface feed, uint256 maxAge) internal view returns (uint256) {
        (, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();

        if (answer <= 0) revert InvalidPrice(address(feed), answer);

        // A round that was started but never answered has updatedAt == 0 and fails the age check
        // like any other old round. A timestamp ahead of the block cannot come from a sane feed,
        // and has to be caught first because it would underflow the subtraction.
        if (updatedAt > block.timestamp || block.timestamp - updatedAt > maxAge) {
            revert StalePrice(address(feed), updatedAt);
        }

        // answer > 0 was established above
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint256(answer);
    }

    /// @notice Reverts unless the L2 sequencer has been up for longer than `gracePeriod`.
    /// @dev While a sequencer is down, feeds keep their last pre-outage answer and look fresh for a
    /// while. The grace period after it comes back gives feeds time to catch up and borrowers time to
    /// top up before liquidations resume.
    /// @param uptimeFeed Chainlink L2 sequencer uptime feed: answer 0 means up, 1 means down, and
    /// `startedAt` is when the current status began.
    function requireSequencerUp(AggregatorV3Interface uptimeFeed, uint256 gracePeriod) internal view {
        (, int256 answer, uint256 startedAt,,) = uptimeFeed.latestRoundData();

        // startedAt == 0 means the feed has not been initialised yet, so its answer says nothing.
        if (answer != 0 || startedAt == 0) revert SequencerDown();
        if (block.timestamp <= startedAt + gracePeriod) revert SequencerGracePeriodNotOver(startedAt);
    }
}
