// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";

import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {IDSCEngine} from "../../src/interfaces/IDSCEngine.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

/// @dev Shared fixture. Deploys through the real deploy script, so the script is exercised by
/// every test, and exposes the local mocks it created.
abstract contract BaseTest is Test {
    uint256 internal constant WAD = 1e18;

    // Prices the deploy script gives the local mock feeds.
    int256 internal constant ETH_USD = 2000e8;
    int256 internal constant BTC_USD = 60_000e8;

    // `maxDscPerToken` of a liquidator that takes whatever fill it gets.
    uint256 internal constant NO_LIMIT = type(uint256).max;

    DSCEngine internal engine;
    DecentralizedStableCoin internal dsc;

    MockERC20 internal weth;
    MockERC20 internal wbtc;
    MockV3Aggregator internal ethUsdFeed;
    MockV3Aggregator internal btcUsdFeed;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal liquidator = makeAddr("liquidator");

    function setUp() public virtual {
        _useEngine(new DeployDSC().run());

        address[] memory tokens = engine.collateralTokens();
        weth = MockERC20(tokens[0]);
        wbtc = MockERC20(tokens[1]);
        ethUsdFeed = MockV3Aggregator(engine.collateralConfig(tokens[0]).priceFeed);
        btcUsdFeed = MockV3Aggregator(engine.collateralConfig(tokens[1]).priceFeed);

        vm.label(address(engine), "DSCEngine");
        vm.label(address(dsc), "DSC");
        vm.label(address(weth), "WETH");
        vm.label(address(wbtc), "WBTC");
        vm.label(address(ethUsdFeed), "ETH/USD");
        vm.label(address(btcUsdFeed), "BTC/USD");
    }

    /// @dev Points the fixture at `engine_`, for tests that need a differently configured one.
    function _useEngine(DSCEngine engine_) internal {
        engine = engine_;
        dsc = DecentralizedStableCoin(address(engine_.DSC()));
    }

    /// @dev Mints `amount` of `token` to `account` and deposits it.
    function _deposit(address account, MockERC20 token, uint256 amount) internal {
        token.mint(account, amount);
        vm.startPrank(account);
        token.approve(address(engine), amount);
        engine.depositCollateral(address(token), amount);
        vm.stopPrank();
    }

    function _depositAndMint(address account, MockERC20 token, uint256 collateralAmount, uint256 dscAmount) internal {
        _deposit(account, token, collateralAmount);
        vm.prank(account);
        engine.mintDsc(dscAmount);
    }

    /// @dev Gives `account` DSC the honest way: by opening a position far too safe to matter.
    function _fundWithDsc(address account, uint256 dscAmount) internal {
        uint256 collateral = engine.tokenAmountFromUsd(address(weth), dscAmount * 10) + 1;
        _depositAndMint(account, weth, collateral, dscAmount);
    }

    function _makeStale(address token) internal {
        skip(uint256(engine.collateralConfig(token).maxPriceAge) + 1);
    }

    function _collateral(address token, address priceFeed, uint32 maxPriceAge)
        internal
        pure
        returns (IDSCEngine.CollateralParams[] memory collaterals)
    {
        collaterals = new IDSCEngine.CollateralParams[](1);
        collaterals[0] = IDSCEngine.CollateralParams({token: token, priceFeed: priceFeed, maxPriceAge: maxPriceAge});
    }
}
