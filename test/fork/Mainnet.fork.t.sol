// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";

import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {AggregatorV3Interface} from "../../src/interfaces/AggregatorV3Interface.sol";
import {IDSCEngine} from "../../src/interfaces/IDSCEngine.sol";
import {IDecentralizedStableCoin} from "../../src/interfaces/IDecentralizedStableCoin.sol";
import {OracleLib} from "../../src/libraries/OracleLib.sol";

/// @dev The engine against the real WETH, the real (8-decimal) WBTC and live Chainlink feeds.
/// Needs MAINNET_RPC_URL pointing at an archive node; without it the whole suite is skipped.
contract MainnetForkTest is Test {
    // Pinned so that runs are reproducible and served from the local RPC cache after the first one.
    uint256 internal constant FORK_BLOCK = 26_700_000;

    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;

    DSCEngine internal engine;
    IDecentralizedStableCoin internal dsc;
    AggregatorV3Interface internal btcUsdFeed;

    address internal alice = makeAddr("alice");
    address internal liquidator = makeAddr("liquidator");

    function setUp() public {
        string memory rpcUrl = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpcUrl).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpcUrl, FORK_BLOCK);

        engine = new DeployDSC().run();
        dsc = engine.DSC();
        btcUsdFeed = AggregatorV3Interface(engine.collateralConfig(WBTC).priceFeed);
    }

    function testFork_ReadsDecimalsOfRealTokensAndFeeds() public view {
        IDSCEngine.CollateralConfig memory weth = engine.collateralConfig(WETH);
        IDSCEngine.CollateralConfig memory wbtc = engine.collateralConfig(WBTC);

        assertEq(weth.tokenDecimals, 18);
        assertEq(wbtc.tokenDecimals, 8);
        assertEq(weth.feedDecimals, 8);
        assertEq(wbtc.feedDecimals, 8);
    }

    function testFork_OneWbtcIsWorthTheChainlinkAnswer() public view {
        (, int256 answer,,,) = btcUsdFeed.latestRoundData();

        uint256 value = engine.usdValue(WBTC, 1e8);

        assertEq(value, uint256(answer) * 1e10);
        // Sanity range, to catch a decimals mix-up that the line above would share.
        assertGt(value, 10_000e18);
        assertLt(value, 1_000_000e18);
    }

    function testFork_PricesAtTheForkBlockAreWithinTheStalenessWindow() public {
        engine.usdValue(WETH, 1 ether);
        engine.usdValue(WBTC, 1e8);

        skip(uint256(engine.collateralConfig(WETH).maxPriceAge) + 1 hours);

        vm.expectPartialRevert(OracleLib.StalePrice.selector);
        engine.usdValue(WETH, 1 ether);
    }

    function testFork_BorrowAgainstWbtcThenGetLiquidated() public {
        // Alice borrows to the limit against 1 WBTC.
        uint256 debt = engine.usdValue(WBTC, 1e8) / 2;
        deal(WBTC, alice, 1e8);
        vm.startPrank(alice);
        IERC20(WBTC).approve(address(engine), 1e8);
        engine.depositCollateralAndMintDsc(WBTC, 1e8, debt);
        vm.stopPrank();
        assertEq(dsc.balanceOf(alice), debt);

        // The liquidator gets its DSC from a comfortable WETH position.
        uint256 debtToCover = debt / 4;
        deal(WETH, liquidator, 100 ether);
        vm.startPrank(liquidator);
        IERC20(WETH).approve(address(engine), 100 ether);
        engine.depositCollateralAndMintDsc(WETH, 100 ether, debtToCover);
        vm.stopPrank();

        // BTC drops 20%.
        (uint80 roundId, int256 answer,,,) = btcUsdFeed.latestRoundData();
        int256 crashed = answer * 80 / 100;
        vm.mockCall(
            address(btcUsdFeed),
            abi.encodeCall(AggregatorV3Interface.latestRoundData, ()),
            abi.encode(roundId + 1, crashed, block.timestamp, block.timestamp, roundId + 1)
        );
        uint256 healthBefore = engine.healthFactorOf(alice);
        assertApproxEqRel(healthBefore, 0.8e18, 1e12);

        // The liquidator refuses to pay more than the new market price.
        uint256 marketPrice = uint256(crashed) * 1e10;
        uint256 expectedSats = debtToCover * 11 / 10 * 1e8 / marketPrice;
        vm.prank(liquidator);
        (uint256 debtCovered, uint256 seized) = engine.liquidate(alice, WBTC, debtToCover, marketPrice);

        assertEq(debtCovered, debtToCover);
        assertEq(seized, expectedSats);
        assertEq(IERC20(WBTC).balanceOf(liquidator), expectedSats);
        assertEq(dsc.balanceOf(liquidator), 0);
        assertEq(engine.debtOf(alice), debt - debtToCover);
        assertGt(engine.healthFactorOf(alice), healthBefore);
    }

    function testFork_WethRoundTrip() public {
        deal(WETH, alice, 5 ether);

        vm.startPrank(alice);
        IERC20(WETH).approve(address(engine), 5 ether);
        engine.depositCollateralAndMintDsc(WETH, 5 ether, 1000e18);
        engine.redeemCollateralForDsc(WETH, 5 ether, type(uint256).max);
        vm.stopPrank();

        assertEq(IERC20(WETH).balanceOf(alice), 5 ether);
        assertEq(IERC20(WETH).balanceOf(address(engine)), 0);
        assertEq(dsc.totalSupply(), 0);
    }
}
