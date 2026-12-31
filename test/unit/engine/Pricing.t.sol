// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {DSCEngine} from "../../../src/DSCEngine.sol";
import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {MockERC20} from "../../mocks/MockERC20.sol";
import {MockV3Aggregator} from "../../mocks/MockV3Aggregator.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract PricingTest is BaseTest {
    function test_UsdValueOf18DecimalToken() public view {
        assertEq(engine.usdValue(address(weth), 15 ether), 30_000e18);
        assertEq(engine.usdValue(address(weth), 1), 2000);
    }

    /// The case the 18-decimals-everywhere maths gets wrong by a factor of 1e10.
    function test_UsdValueOf8DecimalToken() public view {
        assertEq(engine.usdValue(address(wbtc), 1e8), 60_000e18);
        assertEq(engine.usdValue(address(wbtc), 1), 0.0006e18);
    }

    function test_TokenAmountFromUsd() public view {
        assertEq(engine.tokenAmountFromUsd(address(weth), 100e18), 0.05 ether);
        assertEq(engine.tokenAmountFromUsd(address(wbtc), 60_000e18), 1e8);
        assertEq(engine.tokenAmountFromUsd(address(wbtc), 15_000e18), 0.25e8);
    }

    function test_ConversionsRoundDown() public {
        // $1 of BTC at $60,000 is 1,666.67 sats.
        assertEq(engine.tokenAmountFromUsd(address(wbtc), 1e18), 1666);

        // 3 wei of WETH at $2,000.5 is 6,001.5 wei of USD.
        ethUsdFeed.updateAnswer(2000.5e8);
        assertEq(engine.usdValue(address(weth), 3), 6001);
    }

    function test_ZeroConvertsToZero() public view {
        assertEq(engine.usdValue(address(weth), 0), 0);
        assertEq(engine.tokenAmountFromUsd(address(wbtc), 0), 0);
    }

    /// Nothing guarantees a USD feed has 8 decimals; AMPL/USD has 18, for one.
    function test_FeedDecimalsAreNotAssumed() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
        MockV3Aggregator feed = new MockV3Aggregator(18, 1.5e18);
        DSCEngine custom = new DSCEngine(_collateral(address(usdc), address(feed), 1 hours), address(0));

        assertEq(custom.usdValue(address(usdc), 2e6), 3e18);
        assertEq(custom.tokenAmountFromUsd(address(usdc), 3e18), 2e6);
    }

    function test_RevertWhen_PricingAnUnlistedToken() public {
        address stranger = makeAddr("stranger");

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.CollateralNotListed.selector, stranger));
        engine.usdValue(stranger, 1);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.CollateralNotListed.selector, stranger));
        engine.tokenAmountFromUsd(stranger, 1);
    }

    function test_CollateralValueSumsAllTokens() public {
        _deposit(alice, weth, 2 ether);
        _deposit(alice, wbtc, 0.5e8);

        assertEq(engine.collateralValueOf(alice), 4000e18 + 30_000e18);
        assertEq(engine.collateralValueOf(bob), 0);
    }

    function test_CalculateHealthFactor() public view {
        assertEq(engine.calculateHealthFactor(100e18, 200e18), 1e18);
        assertEq(engine.calculateHealthFactor(100e18, 150e18), 0.75e18);
        assertEq(engine.calculateHealthFactor(100e18, 1000e18), 5e18);
        assertEq(engine.calculateHealthFactor(100e18, 0), 0);
        assertEq(engine.calculateHealthFactor(0, 0), type(uint256).max);
    }

    function test_HealthFactorOfAnAccount() public {
        assertEq(engine.healthFactorOf(alice), type(uint256).max);

        _depositAndMint(alice, weth, 1 ether, 400e18);
        assertEq(engine.healthFactorOf(alice), 2.5e18);

        ethUsdFeed.updateAnswer(400e8);
        assertEq(engine.healthFactorOf(alice), 0.5e18);
    }
}
