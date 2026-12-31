// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {DSCEngine} from "../../../src/DSCEngine.sol";
import {ReentrantERC20} from "../../mocks/ReentrantERC20.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

/// @dev Records what a third party sees when it reads the engine from inside a token transfer.
contract Observer {
    uint256 public collateralSeen;
    uint256 public debtSeen;

    function look(DSCEngine engine, address account, address token) external {
        collateralSeen = engine.collateralBalanceOf(account, token);
        debtSeen = engine.debtOf(account);
    }
}

/// @dev WETH and WBTC have no transfer hooks, but the engine should not rely on that.
contract ReentrancyTest is BaseTest {
    ReentrantERC20 internal token;

    function setUp() public override {
        super.setUp();
        token = new ReentrantERC20();
        _useEngine(new DSCEngine(_collateral(address(token), address(ethUsdFeed), 1 days), address(0)));

        token.mint(alice, 10 ether);
        vm.startPrank(alice);
        token.approve(address(engine), 10 ether);
        engine.depositCollateralAndMintDsc(address(token), 10 ether, 5000e18);
        vm.stopPrank();
    }

    function test_RevertWhen_TokenReentersDuringDeposit() public {
        token.mint(alice, 1 ether);
        vm.startPrank(alice);
        token.approve(address(engine), 1 ether);
        token.arm(address(engine), abi.encodeCall(engine.mintDsc, (1e18)));

        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        engine.depositCollateral(address(token), 1 ether);
        vm.stopPrank();
    }

    function test_RevertWhen_TokenReentersDuringRedeem() public {
        token.arm(address(engine), abi.encodeCall(engine.redeemCollateral, (address(token), 1 ether)));

        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        vm.prank(alice);
        engine.redeemCollateral(address(token), 1 ether);
    }

    function test_RevertWhen_TokenReentersDuringLiquidation() public {
        ethUsdFeed.updateAnswer(800e8);
        vm.prank(alice);
        dsc.transfer(liquidator, 1000e18);
        token.arm(address(engine), abi.encodeCall(engine.liquidate, (alice, address(token), 1, NO_LIMIT)));

        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        vm.prank(liquidator);
        engine.liquidate(alice, address(token), 1000e18, NO_LIMIT);
    }

    /// Views are not guarded, so they have to be right at any point a callback can happen.
    /// The books are final before the first token moves, which is what makes them safe to read.
    function test_ViewsShowSettledStateInsideATransfer() public {
        Observer observer = new Observer();
        token.arm(address(observer), abi.encodeCall(observer.look, (engine, alice, address(token))));

        vm.prank(alice);
        engine.redeemCollateralForDsc(address(token), 4 ether, 2000e18);

        assertEq(observer.collateralSeen(), 6 ether);
        assertEq(observer.debtSeen(), 3000e18);
    }
}
