// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {DSCEngine} from "../../src/DSCEngine.sol";
import {IDSCEngine} from "../../src/interfaces/IDSCEngine.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";
import {BaseTest} from "../utils/BaseTest.sol";

/// @dev Stateless properties: one scenario per run, checked for arbitrary amounts and prices.
contract DSCEngineFuzzTest is BaseTest {
    function testFuzz_DepositThenRedeemIsLossless(bool useWbtc, uint256 amount) public {
        MockERC20 token = useWbtc ? wbtc : weth;
        amount = bound(amount, 1, type(uint128).max);

        _deposit(alice, token, amount);
        vm.prank(alice);
        engine.redeemCollateral(address(token), amount);

        assertEq(token.balanceOf(alice), amount);
        assertEq(token.balanceOf(address(engine)), 0);
        assertEq(engine.collateralBalanceOf(alice, address(token)), 0);
    }

    function testFuzz_MintingStopsExactlyAtTheThreshold(bool useWbtc, uint256 amount, uint256 price) public {
        (MockERC20 token, MockV3Aggregator feed) = useWbtc ? (wbtc, btcUsdFeed) : (weth, ethUsdFeed);
        amount = bound(amount, 10 ** token.decimals() / 100, 1e9 * 10 ** token.decimals());
        price = bound(price, 1e8, 1_000_000e8);
        feed.updateAnswer(int256(price));

        _deposit(alice, token, amount);
        uint256 maxDebt = engine.collateralValueOf(alice) / 2;

        vm.startPrank(alice);
        engine.mintDsc(maxDebt);
        assertGe(engine.healthFactorOf(alice), 1e18);

        vm.expectPartialRevert(IDSCEngine.HealthFactorTooLow.selector);
        engine.mintDsc(1);
        vm.stopPrank();
    }

    function testFuzz_PricingHandlesAnyDecimals(uint8 tokenDecimals, uint8 feedDecimals, uint256 price) public {
        tokenDecimals = uint8(bound(tokenDecimals, 0, 18));
        feedDecimals = uint8(bound(feedDecimals, 0, 18));
        // Whole-dollar price, expressed in the feed's own precision.
        price = bound(price, 1, 1_000_000);

        MockERC20 token = new MockERC20("Token", "TKN", tokenDecimals);
        MockV3Aggregator feed = new MockV3Aggregator(feedDecimals, int256(price * 10 ** feedDecimals));
        DSCEngine custom = new DSCEngine(_collateral(address(token), address(feed), 1 hours), address(0));

        uint256 oneToken = 10 ** tokenDecimals;
        assertEq(custom.usdValue(address(token), oneToken), price * 1e18);
        assertEq(custom.tokenAmountFromUsd(address(token), price * 1e18), oneToken);
    }

    function testFuzz_ConversionsNeverRoundUp(bool useWbtc, uint256 amount, uint256 price) public {
        (MockERC20 token, MockV3Aggregator feed) = useWbtc ? (wbtc, btcUsdFeed) : (weth, ethUsdFeed);
        amount = bound(amount, 0, type(uint96).max);
        price = bound(price, 1, 1_000_000e8);
        feed.updateAnswer(int256(price));

        uint256 value = engine.usdValue(address(token), amount);

        assertLe(engine.tokenAmountFromUsd(address(token), value), amount);
    }

    /// Whatever the price drop and the size of the fill, a liquidation either reverts or leaves
    /// the position better off, and never pays out more than the covered debt plus the bonus.
    function testFuzz_LiquidationNeverWorsensHealthOrOverpays(uint256 priceDrop, uint256 debtToCover) public {
        _depositAndMint(alice, weth, 10 ether, 10_000e18);
        _fundWithDsc(liquidator, 10_000e18);

        // 0.01% to 90% down from $2,000.
        priceDrop = bound(priceDrop, 1, 9000);
        ethUsdFeed.updateAnswer(ETH_USD * int256(10_000 - priceDrop) / 10_000);
        debtToCover = bound(debtToCover, 1, 10_000e18);

        uint256 healthBefore = engine.healthFactorOf(alice);
        uint256 dscBefore = dsc.balanceOf(liquidator);

        vm.prank(liquidator);
        try engine.liquidate(alice, address(weth), debtToCover, NO_LIMIT) returns (
            uint256 debtCovered, uint256 seized
        ) {
            assertEq(debtCovered, debtToCover);
            assertGt(engine.healthFactorOf(alice), healthBefore);
            assertLe(engine.usdValue(address(weth), seized), debtCovered * 11 / 10);
            assertEq(dsc.balanceOf(liquidator), dscBefore - debtCovered);
            assertEq(weth.balanceOf(liquidator), seized);
        } catch (bytes memory reason) {
            assertEq(bytes4(reason), IDSCEngine.HealthFactorNotImproved.selector);
        }
    }

    /// A fill that goes through never costs more per WETH than the limit, give or take the one
    /// wei of WETH lost to rounding.
    function testFuzz_LiquidationRespectsThePriceLimit(uint256 priceDrop, uint256 debtToCover, uint256 limit) public {
        _depositAndMint(alice, weth, 10 ether, 10_000e18);
        _fundWithDsc(liquidator, 10_000e18);

        priceDrop = bound(priceDrop, 1, 9000);
        ethUsdFeed.updateAnswer(ETH_USD * int256(10_000 - priceDrop) / 10_000);
        debtToCover = bound(debtToCover, 1, 10_000e18);
        limit = bound(limit, 1e18, 4000e18);

        vm.prank(liquidator);
        try engine.liquidate(alice, address(weth), debtToCover, limit) returns (uint256 debtCovered, uint256 seized) {
            assertLt(debtCovered * 1 ether, (seized + 1) * limit);
        } catch (bytes memory reason) {
            bytes4 selector = bytes4(reason);
            assertTrue(
                selector == IDSCEngine.PriceLimitExceeded.selector
                    || selector == IDSCEngine.HealthFactorNotImproved.selector
            );
        }
    }

    /// Closing a position in full is always possible while there is something to liquidate,
    /// including when it is deep under water.
    function testFuzz_FullLiquidationAlwaysGoesThrough(uint256 priceDrop) public {
        _depositAndMint(alice, weth, 10 ether, 10_000e18);
        _fundWithDsc(liquidator, 10_000e18);

        priceDrop = bound(priceDrop, 1, 9999);
        ethUsdFeed.updateAnswer(ETH_USD * int256(10_000 - priceDrop) / 10_000);

        vm.prank(liquidator);
        (uint256 debtCovered,) = engine.liquidate(alice, address(weth), type(uint256).max, NO_LIMIT);

        assertEq(debtCovered, 10_000e18);
        assertEq(engine.debtOf(alice), 0);
        assertEq(dsc.totalSupply(), 10_000e18);
    }
}
