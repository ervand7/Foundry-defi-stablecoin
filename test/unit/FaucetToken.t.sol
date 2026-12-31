// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";

import {FaucetToken} from "../../script/FaucetToken.sol";

contract FaucetTokenTest is Test {
    FaucetToken internal wbtc;

    function setUp() public {
        wbtc = new FaucetToken("Wrapped BTC", "WBTC", 8);
    }

    function test_AnyoneCanMintUpToTheCap() public {
        address anyone = makeAddr("anyone");

        vm.prank(anyone);
        wbtc.mint(anyone, 1000e8);

        assertEq(wbtc.balanceOf(anyone), 1000e8);
        assertEq(wbtc.decimals(), 8);
    }

    /// Without a cap, one call minting the supply up to the uint256 limit makes every later mint
    /// overflow, and a public testnet deployment is over.
    function test_RevertWhen_MintExceedsTheCap() public {
        vm.expectRevert(abi.encodeWithSelector(FaucetToken.MintTooLarge.selector, 1000e8 + 1, 1000e8));
        wbtc.mint(address(this), 1000e8 + 1);
    }
}
