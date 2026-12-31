// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";

import {IDecentralizedStableCoin} from "./interfaces/IDecentralizedStableCoin.sol";

/// @title DecentralizedStableCoin (DSC)
/// @author Ervand Agadzhanyan
/// @notice USD-pegged ERC-20 whose supply is controlled entirely by the DSCEngine that deployed it.
/// @dev There is no owner and no way to change the minter: `ENGINE` is whoever ran the constructor.
/// The engine burns straight from the payer's balance, which is safe because it only ever burns from
/// `msg.sender` of its own calls. Holders therefore never have to approve the engine to repay debt.
contract DecentralizedStableCoin is ERC20Permit, IDecentralizedStableCoin {
    /// @inheritdoc IDecentralizedStableCoin
    address public immutable ENGINE;

    modifier onlyEngine() {
        _checkEngine();
        _;
    }

    constructor() ERC20("Decentralized Stablecoin", "DSC") ERC20Permit("Decentralized Stablecoin") {
        ENGINE = msg.sender;
    }

    /// @inheritdoc IDecentralizedStableCoin
    function mint(address to, uint256 amount) external onlyEngine {
        _mint(to, amount);
    }

    /// @inheritdoc IDecentralizedStableCoin
    function burn(address from, uint256 amount) external onlyEngine {
        _burn(from, amount);
    }

    function _checkEngine() private view {
        if (msg.sender != ENGINE) revert NotEngine(msg.sender);
    }
}
