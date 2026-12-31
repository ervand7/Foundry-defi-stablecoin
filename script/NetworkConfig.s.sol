// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";

import {IDSCEngine} from "../src/interfaces/IDSCEngine.sol";
import {MockERC20} from "../test/mocks/MockERC20.sol";
import {MockV3Aggregator} from "../test/mocks/MockV3Aggregator.sol";
import {FaucetToken} from "./FaucetToken.sol";

/// @notice Constructor arguments of the engine for every chain the deploy script knows about.
abstract contract NetworkConfig is Script {
    struct Config {
        IDSCEngine.CollateralParams[] collaterals;
        address sequencerUptimeFeed;
    }

    error UnsupportedChain(uint256 chainId);
    error MainnetIsForkOnly();

    uint256 internal constant MAINNET = 1;
    uint256 internal constant SEPOLIA = 11_155_111;
    uint256 internal constant ANVIL = 31_337;

    uint8 internal constant WETH_DECIMALS = 18;
    uint8 internal constant WBTC_DECIMALS = 8;

    // Local mocks
    uint8 internal constant MOCK_FEED_DECIMALS = 8;
    int256 internal constant MOCK_ETH_USD_PRICE = 2000e8;
    int256 internal constant MOCK_BTC_USD_PRICE = 60_000e8;
    // Mock feeds only move when someone calls `updateAnswer`, so locally answers never expire.
    uint32 internal constant MOCK_MAX_PRICE_AGE = type(uint32).max;

    /// @dev Has to run inside a broadcast: every chain except mainnet deploys helper contracts.
    /// An unknown chain is an error on purpose, so that a typo in `--rpc-url` cannot end with
    /// mock tokens deployed as collateral on a real network.
    function _config() internal returns (Config memory) {
        if (block.chainid == MAINNET) return _mainnet();
        if (block.chainid == SEPOLIA) return _sepolia();
        if (block.chainid == ANVIL) return _anvil();
        revert UnsupportedChain(block.chainid);
    }

    /// @dev For fork tests and dry runs. The contracts are unaudited, so the script refuses to
    /// broadcast them to mainnet.
    function _mainnet() private view returns (Config memory config) {
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) revert MainnetIsForkOnly();

        // ETH/USD and BTC/USD both have a 1h heartbeat (0.5% deviation); the rest is slack for
        // updates that land late under congestion.
        uint32 maxPriceAge = 1 hours + 15 minutes;

        config.collaterals = new IDSCEngine.CollateralParams[](2);
        config.collaterals[0] = IDSCEngine.CollateralParams({
            token: 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
            priceFeed: 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419,
            maxPriceAge: maxPriceAge
        });
        config.collaterals[1] = IDSCEngine.CollateralParams({
            token: 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599,
            priceFeed: 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c,
            maxPriceAge: maxPriceAge
        });
    }

    /// @dev Real Chainlink feeds, but freshly deployed faucet tokens: Sepolia has no canonical
    /// WBTC, and this way anyone can try the protocol without hunting for testnet assets.
    function _sepolia() private returns (Config memory config) {
        // Testnet feeds are updated less reliably than their heartbeat suggests.
        uint32 maxPriceAge = 3 hours;

        config.collaterals = new IDSCEngine.CollateralParams[](2);
        config.collaterals[0] = IDSCEngine.CollateralParams({
            token: address(new FaucetToken("Wrapped Ether", "WETH", WETH_DECIMALS)),
            priceFeed: 0x694AA1769357215DE4FAC081bf1f309aDC325306,
            maxPriceAge: maxPriceAge
        });
        config.collaterals[1] = IDSCEngine.CollateralParams({
            token: address(new FaucetToken("Wrapped BTC", "WBTC", WBTC_DECIMALS)),
            priceFeed: 0x1b44F3514812d835EB1BDB0acB33d3fA3351Ee43,
            maxPriceAge: maxPriceAge
        });
    }

    function _anvil() private returns (Config memory config) {
        config.collaterals = new IDSCEngine.CollateralParams[](2);
        config.collaterals[0] = IDSCEngine.CollateralParams({
            token: address(new MockERC20("Wrapped Ether", "WETH", WETH_DECIMALS)),
            priceFeed: address(new MockV3Aggregator(MOCK_FEED_DECIMALS, MOCK_ETH_USD_PRICE)),
            maxPriceAge: MOCK_MAX_PRICE_AGE
        });
        config.collaterals[1] = IDSCEngine.CollateralParams({
            token: address(new MockERC20("Wrapped BTC", "WBTC", WBTC_DECIMALS)),
            priceFeed: address(new MockV3Aggregator(MOCK_FEED_DECIMALS, MOCK_BTC_USD_PRICE)),
            maxPriceAge: MOCK_MAX_PRICE_AGE
        });
    }
}
