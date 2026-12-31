// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {BaseTest} from "../utils/BaseTest.sol";
import {Handler} from "./Handler.sol";

/// @dev Properties that must hold after any sequence of deposits, mints, repayments, withdrawals,
/// liquidations, DSC transfers and price moves. None of them assumes prices behave.
contract InvariantsTest is BaseTest {
    Handler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new Handler(engine);

        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = Handler.deposit.selector;
        selectors[1] = Handler.mint.selector;
        selectors[2] = Handler.burn.selector;
        selectors[3] = Handler.redeem.selector;
        selectors[4] = Handler.liquidate.selector;
        selectors[5] = Handler.transferDsc.selector;
        selectors[6] = Handler.movePrice.selector;

        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// DSC only comes into existence as someone's debt and only disappears when debt is repaid.
    function invariant_SupplyEqualsTotalDebt() public view {
        assertEq(dsc.totalSupply(), handler.totalDebt());
    }

    /// The engine holds exactly the collateral its books attribute to depositors, and that
    /// matches what was observed going in and out.
    function invariant_CollateralHeldMatchesTheBooks() public view {
        _assertCollateralMatches(address(weth), weth.balanceOf(address(engine)));
        _assertCollateralMatches(address(wbtc), wbtc.balanceOf(address(engine)));
    }

    /// While no account is liquidatable, the collateral actually held covers the whole supply
    /// at least twice. This is the link between per-account health and system solvency.
    function invariant_HealthyAccountsMeanOvercollateralisedSystem() public view {
        if (!handler.everyoneIsHealthy()) return;

        uint256 collateralValue = engine.usdValue(address(weth), weth.balanceOf(address(engine)))
            + engine.usdValue(address(wbtc), wbtc.balanceOf(address(engine)));

        assertGe(collateralValue * engine.LIQUIDATION_THRESHOLD() / WAD, dsc.totalSupply());
    }

    /// Run with -vv to see how often each action went through.
    function afterInvariant() public view {
        handler.logCalls();
    }

    function _assertCollateralMatches(address token, uint256 held) private view {
        assertEq(held, handler.totalCollateral(token), "held != sum of balances");
        assertEq(held, handler.ghostDeposited(token) - handler.ghostWithdrawn(token), "held != net flows");
    }
}
