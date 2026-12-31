// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract BurnTest is BaseTest {
    uint256 internal constant DEBT = 10_000e18;

    function setUp() public override {
        super.setUp();
        _depositAndMint(alice, weth, 10 ether, DEBT);
    }

    function test_ReducesDebtAndSupply() public {
        vm.expectEmit();
        emit IDSCEngine.DscBurned(alice, 4000e18);

        vm.prank(alice);
        uint256 burned = engine.burnDsc(4000e18);

        assertEq(burned, 4000e18);
        assertEq(engine.debtOf(alice), 6000e18);
        assertEq(dsc.balanceOf(alice), 6000e18);
        assertEq(dsc.totalSupply(), 6000e18);
    }

    /// The engine burns from the caller directly; the old approve-then-burn dance is gone.
    function test_NeedsNoAllowance() public {
        assertEq(dsc.allowance(alice, address(engine)), 0);

        vm.prank(alice);
        engine.burnDsc(DEBT);

        assertEq(engine.debtOf(alice), 0);
    }

    function test_AmountIsCappedAtDebt() public {
        // Alice holds more DSC than she owes.
        _fundWithDsc(bob, 500e18);
        vm.prank(bob);
        dsc.transfer(alice, 500e18);

        vm.prank(alice);
        uint256 burned = engine.burnDsc(type(uint256).max);

        assertEq(burned, DEBT);
        assertEq(engine.debtOf(alice), 0);
        assertEq(dsc.balanceOf(alice), 500e18);
    }

    function test_WorksWhilePriceIsStale() public {
        _makeStale(address(weth));

        vm.prank(alice);
        engine.burnDsc(1000e18);

        assertEq(engine.debtOf(alice), 9000e18);
    }

    /// A partial repayment that still leaves the position liquidatable is better than none.
    function test_UnhealthyPositionCanRepayPartially() public {
        ethUsdFeed.updateAnswer(1000e8);
        assertEq(engine.healthFactorOf(alice), 0.5e18);

        vm.prank(alice);
        engine.burnDsc(2000e18);

        assertEq(engine.healthFactorOf(alice), 0.625e18);
    }

    function test_RevertWhen_AmountIsZero() public {
        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        vm.prank(alice);
        engine.burnDsc(0);
    }

    /// Holding DSC is not the same as owing it.
    function test_RevertWhen_CallerHasNoDebt() public {
        vm.prank(alice);
        dsc.transfer(bob, 100e18);

        vm.expectRevert(IDSCEngine.NoDebt.selector);
        vm.prank(bob);
        engine.burnDsc(100e18);
    }

    function test_RevertWhen_CallerSpentTheDsc() public {
        vm.startPrank(alice);
        dsc.transfer(bob, 7000e18);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, alice, 3000e18, 5000e18));
        engine.burnDsc(5000e18);
        vm.stopPrank();
    }
}
