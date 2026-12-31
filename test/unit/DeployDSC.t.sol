// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Test} from "forge-std/Test.sol";

import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {FaucetToken} from "../../script/FaucetToken.sol";
import {NetworkConfig} from "../../script/NetworkConfig.s.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {AggregatorV3Interface} from "../../src/interfaces/AggregatorV3Interface.sol";
import {IDSCEngine} from "../../src/interfaces/IDSCEngine.sol";

contract DeployDSCTest is Test {
    address internal constant SEPOLIA_ETH_USD = 0x694AA1769357215DE4FAC081bf1f309aDC325306;
    address internal constant SEPOLIA_BTC_USD = 0x1b44F3514812d835EB1BDB0acB33d3fA3351Ee43;

    DeployDSC internal deployer;

    function setUp() public {
        deployer = new DeployDSC();
    }

    function test_LocalDeploymentComesWithMockTokensAndFeeds() public {
        DSCEngine engine = deployer.run();

        address[] memory tokens = engine.collateralTokens();
        assertEq(tokens.length, 2);
        assertEq(IERC20Metadata(tokens[0]).symbol(), "WETH");
        assertEq(IERC20Metadata(tokens[1]).symbol(), "WBTC");
        assertEq(engine.usdValue(tokens[0], 1 ether), 2000e18);
        assertEq(engine.usdValue(tokens[1], 1e8), 60_000e18);
        assertEq(address(engine.SEQUENCER_UPTIME_FEED()), address(0));
    }

    /// Sepolia pairs the real Chainlink feeds with faucet tokens. The feeds do not exist in the
    /// test EVM, so what the constructor reads from them is stubbed.
    function test_SepoliaDeploymentUsesChainlinkFeedsAndFaucetTokens() public {
        vm.chainId(11_155_111);
        _stubFeed(SEPOLIA_ETH_USD, 2000e8);
        _stubFeed(SEPOLIA_BTC_USD, 60_000e8);

        DSCEngine engine = deployer.run();

        address[] memory tokens = engine.collateralTokens();
        IDSCEngine.CollateralConfig memory weth = engine.collateralConfig(tokens[0]);
        IDSCEngine.CollateralConfig memory wbtc = engine.collateralConfig(tokens[1]);
        assertEq(weth.priceFeed, SEPOLIA_ETH_USD);
        assertEq(wbtc.priceFeed, SEPOLIA_BTC_USD);
        assertEq(weth.tokenDecimals, 18);
        assertEq(wbtc.tokenDecimals, 8);
        assertEq(weth.maxPriceAge, 3 hours);

        FaucetToken(tokens[1]).mint(address(this), 2e8);
        assertEq(engine.usdValue(tokens[1], FaucetToken(tokens[1]).balanceOf(address(this))), 120_000e18);
    }

    /// Falling back to mocks on an unknown chain would deploy worthless collateral somewhere real.
    function test_RevertWhen_ChainIsUnknown() public {
        vm.chainId(137);

        vm.expectRevert(abi.encodeWithSelector(NetworkConfig.UnsupportedChain.selector, 137));
        deployer.run();
    }

    function _stubFeed(address feed, int256 answer) private {
        vm.mockCall(feed, abi.encodeCall(AggregatorV3Interface.decimals, ()), abi.encode(uint8(8)));
        vm.mockCall(
            feed,
            abi.encodeCall(AggregatorV3Interface.latestRoundData, ()),
            abi.encode(uint80(1), answer, block.timestamp, block.timestamp, uint80(1))
        );
    }
}
