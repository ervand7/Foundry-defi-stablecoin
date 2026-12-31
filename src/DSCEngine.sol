// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {DecentralizedStableCoin} from "./DecentralizedStableCoin.sol";
import {AggregatorV3Interface} from "./interfaces/AggregatorV3Interface.sol";
import {IDSCEngine} from "./interfaces/IDSCEngine.sol";
import {IDecentralizedStableCoin} from "./interfaces/IDecentralizedStableCoin.sol";
import {OracleLib} from "./libraries/OracleLib.sol";

/// @title DSCEngine
/// @author Ervand Agadzhanyan
/// @notice Mints DSC, a USD-pegged stablecoin, against over-collateralised deposits of a fixed set of
/// tokens (WETH and WBTC in the reference deployment), and lets anyone liquidate unhealthy positions.
/// @dev Deliberately minimal: no governance, no fees or interest, no upgradeability, no admin keys.
/// Everything is fixed at construction.
///
/// Every state-changing function follows the same three steps:
///   1. update the books,
///   2. check the health of whoever took on risk,
///   3. move tokens.
/// Tokens are only touched in step 3, so a transfer hook always finds the engine's books final.
contract DSCEngine is IDSCEngine, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;
    using Math for uint256;
    using OracleLib for AggregatorV3Interface;

    uint256 private constant WAD = 1e18;
    uint8 private constant MAX_DECIMALS = 18;

    /// @inheritdoc IDSCEngine
    uint256 public constant LIQUIDATION_THRESHOLD = 0.5e18;
    /// @inheritdoc IDSCEngine
    uint256 public constant LIQUIDATION_BONUS = 0.1e18;
    /// @inheritdoc IDSCEngine
    uint256 public constant MIN_HEALTH_FACTOR = 1e18;
    /// @inheritdoc IDSCEngine
    uint256 public constant SEQUENCER_GRACE_PERIOD = 1 hours;

    /// @inheritdoc IDSCEngine
    IDecentralizedStableCoin public immutable DSC;
    /// @inheritdoc IDSCEngine
    AggregatorV3Interface public immutable SEQUENCER_UPTIME_FEED;

    address[] private _collateralTokens;
    mapping(address token => CollateralConfig) private _collateralConfigs;
    mapping(address account => mapping(address token => uint256)) private _collateralBalances;
    mapping(address account => uint256) private _debts;

    /// @param collaterals Tokens accepted as collateral. The list cannot be changed afterwards.
    /// @param sequencerUptimeFeed Chainlink sequencer uptime feed on L2s, zero address elsewhere.
    constructor(CollateralParams[] memory collaterals, address sequencerUptimeFeed) {
        if (collaterals.length == 0) revert NoCollaterals();
        for (uint256 i; i < collaterals.length; ++i) {
            _listCollateral(collaterals[i]);
        }

        // Nothing can be corrected later, so an address that does not answer like a feed has to
        // fail the deployment.
        if (sequencerUptimeFeed != address(0)) AggregatorV3Interface(sequencerUptimeFeed).latestRoundData();
        SEQUENCER_UPTIME_FEED = AggregatorV3Interface(sequencerUptimeFeed);
        // The engine is the token's deployer and thereby its only minter, so there is no ownership
        // hand-over to get wrong.
        DSC = new DecentralizedStableCoin();
    }

    /* POSITION MANAGEMENT */

    /// @inheritdoc IDSCEngine
    function depositCollateral(address token, uint256 amount) external nonReentrant {
        _increaseCollateral(msg.sender, token, amount);

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
    }

    /// @inheritdoc IDSCEngine
    function depositCollateralAndMintDsc(address token, uint256 collateralAmount, uint256 dscAmount)
        external
        nonReentrant
    {
        _increaseCollateral(msg.sender, token, collateralAmount);
        _increaseDebt(msg.sender, dscAmount);
        _requireHealthy(msg.sender);

        IERC20(token).safeTransferFrom(msg.sender, address(this), collateralAmount);
        DSC.mint(msg.sender, dscAmount);
    }

    /// @inheritdoc IDSCEngine
    function mintDsc(uint256 amount) external nonReentrant {
        _increaseDebt(msg.sender, amount);
        _requireHealthy(msg.sender);

        DSC.mint(msg.sender, amount);
    }

    /// @inheritdoc IDSCEngine
    function burnDsc(uint256 amount) external nonReentrant returns (uint256 burned) {
        burned = _decreaseDebt(msg.sender, amount);

        DSC.burn(msg.sender, burned);
    }

    /// @inheritdoc IDSCEngine
    function redeemCollateral(address token, uint256 amount) external nonReentrant {
        _decreaseCollateral(msg.sender, token, amount);
        _requireHealthy(msg.sender);

        IERC20(token).safeTransfer(msg.sender, amount);
    }

    /// @inheritdoc IDSCEngine
    function redeemCollateralForDsc(address token, uint256 collateralAmount, uint256 dscAmount)
        external
        nonReentrant
        returns (uint256 burned)
    {
        burned = _decreaseDebt(msg.sender, dscAmount);
        _decreaseCollateral(msg.sender, token, collateralAmount);
        _requireHealthy(msg.sender);

        DSC.burn(msg.sender, burned);
        IERC20(token).safeTransfer(msg.sender, collateralAmount);
    }

    /* LIQUIDATION */

    /// @inheritdoc IDSCEngine
    function liquidate(address account, address token, uint256 debtToCover, uint256 maxDscPerToken)
        external
        nonReentrant
        returns (uint256 debtCovered, uint256 collateralSeized)
    {
        uint256 healthBefore = _healthFactorOf(account);
        if (healthBefore >= MIN_HEALTH_FACTOR) revert PositionHealthy(healthBefore);

        uint256 debt = _debts[account];
        uint256 balance = _collateralBalances[account][token];
        (uint256 price, uint256 unit) = _quote(token);

        // Capping at the outstanding debt lets a liquidator ask for "everything", and a repayment
        // that lands first shrinks the fill instead of reverting it.
        debtCovered = Math.min(debtToCover, debt);
        if (debtCovered == 0 || maxDscPerToken == 0) revert ZeroAmount();

        // The bonus can only come out of what the account holds in this token. When that is not
        // enough the liquidator gets all of it and a smaller bonus, instead of the call reverting
        // and the position being stuck until it turns into bad debt.
        uint256 owed = debtCovered.mulDiv(WAD + LIQUIDATION_BONUS, WAD).mulDiv(unit, price);
        collateralSeized = Math.min(owed, balance);

        // Neither side of the fill is known in advance, so the caller is protected by a limit on
        // the price it pays rather than by a minimum amount.
        uint256 minimumAtLimit = debtCovered.mulDiv(unit, maxDscPerToken);
        if (collateralSeized < minimumAtLimit) revert PriceLimitExceeded(collateralSeized, minimumAtLimit);

        _debts[account] = debt - debtCovered;
        _collateralBalances[account][token] = balance - collateralSeized;

        // Paying the full bonus out of a position under 110% leaves it worse off than before.
        // Rejecting such fills keeps a thin position from being bled piece by piece.
        if (_healthFactorOf(account) <= healthBefore) revert HealthFactorNotImproved();

        emit Liquidated(account, msg.sender, token, debtCovered, collateralSeized);

        DSC.burn(msg.sender, debtCovered);
        IERC20(token).safeTransfer(msg.sender, collateralSeized);
    }

    /* VIEWS */

    /// @inheritdoc IDSCEngine
    function collateralTokens() external view returns (address[] memory) {
        return _collateralTokens;
    }

    /// @inheritdoc IDSCEngine
    function collateralConfig(address token) external view returns (CollateralConfig memory) {
        return _collateralConfigs[token];
    }

    /// @inheritdoc IDSCEngine
    function collateralBalanceOf(address account, address token) external view returns (uint256) {
        return _collateralBalances[account][token];
    }

    /// @inheritdoc IDSCEngine
    function debtOf(address account) external view returns (uint256) {
        return _debts[account];
    }

    /// @inheritdoc IDSCEngine
    function collateralValueOf(address account) external view returns (uint256) {
        return _collateralValueOf(account);
    }

    /// @inheritdoc IDSCEngine
    function healthFactorOf(address account) external view returns (uint256) {
        return _healthFactorOf(account);
    }

    /// @inheritdoc IDSCEngine
    function usdValue(address token, uint256 amount) external view returns (uint256) {
        return _usdValue(token, amount);
    }

    /// @inheritdoc IDSCEngine
    function tokenAmountFromUsd(address token, uint256 usdAmount) external view returns (uint256) {
        return _tokenAmountFromUsd(token, usdAmount);
    }

    /// @inheritdoc IDSCEngine
    function calculateHealthFactor(uint256 debt, uint256 collateralValue) external pure returns (uint256) {
        return _healthFactor(debt, collateralValue);
    }

    /* ACCOUNTING */

    function _listCollateral(CollateralParams memory params) private {
        if (params.token == address(0) || params.priceFeed == address(0)) revert ZeroAddress();
        if (params.maxPriceAge == 0) revert ZeroMaxPriceAge();
        if (_collateralConfigs[params.token].priceFeed != address(0)) revert CollateralAlreadyListed(params.token);

        // Read decimals from the source instead of assuming 18 and 8: WBTC has 8, and not every
        // USD feed is 8-decimal.
        uint8 tokenDecimals = IERC20Metadata(params.token).decimals();
        uint8 feedDecimals = AggregatorV3Interface(params.priceFeed).decimals();
        if (tokenDecimals > MAX_DECIMALS) revert UnsupportedDecimals(params.token, tokenDecimals);
        if (feedDecimals > MAX_DECIMALS) revert UnsupportedDecimals(params.priceFeed, feedDecimals);

        // One read through the path every later valuation takes. A token and a feed passed in the
        // wrong order, or a feed that is already dead, stops the deployment here instead of
        // producing an engine that can never price this collateral.
        AggregatorV3Interface(params.priceFeed).latestPrice(params.maxPriceAge);

        _collateralConfigs[params.token] = CollateralConfig({
            priceFeed: params.priceFeed,
            maxPriceAge: params.maxPriceAge,
            tokenDecimals: tokenDecimals,
            feedDecimals: feedDecimals
        });
        _collateralTokens.push(params.token);

        emit CollateralListed(params.token, params.priceFeed, params.maxPriceAge);
    }

    function _increaseCollateral(address account, address token, uint256 amount) private {
        if (amount == 0) revert ZeroAmount();
        if (_collateralConfigs[token].priceFeed == address(0)) revert CollateralNotListed(token);

        uint256 balance = _collateralBalances[account][token];
        // Adding collateral needs no price, with one exception. A position is valued through the
        // feeds of everything it holds, so an indebted account that starts holding a token which
        // cannot be priced becomes impossible to value, and with that impossible to liquidate.
        // One wei would do. Topping up a balance that already exists changes nothing in that respect.
        if (balance == 0 && _debts[account] != 0) _quote(token);

        _collateralBalances[account][token] = balance + amount;

        emit CollateralDeposited(account, token, amount);
    }

    function _decreaseCollateral(address account, address token, uint256 amount) private {
        if (amount == 0) revert ZeroAmount();

        uint256 balance = _collateralBalances[account][token];
        if (amount > balance) revert InsufficientCollateral(balance, amount);
        unchecked {
            _collateralBalances[account][token] = balance - amount;
        }

        emit CollateralRedeemed(account, token, amount);
    }

    function _increaseDebt(address account, uint256 amount) private {
        if (amount == 0) revert ZeroAmount();

        _debts[account] += amount;

        emit DscMinted(account, amount);
    }

    /// @dev Caps `amount` at the outstanding debt. A liquidation can shrink the debt between the
    /// moment a repayment is signed and the moment it lands; the repayment then covers what is left.
    function _decreaseDebt(address account, uint256 amount) private returns (uint256 repaid) {
        if (amount == 0) revert ZeroAmount();

        uint256 debt = _debts[account];
        if (debt == 0) revert NoDebt();
        repaid = Math.min(amount, debt);
        unchecked {
            _debts[account] = debt - repaid;
        }

        emit DscBurned(account, repaid);
    }

    /* HEALTH */

    function _requireHealthy(address account) private view {
        uint256 healthFactor = _healthFactorOf(account);
        if (healthFactor < MIN_HEALTH_FACTOR) revert HealthFactorTooLow(healthFactor);
    }

    function _healthFactorOf(address account) private view returns (uint256) {
        uint256 debt = _debts[account];
        // Checked before any price is read: an account without debt has nothing at risk, and must
        // be able to get its collateral out even if every feed is down.
        if (debt == 0) return type(uint256).max;

        return _healthFactor(debt, _collateralValueOf(account));
    }

    function _collateralValueOf(address account) private view returns (uint256 value) {
        uint256 length = _collateralTokens.length;
        for (uint256 i; i < length; ++i) {
            address token = _collateralTokens[i];
            uint256 balance = _collateralBalances[account][token];
            // Empty balances are skipped so that a position only depends on the feeds of the
            // collateral it actually holds.
            if (balance != 0) value += _usdValue(token, balance);
        }
    }

    function _healthFactor(uint256 debt, uint256 collateralValue) private pure returns (uint256) {
        if (debt == 0) return type(uint256).max;

        return collateralValue.mulDiv(LIQUIDATION_THRESHOLD, debt);
    }

    /* PRICING */

    // Both conversions round down. That undervalues collateral when it backs a mint and trims the
    // payout when it is seized, i.e. rounding never works against the system.

    function _usdValue(address token, uint256 amount) private view returns (uint256) {
        (uint256 price, uint256 unit) = _quote(token);
        return amount.mulDiv(price, unit);
    }

    function _tokenAmountFromUsd(address token, uint256 usdAmount) private view returns (uint256) {
        (uint256 price, uint256 unit) = _quote(token);
        return usdAmount.mulDiv(unit, price);
    }

    /// @return price USD price of one whole token, as a WAD.
    /// @return unit One whole token in the token's own decimals.
    function _quote(address token) private view returns (uint256 price, uint256 unit) {
        CollateralConfig memory config = _collateralConfigs[token];
        if (config.priceFeed == address(0)) revert CollateralNotListed(token);

        if (address(SEQUENCER_UPTIME_FEED) != address(0)) {
            SEQUENCER_UPTIME_FEED.requireSequencerUp(SEQUENCER_GRACE_PERIOD);
        }

        uint256 answer = AggregatorV3Interface(config.priceFeed).latestPrice(config.maxPriceAge);
        price = answer * 10 ** (MAX_DECIMALS - config.feedDecimals);
        unit = 10 ** config.tokenDecimals;
    }
}
