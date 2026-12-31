// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Testnet stand-in for a collateral token: anyone can mint it.
/// @dev Mints are capped per call. With an uncapped faucet a single transaction can push the
/// total supply to the uint256 limit, after which every later mint overflows and the faucet is
/// dead for everybody else.
contract FaucetToken is ERC20 {
    error MintTooLarge(uint256 amount, uint256 max);

    uint256 public constant MAX_MINT_IN_TOKENS = 1000;

    uint8 private immutable DECIMALS;

    constructor(string memory name, string memory symbol, uint8 decimals_) ERC20(name, symbol) {
        DECIMALS = decimals_;
    }

    function mint(address to, uint256 amount) external {
        uint256 max = MAX_MINT_IN_TOKENS * 10 ** DECIMALS;
        if (amount > max) revert MintTooLarge(amount, max);
        _mint(to, amount);
    }

    function decimals() public view override returns (uint8) {
        return DECIMALS;
    }
}
