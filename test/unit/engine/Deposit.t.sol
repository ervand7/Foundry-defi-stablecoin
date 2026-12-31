// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {DSCEngine} from "../../../src/DSCEngine.sol";
import {IDSCEngine} from "../../../src/interfaces/IDSCEngine.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {FalseReturnERC20} from "../../mocks/FalseReturnERC20.sol";
import {MockERC20} from "../../mocks/MockERC20.sol";
import {MockV3Aggregator} from "../../mocks/MockV3Aggregator.sol";
import {NoReturnERC20} from "../../mocks/NoReturnERC20.sol";
import {BaseTest} from "../../utils/BaseTest.sol";

contract DepositTest is BaseTest {
    uint256 internal constant AMOUNT = 10 ether;

    function setUp() public override {
        super.setUp();
        weth.mint(alice, AMOUNT);
        vm.prank(alice);
        weth.approve(address(engine), AMOUNT);
    }

    function test_CreditsTheDepositorAndPullsTheTokens() public {
        vm.expectEmit();
        emit IDSCEngine.CollateralDeposited(alice, address(weth), AMOUNT);

        vm.prank(alice);
        engine.depositCollateral(address(weth), AMOUNT);

        assertEq(engine.collateralBalanceOf(alice, address(weth)), AMOUNT);
        assertEq(weth.balanceOf(address(engine)), AMOUNT);
        assertEq(weth.balanceOf(alice), 0);
    }

    function test_DepositsAddUpPerToken() public {
        vm.startPrank(alice);
        engine.depositCollateral(address(weth), 4 ether);
        engine.depositCollateral(address(weth), 6 ether);
        vm.stopPrank();
        _deposit(alice, wbtc, 2e8);

        assertEq(engine.collateralBalanceOf(alice, address(weth)), AMOUNT);
        assertEq(engine.collateralBalanceOf(alice, address(wbtc)), 2e8);
        assertEq(engine.collateralValueOf(alice), 20_000e18 + 120_000e18);
    }

    function test_DoesNotMintOrCreateDebt() public {
        vm.prank(alice);
        engine.depositCollateral(address(weth), AMOUNT);

        assertEq(engine.debtOf(alice), 0);
        assertEq(dsc.totalSupply(), 0);
        assertEq(engine.healthFactorOf(alice), type(uint256).max);
    }

    /// Adding collateral only ever makes a position safer, so it should not depend on the oracle.
    function test_WorksWhilePriceIsStale() public {
        _makeStale(address(weth));

        vm.prank(alice);
        engine.depositCollateral(address(weth), AMOUNT);

        assertEq(engine.collateralBalanceOf(alice, address(weth)), AMOUNT);
    }

    /// The case that matters most: a borrower topping up during an outage to stay out of liquidation.
    function test_BorrowerCanTopUpWhilePriceIsStale() public {
        _depositAndMint(bob, weth, 1 ether, 1000e18);
        _makeStale(address(weth));

        _deposit(bob, weth, 1 ether);

        assertEq(engine.collateralBalanceOf(bob, address(weth)), 2 ether);
    }

    function test_BorrowerCanAddAnotherCollateral() public {
        _depositAndMint(bob, weth, 1 ether, 1000e18);

        _deposit(bob, wbtc, 1e8);

        assertEq(engine.collateralValueOf(bob), 2000e18 + 60_000e18);
    }

    /// The one deposit that does need a price. Once a borrower holds a token, the position can
    /// only be valued, and liquidated, while that token's feed works. Starting to hold one whose
    /// feed is already down would take the position out of reach for the price of a single unit.
    function test_RevertWhen_BorrowerAddsACollateralThatCannotBePriced() public {
        _depositAndMint(bob, weth, 1 ether, 1000e18);
        btcUsdFeed.updateAnswer(0);
        wbtc.mint(bob, 1);

        vm.startPrank(bob);
        wbtc.approve(address(engine), 1);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.InvalidPrice.selector, address(btcUsdFeed), 0));
        engine.depositCollateral(address(wbtc), 1);
        vm.stopPrank();
    }

    function test_DebtFreeAccountCanDepositACollateralThatCannotBePriced() public {
        btcUsdFeed.updateAnswer(0);

        _deposit(bob, wbtc, 1e8);

        assertEq(engine.collateralBalanceOf(bob, address(wbtc)), 1e8);
    }

    function test_RevertWhen_AmountIsZero() public {
        vm.expectRevert(IDSCEngine.ZeroAmount.selector);
        vm.prank(alice);
        engine.depositCollateral(address(weth), 0);
    }

    function test_RevertWhen_TokenIsNotListed() public {
        MockERC20 stranger = new MockERC20("Stranger", "STR", 18);
        stranger.mint(alice, AMOUNT);

        vm.startPrank(alice);
        stranger.approve(address(engine), AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(IDSCEngine.CollateralNotListed.selector, address(stranger)));
        engine.depositCollateral(address(stranger), AMOUNT);
        vm.stopPrank();
    }

    function test_RevertWhen_NotApproved() public {
        weth.mint(bob, AMOUNT);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(engine), 0, AMOUNT)
        );
        vm.prank(bob);
        engine.depositCollateral(address(weth), AMOUNT);
    }

    function test_RevertWhen_TokenReturnsFalse() public {
        FalseReturnERC20 token = new FalseReturnERC20();
        DSCEngine custom = new DSCEngine(_collateral(address(token), address(ethUsdFeed), 1 hours), address(0));
        token.mint(alice, AMOUNT);
        token.setFailing(true);

        vm.startPrank(alice);
        token.approve(address(custom), AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(token)));
        custom.depositCollateral(address(token), AMOUNT);
        vm.stopPrank();

        assertEq(custom.collateralBalanceOf(alice, address(token)), 0);
    }

    /// USDT-style tokens return nothing from transfer/transferFrom.
    function test_AcceptsTokensWithoutReturnValue() public {
        NoReturnERC20 token = new NoReturnERC20();
        MockV3Aggregator feed = new MockV3Aggregator(8, 1e8);
        DSCEngine custom = new DSCEngine(_collateral(address(token), address(feed), 1 hours), address(0));
        token.mint(alice, 500e6);

        vm.startPrank(alice);
        token.approve(address(custom), 500e6);
        custom.depositCollateral(address(token), 500e6);
        custom.redeemCollateral(address(token), 200e6);
        vm.stopPrank();

        assertEq(custom.collateralBalanceOf(alice, address(token)), 300e6);
        assertEq(token.balanceOf(address(custom)), 300e6);
        assertEq(token.balanceOf(alice), 200e6);
    }
}
