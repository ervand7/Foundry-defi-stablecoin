// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AggregatorV3Interface} from "./AggregatorV3Interface.sol";
import {IDecentralizedStableCoin} from "./IDecentralizedStableCoin.sol";

/// @notice External surface of the DSC engine.
/// @dev Units used throughout:
/// - DSC amounts and USD values are 18-decimal fixed point (WAD), and 1 DSC is accounted as 1 USD.
/// - Collateral amounts are in the token's own decimals.
/// - Ratios (health factor, threshold, bonus) are WAD, so 1e18 is 100%.
///
/// Anything that needs a price can also revert with the errors declared in {OracleLib}.
interface IDSCEngine {
    /// @notice Listing parameters for one collateral, passed to the constructor.
    /// @param token ERC-20 with at most 18 decimals. Fee-on-transfer and rebasing tokens are not supported.
    /// @param priceFeed Chainlink `token / USD` feed with at most 18 decimals. It has to return a
    /// usable price at deployment, otherwise the constructor reverts.
    /// @param maxPriceAge Seconds after which an answer is treated as stale. Use the feed's heartbeat
    /// plus some slack.
    struct CollateralParams {
        address token;
        address priceFeed;
        uint32 maxPriceAge;
    }

    /// @notice What the engine stores per collateral. Decimals are read once, at listing.
    struct CollateralConfig {
        address priceFeed;
        uint32 maxPriceAge;
        uint8 tokenDecimals;
        uint8 feedDecimals;
    }

    event CollateralListed(address indexed token, address indexed priceFeed, uint32 maxPriceAge);
    event CollateralDeposited(address indexed account, address indexed token, uint256 amount);
    event CollateralRedeemed(address indexed account, address indexed token, uint256 amount);
    event DscMinted(address indexed account, uint256 amount);
    event DscBurned(address indexed account, uint256 amount);
    event Liquidated(
        address indexed account,
        address indexed liquidator,
        address indexed token,
        uint256 debtCovered,
        uint256 collateralSeized
    );

    error ZeroAmount();
    error ZeroAddress();
    error ZeroMaxPriceAge();
    error NoCollaterals();
    error NoDebt();
    error UnsupportedDecimals(address target, uint8 decimals);
    error CollateralAlreadyListed(address token);
    error CollateralNotListed(address token);
    error InsufficientCollateral(uint256 balance, uint256 requested);
    error HealthFactorTooLow(uint256 healthFactor);
    error PositionHealthy(uint256 healthFactor);
    error HealthFactorNotImproved();
    error PriceLimitExceeded(uint256 seized, uint256 minimumAtLimit);

    /// @notice Deposits `amount` of `token` as collateral for the caller.
    /// @dev Adding to a balance never reads a price, so topping up keeps working while a feed is
    /// stale. The one exception is an account with debt starting to hold a token it had none of:
    /// that token has to be priceable at that moment.
    function depositCollateral(address token, uint256 amount) external;

    /// @notice Deposits collateral and mints DSC against it in one call.
    function depositCollateralAndMintDsc(address token, uint256 collateralAmount, uint256 dscAmount) external;

    /// @notice Mints `amount` DSC to the caller. Reverts if that leaves the caller's health factor below 1.
    function mintDsc(uint256 amount) external;

    /// @notice Burns the caller's DSC to repay their debt. No allowance needed.
    /// @dev `amount` is capped at the outstanding debt, so `type(uint256).max` repays everything.
    /// Reverts with {NoDebt} if there is nothing left to repay. Never reads a price: repaying is
    /// always allowed, even for a position that stays unhealthy.
    /// @return burned DSC actually burned.
    function burnDsc(uint256 amount) external returns (uint256 burned);

    /// @notice Withdraws `amount` of `token`. Reverts if that leaves the caller's health factor below 1.
    /// @dev Accounts without debt are not priced at all and can withdraw during an oracle outage.
    function redeemCollateral(address token, uint256 amount) external;

    /// @notice Repays debt and withdraws collateral in one call; health is checked once, at the end.
    /// @return burned DSC actually burned, see {burnDsc}.
    function redeemCollateralForDsc(address token, uint256 collateralAmount, uint256 dscAmount)
        external
        returns (uint256 burned);

    /// @notice Repays debt of an unhealthy `account` with the caller's DSC and takes its `token`
    /// collateral in return, worth the repaid amount plus {LIQUIDATION_BONUS}.
    /// @dev - `debtToCover` is capped at the account's debt.
    /// - The seized amount is capped at what the account holds in `token`. Whenever that is less
    ///   than the repaid value plus the bonus, the caller gets all of it and a smaller bonus,
    ///   possibly a negative one.
    /// - Because both sides of the fill can shrink, the caller's protection is a price limit:
    ///   the call reverts if it would burn more than `maxDscPerToken` per whole token received.
    /// - The account's health factor has to strictly improve, otherwise the call reverts.
    /// @param account Position to liquidate. Its health factor must be below {MIN_HEALTH_FACTOR}.
    /// @param token Collateral to seize.
    /// @param debtToCover DSC the caller is willing to burn.
    /// @param maxDscPerToken Most DSC (WAD) the caller pays per whole `token`, enforced to within
    /// one unit of `token`. `type(uint256).max` accepts any fill, including an empty one.
    /// @return debtCovered DSC burned from the caller.
    /// @return collateralSeized Amount of `token` sent to the caller.
    function liquidate(address account, address token, uint256 debtToCover, uint256 maxDscPerToken)
        external
        returns (uint256 debtCovered, uint256 collateralSeized);

    /// @notice Share of the collateral value that counts towards covering debt. 0.5e18 means a
    /// position has to stay at least 200% collateralised.
    function LIQUIDATION_THRESHOLD() external view returns (uint256);

    /// @notice Extra collateral a liquidator receives, as a share of the debt it repays.
    function LIQUIDATION_BONUS() external view returns (uint256);

    /// @notice Health factor below which a position can be liquidated.
    function MIN_HEALTH_FACTOR() external view returns (uint256);

    /// @notice How long the L2 sequencer must have been back up before prices are trusted again.
    function SEQUENCER_GRACE_PERIOD() external view returns (uint256);

    /// @notice The stablecoin, deployed by the engine's constructor.
    function DSC() external view returns (IDecentralizedStableCoin);

    /// @notice Chainlink L2 sequencer uptime feed, or the zero address on chains without a sequencer.
    function SEQUENCER_UPTIME_FEED() external view returns (AggregatorV3Interface);

    function collateralTokens() external view returns (address[] memory);

    function collateralConfig(address token) external view returns (CollateralConfig memory);

    function collateralBalanceOf(address account, address token) external view returns (uint256);

    /// @notice DSC minted by `account` and not yet repaid.
    function debtOf(address account) external view returns (uint256);

    /// @notice USD value of the collateral currently recorded for `account`. Reverts if any token
    /// the account holds cannot be priced.
    function collateralValueOf(address account) external view returns (uint256);

    /// @notice `collateralValue * LIQUIDATION_THRESHOLD / debt`, or `type(uint256).max` without debt.
    function healthFactorOf(address account) external view returns (uint256);

    /// @notice USD value of `amount` of `token`, rounded down.
    function usdValue(address token, uint256 amount) external view returns (uint256);

    /// @notice Amount of `token` worth `usdAmount`, rounded down.
    function tokenAmountFromUsd(address token, uint256 usdAmount) external view returns (uint256);

    /// @notice Health factor of a hypothetical position, for off-chain what-if maths.
    function calculateHealthFactor(uint256 debt, uint256 collateralValue) external pure returns (uint256);
}
