// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {MockERC20} from "./MockERC20.sol";

/// @dev Token with a transfer hook, in the spirit of ERC-777: once armed, every balance update
/// first calls `target` with `data`, and bubbles up whatever that call reverts with.
contract ReentrantERC20 is MockERC20 {
    address private _target;
    bytes private _data;

    constructor() MockERC20("Reentrant", "REENT", 18) {}

    function arm(address target, bytes calldata data) external {
        _target = target;
        _data = data;
    }

    function _update(address from, address to, uint256 amount) internal override {
        address target = _target;
        if (target != address(0)) {
            // Disarm first so the hook fires once.
            delete _target;
            (bool ok, bytes memory returndata) = target.call(_data);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(returndata, 0x20), mload(returndata))
                }
            }
        }
        super._update(from, to, amount);
    }
}
