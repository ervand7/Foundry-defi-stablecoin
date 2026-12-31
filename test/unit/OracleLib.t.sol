// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";

import {AggregatorV3Interface} from "../../src/interfaces/AggregatorV3Interface.sol";
import {OracleLib} from "../../src/libraries/OracleLib.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

/// @dev Makes the internal library functions callable, so reverts surface one call deep.
contract OracleLibHarness {
    function latestPrice(AggregatorV3Interface feed, uint256 maxAge) external view returns (uint256) {
        return OracleLib.latestPrice(feed, maxAge);
    }

    function requireSequencerUp(AggregatorV3Interface uptimeFeed, uint256 gracePeriod) external view {
        OracleLib.requireSequencerUp(uptimeFeed, gracePeriod);
    }
}

contract OracleLibTest is Test {
    uint256 internal constant MAX_AGE = 1 hours;
    uint256 internal constant GRACE_PERIOD = 1 hours;

    OracleLibHarness internal oracle;
    MockV3Aggregator internal feed;

    function setUp() public {
        vm.warp(1_750_000_000);
        oracle = new OracleLibHarness();
        feed = new MockV3Aggregator(8, 2000e8);
    }

    /* latestPrice */

    function test_ReturnsTheLatestAnswer() public view {
        assertEq(oracle.latestPrice(feed, MAX_AGE), 2000e8);
    }

    function test_AnswerIsFreshUpToAndIncludingMaxAge() public {
        skip(MAX_AGE);

        assertEq(oracle.latestPrice(feed, MAX_AGE), 2000e8);
    }

    function test_RevertWhen_AnswerIsOlderThanMaxAge() public {
        uint256 updatedAt = vm.getBlockTimestamp();
        skip(MAX_AGE + 1);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(feed), updatedAt));
        oracle.latestPrice(feed, MAX_AGE);
    }

    function test_RevertWhen_RoundWasNeverAnswered() public {
        feed.setRoundData(2000e8, block.timestamp, 0);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(feed), 0));
        oracle.latestPrice(feed, MAX_AGE);
    }

    function test_RevertWhen_AnswerIsFromTheFuture() public {
        uint256 tomorrow = block.timestamp + 1 days;
        feed.setRoundData(2000e8, tomorrow, tomorrow);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(feed), tomorrow));
        oracle.latestPrice(feed, MAX_AGE);
    }

    function test_RevertWhen_AnswerIsZero() public {
        feed.updateAnswer(0);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.InvalidPrice.selector, address(feed), 0));
        oracle.latestPrice(feed, MAX_AGE);
    }

    function test_RevertWhen_AnswerIsNegative() public {
        feed.updateAnswer(-1);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.InvalidPrice.selector, address(feed), -1));
        oracle.latestPrice(feed, MAX_AGE);
    }

    function testFuzz_PriceIsReturnedIffPositiveAndFresh(int256 answer, uint256 age, uint256 maxAge) public {
        age = bound(age, 0, 365 days);
        maxAge = bound(maxAge, 1, 365 days);
        feed.setRoundData(answer, block.timestamp - age, block.timestamp - age);

        if (answer <= 0) {
            vm.expectRevert(abi.encodeWithSelector(OracleLib.InvalidPrice.selector, address(feed), answer));
            oracle.latestPrice(feed, maxAge);
        } else if (age > maxAge) {
            vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(feed), block.timestamp - age));
            oracle.latestPrice(feed, maxAge);
        } else {
            assertEq(oracle.latestPrice(feed, maxAge), uint256(answer));
        }
    }

    /* requireSequencerUp */

    function test_PassesWhenSequencerHasBeenUpForLongEnough() public {
        MockV3Aggregator uptimeFeed = _uptimeFeed(0, block.timestamp - GRACE_PERIOD - 1);

        oracle.requireSequencerUp(uptimeFeed, GRACE_PERIOD);
    }

    function test_RevertWhen_SequencerIsDown() public {
        MockV3Aggregator uptimeFeed = _uptimeFeed(1, block.timestamp - 1 days);

        vm.expectRevert(OracleLib.SequencerDown.selector);
        oracle.requireSequencerUp(uptimeFeed, GRACE_PERIOD);
    }

    function test_RevertWhen_GracePeriodIsNotOver() public {
        uint256 upSince = block.timestamp - GRACE_PERIOD;
        MockV3Aggregator uptimeFeed = _uptimeFeed(0, upSince);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.SequencerGracePeriodNotOver.selector, upSince));
        oracle.requireSequencerUp(uptimeFeed, GRACE_PERIOD);
    }

    function test_RevertWhen_UptimeFeedHasNoRoundYet() public {
        MockV3Aggregator uptimeFeed = _uptimeFeed(0, 0);

        vm.expectRevert(OracleLib.SequencerDown.selector);
        oracle.requireSequencerUp(uptimeFeed, GRACE_PERIOD);
    }

    function _uptimeFeed(int256 status, uint256 since) private returns (MockV3Aggregator uptimeFeed) {
        uptimeFeed = new MockV3Aggregator(0, status);
        uptimeFeed.setRoundData(status, since, since);
    }
}
