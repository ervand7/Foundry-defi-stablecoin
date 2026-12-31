// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract RedeemTest is BaseTest {
    uint256 internal constant COLLATERAL = 10 ether;
    uint256 internal constant DEBT = 5000e18;

    function setUp() public override {
        super.setUp();
        _depositAndMint(alice, weth, COLLATERAL, DEBT);
    }

    function test_SendsCollateralBack() public {
        vm.expectEmit();
        emit IDSCEngine.CollateralRedeemed(alice, address(weth), 2 ether);

        vm.prank(alice);
        engine.redeemCollateral(address(weth), 2 ether);

        assertEq(engine.collateralBalanceOf(alice, address(weth)), 8 ether);
        assertEq(weth.balanceOf(alice), 2 ether);
        assertEq(weth.balanceOf(address(engine)), 8 ether);
    }

    function test_CanRedeemDownToTheThreshold() public {
        vm.prank(alice);
        engine.redeemCollateral(address(weth), 5 ether);

        assertEq(engine.healthFactorOf(alice), 1e18);
    }

    function test_RevertWhen_OneWeiBelowTheThreshold() public {
        uint256 valueLeft = engine.usdValue(address(weth), 5 ether - 1);
        uint256 expectedHealth = engine.calculateHealthFactor(DEBT, valueLeft);
        assertLt(expectedHealth, 1e18);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.HealthFactorTooLow.selector, expectedHealth));
        vm.prank(alice);
        engine.redeemCollateral(address(weth), 5 ether + 1);
    }

    function test_RevertWhen_AmountIsZero() public {
        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        vm.prank(alice);
        engine.redeemCollateral(address(weth), 0);
    }

    function test_RevertWhen_MoreThanDeposited() public {
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.InsufficientCollateral.selector, COLLATERAL, COLLATERAL + 1));
        vm.prank(alice);
        engine.redeemCollateral(address(weth), COLLATERAL + 1);
    }

    function test_RevertWhen_TokenWasNeverDeposited() public {
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.InsufficientCollateral.selector, 0, 1));
        vm.prank(alice);
        engine.redeemCollateral(address(wbtc), 1);
    }

    function test_RevertWhen_RedeemingSomeoneElsesCollateral() public {
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.InsufficientCollateral.selector, 0, 1 ether));
        vm.prank(bob);
        engine.redeemCollateral(address(weth), 1 ether);
    }

    function test_DebtFreeAccountCanWithdrawEverything() public {
        _deposit(bob, wbtc, 3e8);

        vm.prank(bob);
        engine.redeemCollateral(address(wbtc), 3e8);

        assertEq(wbtc.balanceOf(bob), 3e8);
        assertEq(engine.collateralBalanceOf(bob, address(wbtc)), 0);
    }

    /// Nothing is at risk without debt, so a dead oracle must not lock those deposits in.
    /// The withdrawal is partial on purpose: what stays behind must not be priced either.
    function test_DebtFreeAccountCanWithdrawDuringOracleOutage() public {
        _deposit(bob, weth, 1 ether);
        _makeStale(address(weth));
        ethUsdFeed.setRoundData(-1, block.timestamp, block.timestamp);

        vm.prank(bob);
        engine.redeemCollateral(address(weth), 0.4 ether);

        assertEq(weth.balanceOf(bob), 0.4 ether);
        assertEq(engine.healthFactorOf(bob), type(uint256).max);
    }

    function test_RevertWhen_IndebtedAccountWithdrawsWhilePriceIsStale() public {
        uint256 updatedAt = vm.getBlockTimestamp();
        _makeStale(address(weth));

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(ethUsdFeed), updatedAt));
        vm.prank(alice);
        engine.redeemCollateral(address(weth), 1 ether);
    }

    /// Alice holds no WBTC, so a broken BTC feed is none of her business.
    function test_BrokenFeedOfUnusedCollateralDoesNotFreezeThePosition() public {
        btcUsdFeed.updateAnswer(0);

        vm.startPrank(alice);
        engine.redeemCollateral(address(weth), 1 ether);
        engine.mintDsc(1000e18);
        vm.stopPrank();

        assertEq(engine.healthFactorOf(alice), 1.5e18);
    }

    function test_RedeemForDscClosesThePositionInOneCall() public {
        vm.prank(alice);
        uint256 burned = engine.redeemCollateralForDsc(address(weth), COLLATERAL, type(uint256).max);

        assertEq(burned, DEBT);
        assertEq(engine.debtOf(alice), 0);
        assertEq(engine.collateralBalanceOf(alice, address(weth)), 0);
        assertEq(weth.balanceOf(alice), COLLATERAL);
        assertEq(dsc.totalSupply(), 0);
    }

    /// Withdrawing 8 of 10 WETH alone would break the position; repaying in the same call fixes it,
    /// because health is only checked once both legs are booked.
    function test_RedeemForDscChecksHealthOnTheNetResult() public {
        vm.prank(alice);
        engine.redeemCollateralForDsc(address(weth), 8 ether, 3000e18);

        assertEq(engine.debtOf(alice), 2000e18);
        assertEq(engine.healthFactorOf(alice), 1e18);
    }

    /// Without debt there is nothing to burn; the plain redeem is the call to use.
    function test_RevertWhen_RedeemForDscIsCalledWithoutDebt() public {
        _deposit(bob, weth, 1 ether);

        vm.expectRevert(IDSCEngine.NoDebt.selector);
        vm.prank(bob);
        engine.redeemCollateralForDsc(address(weth), 1 ether, 1e18);
    }

    function test_RevertWhen_RedeemForDscLeavesPositionUnhealthy() public {
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.HealthFactorTooLow.selector, 0.5e18));
        vm.prank(alice);
        engine.redeemCollateralForDsc(address(weth), 8 ether, 1000e18);
    }
}
