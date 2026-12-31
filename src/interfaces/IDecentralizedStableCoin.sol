// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IDecentralizedStableCoin is IERC20 {
    error NotEngine(address caller);

    /// @notice The only address allowed to mint and burn. Fixed at deployment.
    function ENGINE() external view returns (address);

    /// @notice Mints `amount` to `to`. Engine only.
    function mint(address to, uint256 amount) external;

    /// @notice Burns `amount` from `from` without spending an allowance. Engine only.
    function burn(address from, uint256 amount) external;
}
