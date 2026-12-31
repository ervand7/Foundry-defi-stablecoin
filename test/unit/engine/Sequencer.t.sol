// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {DSCEngine} from "../../../src/DSCEngine.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {MockV3Aggregator} from "../../mocks/MockV3Aggregator.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

/// @dev Same engine, deployed the way it would be on an L2: with a sequencer uptime feed.
contract SequencerTest is BaseTest {
    int256 internal constant UP = 0;
    int256 internal constant DOWN = 1;

    MockV3Aggregator internal uptimeFeed;
    uint256 internal gracePeriod;

    function setUp() public override {
        super.setUp();
        vm.warp(1_750_000_000);
        // The answer from before the warp is ancient by now, and an engine refuses to list a dead feed.
        ethUsdFeed.updateAnswer(ETH_USD);

        uptimeFeed = new MockV3Aggregator(0, UP);
        _useEngine(new DSCEngine(_collateral(address(weth), address(ethUsdFeed), 1 days), address(uptimeFeed)));
        gracePeriod = engine.SEQUENCER_GRACE_PERIOD();

        // Up since long ago.
        uptimeFeed.setRoundData(UP, block.timestamp - 30 days, block.timestamp - 30 days);

        _deposit(alice, weth, 10 ether);
    }

    function test_PricesAreUsedWhileSequencerIsUp() public {
        vm.prank(alice);
        engine.mintDsc(10_000e18);

        assertEq(engine.healthFactorOf(alice), 1e18);
    }

    function test_RevertWhen_SequencerIsDown() public {
        uptimeFeed.updateAnswer(DOWN);

        vm.expectRevert(OracleLib.SequencerDown.selector);
        vm.prank(alice);
        engine.mintDsc(1e18);
    }

    function test_RevertWhen_SequencerJustCameBack() public {
        uptimeFeed.updateAnswer(UP);
        uint256 upSince = vm.getBlockTimestamp();
        skip(gracePeriod);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.SequencerGracePeriodNotOver.selector, upSince));
        vm.prank(alice);
        engine.mintDsc(1e18);
    }

    function test_ResumesOnceGracePeriodIsOver() public {
        uptimeFeed.updateAnswer(UP);
        skip(gracePeriod + 1);

        vm.prank(alice);
        engine.mintDsc(1e18);

        assertEq(engine.debtOf(alice), 1e18);
    }

    /// Arbitrum's feed reports startedAt == 0 until it receives its first L1 update.
    function test_RevertWhen_UptimeFeedIsNotInitialised() public {
        uptimeFeed.setRoundData(UP, 0, 0);

        vm.expectRevert(OracleLib.SequencerDown.selector);
        vm.prank(alice);
        engine.mintDsc(1e18);
    }

    /// The point of the grace period: borrowers get time to react before liquidators do.
    function test_LiquidationsWaitForTheGracePeriod() public {
        vm.prank(alice);
        engine.mintDsc(10_000e18);
        vm.prank(alice);
        dsc.transfer(liquidator, 1600e18);

        uptimeFeed.updateAnswer(DOWN);
        skip(2 hours);
        ethUsdFeed.updateAnswer(1600e8);
        uptimeFeed.updateAnswer(UP);
        uint256 upSince = vm.getBlockTimestamp();

        vm.expectRevert(abi.encodeWithSelector(OracleLib.SequencerGracePeriodNotOver.selector, upSince));
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);

        // Alice uses the window to top up, and is safe by the time it closes.
        _deposit(alice, weth, 5 ether);
        skip(gracePeriod + 1);

        assertGe(engine.healthFactorOf(alice), 1e18);
    }

    function test_RiskReducingActionsIgnoreTheSequencer() public {
        vm.prank(alice);
        engine.mintDsc(1000e18);
        _deposit(bob, weth, 1 ether);
        uptimeFeed.updateAnswer(DOWN);

        _deposit(alice, weth, 1 ether);
        vm.prank(alice);
        engine.burnDsc(1000e18);
        vm.prank(bob);
        engine.redeemCollateral(address(weth), 0.4 ether);

        assertEq(engine.debtOf(alice), 0);
        assertEq(weth.balanceOf(bob), 0.4 ether);
    }
}
