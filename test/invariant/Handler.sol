// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";

import {DSCEngine} from "../../src/DSCEngine.sol";
import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {IDSCEngine} from "../../src/interfaces/IDSCEngine.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

/// @dev Drives the engine with a small fixed cast of accounts. Every call is bounded so that it
/// is expected to succeed, which lets the suite run with `fail_on_revert = true`. The one
/// exception is `liquidate`, where the only tolerated revert is checked explicitly.
contract Handler is Test {
    using Math for uint256;

    uint256 internal constant WAD = 1e18;
    uint256 internal constant ACTORS = 5;
    uint256 internal constant MAX_DEPOSIT_IN_TOKENS = 1000;

    DSCEngine internal engine;
    DecentralizedStableCoin internal dsc;
    address[] internal actors;
    MockERC20[] internal tokens;
    MockV3Aggregator[] internal feeds;
    int256[] internal startPrices;

    // Ghost state: collateral flows as seen from outside the engine.
    mapping(address token => uint256) public ghostDeposited;
    mapping(address token => uint256) public ghostWithdrawn;

    mapping(string action => uint256) internal calls;

    constructor(DSCEngine engine_) {
        engine = engine_;
        dsc = DecentralizedStableCoin(address(engine_.DSC()));

        address[] memory listed = engine_.collateralTokens();
        for (uint256 i; i < listed.length; ++i) {
            MockV3Aggregator feed = MockV3Aggregator(engine_.collateralConfig(listed[i]).priceFeed);
            (, int256 price,,,) = feed.latestRoundData();
            tokens.push(MockERC20(listed[i]));
            feeds.push(feed);
            startPrices.push(price);
        }

        for (uint256 i; i < ACTORS; ++i) {
            actors.push(makeAddr(string.concat("actor", vm.toString(i))));
        }
    }

    /* ACTIONS */

    function deposit(uint256 actorSeed, uint256 tokenSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        MockERC20 token = _token(tokenSeed);
        amount = bound(amount, 1, MAX_DEPOSIT_IN_TOKENS * 10 ** token.decimals());

        token.mint(actor, amount);
        vm.startPrank(actor);
        token.approve(address(engine), amount);
        engine.depositCollateral(address(token), amount);
        vm.stopPrank();

        ghostDeposited[address(token)] += amount;
        ++calls["deposit"];
    }

    /// @dev Every third mint goes all the way to the limit. Those are the positions the next
    /// price move tips over, and without them liquidations would almost never be reached.
    function mint(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        uint256 capacity = _mintCapacity(actor);
        if (capacity == 0) return;
        amount = amount % 3 == 0 ? capacity : bound(amount, 1, capacity);

        vm.prank(actor);
        engine.mintDsc(amount);

        ++calls["mint"];
    }

    function burn(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        uint256 repayable = Math.min(engine.debtOf(actor), dsc.balanceOf(actor));
        if (repayable == 0) return;
        amount = bound(amount, 1, repayable);

        vm.prank(actor);
        engine.burnDsc(amount);

        ++calls["burn"];
    }

    function redeem(uint256 actorSeed, uint256 tokenSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        MockERC20 token = _token(tokenSeed);
        uint256 withdrawable = _withdrawable(actor, token);
        if (withdrawable == 0) return;
        amount = bound(amount, 1, withdrawable);

        vm.prank(actor);
        engine.redeemCollateral(address(token), amount);

        ghostWithdrawn[address(token)] += amount;
        ++calls["redeem"];
    }

    function liquidate(uint256 liquidatorSeed, uint256 accountSeed, uint256 tokenSeed, uint256 debtToCover) external {
        address liquidator = _actor(liquidatorSeed);
        address account = _unhealthyActor(accountSeed);
        MockERC20 token = _token(tokenSeed);

        uint256 funds = dsc.balanceOf(liquidator);
        if (account == address(0) || funds == 0) return;
        debtToCover = bound(debtToCover, 1, funds);
        uint256 healthBefore = engine.healthFactorOf(account);

        vm.prank(liquidator);
        try engine.liquidate(account, address(token), debtToCover, type(uint256).max) returns (
            uint256 debtCovered, uint256 seized
        ) {
            assertGt(engine.healthFactorOf(account), healthBefore, "liquidation did not improve health");
            assertLe(
                engine.usdValue(address(token), seized),
                debtCovered.mulDiv(WAD + engine.LIQUIDATION_BONUS(), WAD),
                "liquidator was paid more than debt plus bonus"
            );

            ghostWithdrawn[address(token)] += seized;
            ++calls["liquidate"];
        } catch (bytes memory reason) {
            assertEq(bytes4(reason), IDSCEngine.HealthFactorNotImproved.selector, "unexpected liquidation revert");
            ++calls["liquidate (rejected)"];
        }
    }

    /// @dev DSC changing hands is what separates "who owes" from "who can repay".
    function transferDsc(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        uint256 balance = dsc.balanceOf(from);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);

        vm.prank(from);
        dsc.transfer(_actor(toSeed), amount);

        ++calls["transferDsc"];
    }

    /// @dev Moves one price by up to 20% either way, within two orders of magnitude of its start.
    function movePrice(uint256 tokenSeed, uint256 percent) external {
        uint256 i = bound(tokenSeed, 0, feeds.length - 1);
        (, int256 price,,,) = feeds[i].latestRoundData();

        price = price * int256(bound(percent, 80, 120)) / 100;
        price = bound(price, startPrices[i] / 100, startPrices[i] * 100);
        feeds[i].updateAnswer(price);

        ++calls["movePrice"];
    }

    /* WHAT THE INVARIANTS READ */

    function totalDebt() external view returns (uint256 sum) {
        for (uint256 i; i < actors.length; ++i) {
            sum += engine.debtOf(actors[i]);
        }
    }

    function totalCollateral(address token) external view returns (uint256 sum) {
        for (uint256 i; i < actors.length; ++i) {
            sum += engine.collateralBalanceOf(actors[i], token);
        }
    }

    function everyoneIsHealthy() external view returns (bool) {
        uint256 minHealth = engine.MIN_HEALTH_FACTOR();
        for (uint256 i; i < actors.length; ++i) {
            if (engine.healthFactorOf(actors[i]) < minHealth) return false;
        }
        return true;
    }

    function logCalls() external view {
        string[7] memory actions =
            ["deposit", "mint", "burn", "redeem", "liquidate", "liquidate (rejected)", "transferDsc"];
        for (uint256 i; i < actions.length; ++i) {
            console.log("%s: %d", actions[i], calls[actions[i]]);
        }
        console.log("movePrice: %d", calls["movePrice"]);
    }

    /* BOUNDS */

    function _actor(uint256 seed) private view returns (address) {
        return actors[bound(seed, 0, actors.length - 1)];
    }

    function _token(uint256 seed) private view returns (MockERC20) {
        return tokens[bound(seed, 0, tokens.length - 1)];
    }

    /// @dev First liquidatable actor at or after the seeded position, zero address if there is none.
    function _unhealthyActor(uint256 seed) private view returns (address) {
        uint256 minHealth = engine.MIN_HEALTH_FACTOR();
        uint256 start = bound(seed, 0, actors.length - 1);
        for (uint256 i; i < actors.length; ++i) {
            address actor = actors[(start + i) % actors.length];
            if (engine.healthFactorOf(actor) < minHealth) return actor;
        }
        return address(0);
    }

    function _mintCapacity(address actor) private view returns (uint256) {
        uint256 limit = engine.collateralValueOf(actor).mulDiv(engine.LIQUIDATION_THRESHOLD(), WAD);
        uint256 debt = engine.debtOf(actor);
        return limit > debt ? limit - debt : 0;
    }

    /// @dev Largest amount of `token` the actor can pull out without dropping below the threshold.
    /// The required value is rounded up and the token amount down, so the result errs on the
    /// side of leaving a few wei too many in.
    function _withdrawable(address actor, MockERC20 token) private view returns (uint256) {
        uint256 balance = engine.collateralBalanceOf(actor, address(token));
        uint256 debt = engine.debtOf(actor);
        if (debt == 0) return balance;

        uint256 required = debt.mulDiv(WAD, engine.LIQUIDATION_THRESHOLD(), Math.Rounding.Ceil);
        uint256 value = engine.collateralValueOf(actor);
        if (value <= required) return 0;

        return Math.min(balance, engine.tokenAmountFromUsd(address(token), value - required));
    }
}
