// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract MintTest is BaseTest {
    // 10 WETH at $2,000 is $20,000 of collateral, which backs at most 10,000 DSC.
    uint256 internal constant COLLATERAL = 10 ether;
    uint256 internal constant MAX_DEBT = 10_000e18;

    function setUp() public override {
        super.setUp();
        _deposit(alice, weth, COLLATERAL);
    }

    function test_MintsToCallerAndRecordsDebt() public {
        vm.expectEmit();
        emit IDSCEngine.DscMinted(alice, 4000e18);

        vm.prank(alice);
        engine.mintDsc(4000e18);

        assertEq(dsc.balanceOf(alice), 4000e18);
        assertEq(engine.debtOf(alice), 4000e18);
        assertEq(dsc.totalSupply(), 4000e18);
        assertEq(engine.healthFactorOf(alice), 2.5e18);
    }

    function test_CanMintExactlyUpToTheThreshold() public {
        vm.prank(alice);
        engine.mintDsc(MAX_DEBT);

        assertEq(engine.healthFactorOf(alice), engine.MIN_HEALTH_FACTOR());
    }

    function test_RevertWhen_OneWeiOverTheThreshold() public {
        uint256 expectedHealth = engine.calculateHealthFactor(MAX_DEBT + 1, 20_000e18);
        assertLt(expectedHealth, 1e18);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.HealthFactorTooLow.selector, expectedHealth));
        vm.prank(alice);
        engine.mintDsc(MAX_DEBT + 1);
    }

    function test_RevertWhen_SecondMintCrossesTheThreshold() public {
        vm.startPrank(alice);
        engine.mintDsc(6000e18);

        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.HealthFactorTooLow.selector, 0.8e18));
        engine.mintDsc(6500e18);
        vm.stopPrank();
    }

    function test_RevertWhen_NoCollateral() public {
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.HealthFactorTooLow.selector, 0));
        vm.prank(bob);
        engine.mintDsc(1);
    }

    function test_RevertWhen_AmountIsZero() public {
        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        vm.prank(alice);
        engine.mintDsc(0);
    }

    function test_RevertWhen_PriceIsStale() public {
        uint256 updatedAt = vm.getBlockTimestamp();
        _makeStale(address(weth));

        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, address(ethUsdFeed), updatedAt));
        vm.prank(alice);
        engine.mintDsc(1e18);
    }

    function test_RevertWhen_PriceIsNotPositive() public {
        ethUsdFeed.updateAnswer(0);

        vm.expectRevert(abi.encodeWithSelector(OracleLib.InvalidPrice.selector, address(ethUsdFeed), 0));
        vm.prank(alice);
        engine.mintDsc(1e18);
    }

    function test_BorrowingPowerFollowsThePrice() public {
        ethUsdFeed.updateAnswer(3000e8);

        vm.prank(alice);
        engine.mintDsc(15_000e18);

        assertEq(engine.healthFactorOf(alice), 1e18);
    }

    function test_DepositAndMintInOneCall() public {
        weth.mint(bob, 1 ether);

        vm.startPrank(bob);
        weth.approve(address(engine), 1 ether);
        engine.depositCollateralAndMintDsc(address(weth), 1 ether, 1000e18);
        vm.stopPrank();

        assertEq(engine.collateralBalanceOf(bob, address(weth)), 1 ether);
        assertEq(engine.debtOf(bob), 1000e18);
        assertEq(dsc.balanceOf(bob), 1000e18);
        assertEq(weth.balanceOf(bob), 0);
    }

    function test_RevertWhen_DepositAndMintExceedsTheThreshold() public {
        weth.mint(bob, 1 ether);

        vm.startPrank(bob);
        weth.approve(address(engine), 1 ether);
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.HealthFactorTooLow.selector, 0.5e18));
        engine.depositCollateralAndMintDsc(address(weth), 1 ether, 2000e18);
        vm.stopPrank();

        assertEq(weth.balanceOf(bob), 1 ether);
    }

    function test_RevertWhen_DepositAndMintWithZeroDsc() public {
        weth.mint(bob, 1 ether);

        vm.startPrank(bob);
        weth.approve(address(engine), 1 ether);
        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        engine.depositCollateralAndMintDsc(address(weth), 1 ether, 0);
        vm.stopPrank();
    }
}
