// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {DSCEngine} from "../../../src/DSCEngine.sol";
import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {MockERC20} from "../../mocks/MockERC20.sol";
import {MockV3Aggregator} from "../../mocks/MockV3Aggregator.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract ConstructorTest is BaseTest {
    uint32 internal constant MAX_PRICE_AGE = 1 hours;

    function test_ListsCollateralsInOrder() public view {
        address[] memory tokens = engine.collateralTokens();

        assertEq(tokens.length, 2);
        assertEq(tokens[0], address(weth));
        assertEq(tokens[1], address(wbtc));
    }

    function test_ReadsDecimalsFromTokenAndFeed() public view {
        IDSCEngine.CollateralConfig memory config = engine.collateralConfig(address(wbtc));

        assertEq(config.priceFeed, address(btcUsdFeed));
        assertEq(config.maxPriceAge, type(uint32).max);
        assertEq(config.tokenDecimals, 8);
        assertEq(config.feedDecimals, 8);
    }

    function test_DeploysDscWithEngineAsItsOnlyMinter() public view {
        assertEq(dsc.ENGINE(), address(engine));
        assertEq(dsc.totalSupply(), 0);
    }

    function test_SequencerFeedIsOptional() public {
        assertEq(address(engine.SEQUENCER_UPTIME_FEED()), address(0));

        address uptimeFeed = address(new MockV3Aggregator(0, 0));
        DSCEngine l2Engine = new DSCEngine(_collateral(address(weth), address(ethUsdFeed), MAX_PRICE_AGE), uptimeFeed);
        assertEq(address(l2Engine.SEQUENCER_UPTIME_FEED()), uptimeFeed);
    }

    function test_EmitsCollateralListed() public {
        vm.expectEmit();
        emit IDSCEngine.CollateralListed(address(weth), address(ethUsdFeed), MAX_PRICE_AGE);
        new DSCEngine(_collateral(address(weth), address(ethUsdFeed), MAX_PRICE_AGE), address(0));
    }

    function test_RevertWhen_ThereIsNoCollateral() public {
        vm.expectRevert(IDSCEngine.NoCollaterals.selector);
        new DSCEngine(new IDSCEngine.CollateralParams[](0), address(0));
    }

    function test_RevertWhen_TokenIsZeroAddress() public {
        vm.expectRevert(IDSCEngine.ZeroAddress.selector);
        new DSCEngine(_collateral(address(0), address(ethUsdFeed), MAX_PRICE_AGE), address(0));
    }

    function test_RevertWhen_PriceFeedIsZeroAddress() public {
        vm.expectRevert(IDSCEngine.ZeroAddress.selector);
        new DSCEngine(_collateral(address(weth), address(0), MAX_PRICE_AGE), address(0));
    }

    function test_RevertWhen_MaxPriceAgeIsZero() public {
        vm.expectRevert(IDSCEngine.ZeroMaxPriceAge.selector);
        new DSCEngine(_collateral(address(weth), address(ethUsdFeed), 0), address(0));
    }

    /// A token listed twice would be counted twice in every collateral valuation.
    function test_RevertWhen_TokenIsListedTwice() public {
        IDSCEngine.CollateralParams[] memory collaterals = new IDSCEngine.CollateralParams[](2);
        collaterals[0] = _collateral(address(weth), address(ethUsdFeed), MAX_PRICE_AGE)[0];
        collaterals[1] = _collateral(address(weth), address(btcUsdFeed), MAX_PRICE_AGE)[0];

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.CollateralAlreadyListed.selector, address(weth)));
        new DSCEngine(collaterals, address(0));
    }

    function test_RevertWhen_TokenHasMoreThan18Decimals() public {
        MockERC20 token = new MockERC20("Too Precise", "PREC", 19);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.UnsupportedDecimals.selector, address(token), 19));
        new DSCEngine(_collateral(address(token), address(ethUsdFeed), MAX_PRICE_AGE), address(0));
    }

    function test_RevertWhen_FeedHasMoreThan18Decimals() public {
        MockV3Aggregator feed = new MockV3Aggregator(19, 1);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.UnsupportedDecimals.selector, address(feed), 19));
        new DSCEngine(_collateral(address(weth), address(feed), MAX_PRICE_AGE), address(0));
    }

    /* FEED VALIDATION: nothing can be changed later, so a bad feed has to fail the deployment */

    function test_RevertWhen_PriceFeedIsAlreadyStale() public {
        MockV3Aggregator feed = new MockV3Aggregator(8, ETH_USD);
        uint256 updatedAt = vm.getBlockTimestamp();
        skip(MAX_PRICE_AGE + 1);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(feed), updatedAt));
        new DSCEngine(_collateral(address(weth), address(feed), MAX_PRICE_AGE), address(0));
    }

    function test_RevertWhen_PriceFeedHasNoAnswer() public {
        MockV3Aggregator feed = new MockV3Aggregator(8, 0);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.InvalidPrice.selector, address(feed), 0));
        new DSCEngine(_collateral(address(weth), address(feed), MAX_PRICE_AGE), address(0));
    }

    /// Both contracts answer `decimals()`, so only the price read tells them apart.
    function test_RevertWhen_TokenAndFeedAreSwapped() public {
        vm.expectRevert();
        new DSCEngine(_collateral(address(ethUsdFeed), address(weth), MAX_PRICE_AGE), address(0));
    }

    function test_RevertWhen_UptimeFeedIsNotAFeed() public {
        IDSCEngine.CollateralParams[] memory collaterals =
            _collateral(address(weth), address(ethUsdFeed), MAX_PRICE_AGE);

        vm.expectRevert();
        new DSCEngine(collaterals, makeAddr("no code here"));

        vm.expectRevert();
        new DSCEngine(collaterals, address(wbtc));
    }

    function test_Constants() public view {
        assertEq(engine.LIQUIDATION_THRESHOLD(), 0.5e18);
        assertEq(engine.LIQUIDATION_BONUS(), 0.1e18);
        assertEq(engine.MIN_HEALTH_FACTOR(), 1e18);
        assertEq(engine.SEQUENCER_GRACE_PERIOD(), 1 hours);
    }
}
