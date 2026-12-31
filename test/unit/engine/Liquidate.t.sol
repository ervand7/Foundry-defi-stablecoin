// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {MockERC20} from "../../mocks/MockERC20.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract LiquidateTest is BaseTest {
    // Alice sits exactly on the threshold: 10 WETH at $2,000 against 10,000 DSC.
    uint256 internal constant COLLATERAL = 10 ether;
    uint256 internal constant DEBT = 10_000e18;

    function setUp() public override {
        super.setUp();
        _depositAndMint(alice, weth, COLLATERAL, DEBT);
        _fundWithDsc(liquidator, 20_000e18);
    }

    /* HEALTHY ZONE: at least 110% collateralised, the full bonus is available */

    function test_PartialLiquidationPaysTenPercentBonus() public {
        ethUsdFeed.updateAnswer(1600e8);
        assertEq(engine.healthFactorOf(alice), 0.8e18);
        uint256 supplyBefore = dsc.totalSupply();

        // 1,600 DSC buys $1,760 of WETH, which is 1.1 WETH at $1,600.
        vm.expectEmit();
        emit IDSCEngine.Liquidated(alice, liquidator, address(weth), 1600e18, 1.1 ether);

        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);

        assertEq(debtCovered, 1600e18);
        assertEq(seized, 1.1 ether);
        assertEq(weth.balanceOf(liquidator), 1.1 ether);
        assertEq(dsc.balanceOf(liquidator), 20_000e18 - 1600e18);
        assertEq(dsc.totalSupply(), supplyBefore - 1600e18);
        assertEq(engine.debtOf(alice), 8400e18);
        assertEq(engine.collateralBalanceOf(alice, address(weth)), 8.9 ether);
        // Better than before, and still below 1: nothing forces a liquidator to finish the job.
        assertEq(engine.healthFactorOf(alice), uint256(7120e18) * 1e18 / 8400e18);
    }

    function test_DebtToCoverIsCappedAtTheDebt() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, address(weth), type(uint256).max, NO_LIMIT);

        assertEq(debtCovered, DEBT);
        assertEq(seized, 6.875 ether);
        assertEq(engine.debtOf(alice), 0);
        assertEq(engine.collateralBalanceOf(alice, address(weth)), 3.125 ether);
        assertEq(engine.healthFactorOf(alice), type(uint256).max);
    }

    /// With an exact `debtToCover`, or with a minimum on the amount received, repaying 1 wei
    /// ahead of the liquidator would be enough to make a full liquidation revert. Here the fill
    /// just gets 1 wei smaller, and the price the liquidator asked for still holds.
    function test_BorrowerCannotBlockFullLiquidationByRepayingDust() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.prank(alice);
        engine.burnDsc(1);

        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, address(weth), DEBT, 1455e18);

        assertEq(debtCovered, DEBT - 1);
        assertEq(seized, 6.875 ether - 1);
        assertEq(engine.debtOf(alice), 0);
    }

    function test_SeizesWbtcInItsOwnDecimals() public {
        _depositAndMint(bob, wbtc, 1e8, 30_000e18);
        btcUsdFeed.updateAnswer(50_000e8);

        // 10,000 DSC buys $11,000 of WBTC, which is 0.22 BTC at $50,000.
        vm.prank(liquidator);
        (, uint256 seized) = engine.liquidate(bob, address(wbtc), 10_000e18, NO_LIMIT);

        assertEq(seized, 0.22e8);
        assertEq(wbtc.balanceOf(liquidator), 0.22e8);
        assertEq(engine.collateralBalanceOf(bob, address(wbtc)), 0.78e8);
    }

    function test_OnlyTheChosenCollateralIsSeized() public {
        _deposit(bob, weth, 5 ether);
        _depositAndMint(bob, wbtc, 0.5e8, 20_000e18);
        ethUsdFeed.updateAnswer(1000e8);
        assertEq(engine.healthFactorOf(bob), 0.875e18);

        vm.prank(liquidator);
        (, uint256 seized) = engine.liquidate(bob, address(wbtc), 6000e18, NO_LIMIT);

        assertEq(seized, 0.11e8);
        assertEq(engine.collateralBalanceOf(bob, address(wbtc)), 0.39e8);
        assertEq(engine.collateralBalanceOf(bob, address(weth)), 5 ether);
    }

    /* WHO CAN LIQUIDATE */

    function test_LiquidatorNeedsNoPositionAndNoAllowance() public {
        ethUsdFeed.updateAnswer(1600e8);
        vm.prank(liquidator);
        dsc.transfer(bob, 1600e18);

        vm.prank(bob);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);

        assertEq(weth.balanceOf(bob), 1.1 ether);
        assertEq(dsc.balanceOf(bob), 0);
    }

    /// The liquidator pays out of pocket and takes on no risk, so the state of its own position
    /// is irrelevant. Requiring it to be healthy only shrinks the set of liquidators in a crash.
    function test_LiquidatorsOwnHealthIsNotChecked() public {
        _depositAndMint(bob, weth, COLLATERAL, DEBT);
        ethUsdFeed.updateAnswer(1600e8);
        assertLt(engine.healthFactorOf(bob), 1e18);

        vm.prank(bob);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);

        assertEq(engine.debtOf(alice), 8400e18);
    }

    /// Repaying your own debt for your own collateral moves value from you to you.
    function test_SelfLiquidationExtractsNothing() public {
        ethUsdFeed.updateAnswer(1600e8);
        uint256 dscBefore = dsc.balanceOf(alice);

        vm.prank(alice);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);

        assertEq(weth.balanceOf(alice) + engine.collateralBalanceOf(alice, address(weth)), COLLATERAL);
        assertEq(dsc.balanceOf(alice), dscBefore - 1600e18);
        assertEq(engine.debtOf(alice), 8400e18);
    }

    /* THIN ZONE: under 110% collateralised, the bonus no longer fits */

    function test_BonusShrinksWhenCollateralRunsShort() public {
        // $10,500 of collateral against 10,000 DSC. The full bonus would need $11,000.
        ethUsdFeed.updateAnswer(1050e8);

        // 1,000 DSC per WETH is still below the market, so a limit at that price is satisfied.
        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, address(weth), type(uint256).max, 1000e18);

        assertEq(debtCovered, DEBT);
        assertEq(seized, COLLATERAL);
        assertEq(engine.debtOf(alice), 0);
        assertEq(engine.collateralBalanceOf(alice, address(weth)), 0);
        // Still a 5% gain for the liquidator, and no bad debt left behind.
        assertEq(engine.usdValue(address(weth), seized), 10_500e18);
    }

    /// Covering half the debt here would take $5,500 of the $10,500 and leave $5,000 backing
    /// 5,000 DSC, i.e. a worse position than before.
    function test_RevertWhen_PartialLiquidationWouldWorsenHealth() public {
        ethUsdFeed.updateAnswer(1050e8);

        vm.expectRevert(IDSCEngine.HealthFactorNotImproved.selector);
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 5000e18, NO_LIMIT);
    }

    /* UNDERWATER: collateral is worth less than the debt */

    function test_UnderwaterPositionCanBeClosedAtALoss() public {
        // $9,000 of collateral against 10,000 DSC.
        ethUsdFeed.updateAnswer(900e8);

        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, address(weth), type(uint256).max, NO_LIMIT);

        assertEq(debtCovered, DEBT);
        assertEq(seized, COLLATERAL);
        assertEq(engine.debtOf(alice), 0);
        assertLt(engine.usdValue(address(weth), seized), debtCovered);
    }

    function test_RevertWhen_UnderwaterPositionIsLiquidatedPartially() public {
        ethUsdFeed.updateAnswer(900e8);

        vm.expectRevert(IDSCEngine.HealthFactorNotImproved.selector);
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 5000e18, NO_LIMIT);
    }

    /* PRICE LIMIT: what the liquidator is willing to pay per token, whatever the fill turns out to be */

    /// With the full bonus 1,600 DSC buy 1.1 WETH, which is about 1,454.55 DSC per WETH.
    function test_PriceLimitIsCheckedAgainstTheActualFill() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.expectPartialRevert(IDSCEngine.PriceLimitExceeded.selector);
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1600e18, 1454e18);

        vm.prank(liquidator);
        (, uint256 seized) = engine.liquidate(alice, address(weth), 1600e18, 1455e18);

        assertEq(seized, 1.1 ether);
    }

    /// Closing this position pays 10,000 DSC for 10 WETH. A liquidator that counted on the full
    /// bonus at $1,050 expected to pay about 954.55 per WETH, and gets its DSC back untouched.
    function test_RevertWhen_ShrunkenBonusBreaksThePriceLimit() public {
        ethUsdFeed.updateAnswer(1050e8);
        uint256 limit = 955e18;
        uint256 minimumAtLimit = DEBT * 1 ether / limit;

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.PriceLimitExceeded.selector, COLLATERAL, minimumAtLimit));
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), type(uint256).max, limit);
    }

    /// On a position with several collaterals a fill can empty the smaller one, still improve
    /// health, and so go through at a price far above the market.
    function test_RevertWhen_SmallLegWouldBeBoughtAboveThePriceLimit() public {
        _deposit(bob, weth, 1 ether);
        _depositAndMint(bob, wbtc, 0.5e8, 16_000e18);
        btcUsdFeed.updateAnswer(50_000e8);

        // 4,000 DSC against a leg that holds 1 WETH worth $2,000.
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.PriceLimitExceeded.selector, 1 ether, 2 ether));
        vm.prank(liquidator);
        engine.liquidate(bob, address(weth), 4000e18, 2000e18);
    }

    /// Asking for a collateral the account does not hold burns DSC for nothing. The engine cannot
    /// tell a mistake from a donation, a price limit can.
    function test_RevertWhen_AccountDoesNotHoldTheCollateral() public {
        ethUsdFeed.updateAnswer(1600e8);
        uint256 limit = 60_000e18;
        uint256 minimumAtLimit = uint256(1600e18) * 1e8 / limit;

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.PriceLimitExceeded.selector, 0, minimumAtLimit));
        vm.prank(liquidator);
        engine.liquidate(alice, address(wbtc), 1600e18, limit);
    }

    function test_WithoutALimitEvenAnEmptyFillGoesThrough() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, address(wbtc), 1600e18, NO_LIMIT);

        assertEq(debtCovered, 1600e18);
        assertEq(seized, 0);
        assertEq(engine.debtOf(alice), 8400e18);
    }

    function test_RevertWhen_PriceLimitIsZero() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1600e18, 0);
    }

    /* GUARDS */

    function test_RevertWhen_PositionIsHealthy() public {
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.PositionHealthy.selector, 1e18));
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1000e18, NO_LIMIT);
    }

    function test_RevertWhen_AccountHasNoDebt() public {
        _deposit(bob, weth, 1 ether);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.PositionHealthy.selector, type(uint256).max));
        vm.prank(liquidator);
        engine.liquidate(bob, address(weth), 1000e18, NO_LIMIT);
    }

    function test_RevertWhen_DebtToCoverIsZero() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 0, NO_LIMIT);
    }

    function test_RevertWhen_TokenIsNotListed() public {
        MockERC20 stranger = new MockERC20("Stranger", "STR", 18);
        ethUsdFeed.updateAnswer(1600e8);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.CollateralNotListed.selector, address(stranger)));
        vm.prank(liquidator);
        engine.liquidate(alice, address(stranger), 1600e18, NO_LIMIT);
    }

    function test_RevertWhen_LiquidatorLacksDsc() public {
        ethUsdFeed.updateAnswer(1600e8);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, bob, 0, 1600e18));
        vm.prank(bob);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);
    }

    /* ORACLE OUTAGES */

    /// No price, no liquidation: seizing collateral at an outdated price is worse than waiting.
    function test_RevertWhen_PriceIsStale() public {
        ethUsdFeed.updateAnswer(1600e8);
        uint256 updatedAt = vm.getBlockTimestamp();
        _makeStale(address(weth));

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(ethUsdFeed), updatedAt));
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);
    }

    /// A position is valued through the feed of everything it holds. If an unhealthy borrower
    /// could add one unit of a token whose feed is down, nobody could value the position, and it
    /// would be out of the liquidators' reach for as long as the outage lasts.
    function test_UnpriceableDustCannotShieldAPositionFromLiquidation() public {
        uint256 btcUpdatedAt = vm.getBlockTimestamp();
        _makeStale(address(wbtc));
        ethUsdFeed.updateAnswer(1600e8);
        wbtc.mint(alice, 1);

        vm.startPrank(alice);
        wbtc.approve(address(engine), 1);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(btcUsdFeed), btcUpdatedAt));
        engine.depositCollateral(address(wbtc), 1);
        vm.stopPrank();

        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);

        assertEq(engine.debtOf(alice), 8400e18);
    }

    /// The other half of the same story, and a documented limitation (ADR 2): a collateral that
    /// was added while its feed worked does freeze the position once that feed stops.
    function test_RevertWhen_AnyHeldCollateralCannotBePriced() public {
        _deposit(alice, wbtc, 1);
        uint256 btcUpdatedAt = vm.getBlockTimestamp();
        _makeStale(address(wbtc));
        ethUsdFeed.updateAnswer(1600e8);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(btcUsdFeed), btcUpdatedAt));
        vm.prank(liquidator);
        engine.liquidate(alice, address(weth), 1600e18, NO_LIMIT);
    }
}
