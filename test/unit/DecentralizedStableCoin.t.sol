// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Test} from "forge-std/Test.sol";

import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {IDecentralizedStableCoin} from "../../src/interfaces/IDecentralizedStableCoin.sol";

/// @dev The test contract deploys the token and therefore plays the engine.
contract DecentralizedStableCoinTest is Test {
    bytes32 internal constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    DecentralizedStableCoin internal dsc;

    address internal alice = makeAddr("alice");
    address internal mallory = makeAddr("mallory");

    function setUp() public {
        dsc = new DecentralizedStableCoin();
    }

    function test_Metadata() public view {
        assertEq(dsc.name(), "Decentralized Stablecoin");
        assertEq(dsc.symbol(), "DSC");
        assertEq(dsc.decimals(), 18);
    }

    function test_DeployerIsTheEngine() public view {
        assertEq(dsc.ENGINE(), address(this));
    }

    function test_EngineMints() public {
        dsc.mint(alice, 100e18);

        assertEq(dsc.balanceOf(alice), 100e18);
        assertEq(dsc.totalSupply(), 100e18);
    }

    function test_EngineBurnsWithoutAllowance() public {
        dsc.mint(alice, 100e18);

        dsc.burn(alice, 30e18);

        assertEq(dsc.balanceOf(alice), 70e18);
        assertEq(dsc.totalSupply(), 70e18);
    }

    function test_RevertWhen_StrangerMints() public {
        vm.expectRevert(abi.encodeWithSelector(IDecentralizedStableCoin.NotEngine.selector, mallory));
        vm.prank(mallory);
        dsc.mint(mallory, 1);
    }

    function test_RevertWhen_StrangerBurnsFromSomeoneElse() public {
        dsc.mint(alice, 100e18);

        vm.expectRevert(abi.encodeWithSelector(IDecentralizedStableCoin.NotEngine.selector, mallory));
        vm.prank(mallory);
        dsc.burn(alice, 100e18);
    }

    /// Supply only moves together with debt in the engine, so not even holders burn directly.
    function test_RevertWhen_HolderBurnsOwnTokens() public {
        dsc.mint(alice, 100e18);

        vm.expectRevert(abi.encodeWithSelector(IDecentralizedStableCoin.NotEngine.selector, alice));
        vm.prank(alice);
        dsc.burn(alice, 100e18);
    }

    /// ERC20Burnable's `burn(uint256)` and `burnFrom` bypass any access control put on a custom
    /// burn. The token does not inherit it, and this pins that down.
    function test_HasNoPermissionlessBurn() public {
        dsc.mint(alice, 100e18);

        vm.startPrank(alice);
        dsc.approve(mallory, 100e18);
        (bool burned,) = address(dsc).call(abi.encodeWithSignature("burn(uint256)", 100e18));
        vm.stopPrank();
        assertFalse(burned);

        vm.prank(mallory);
        (bool burnedFrom,) = address(dsc).call(abi.encodeWithSignature("burnFrom(address,uint256)", alice, 100e18));
        assertFalse(burnedFrom);

        assertEq(dsc.totalSupply(), 100e18);
    }

    function test_RevertWhen_BurnExceedsBalance() public {
        dsc.mint(alice, 100e18);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, alice, 100e18, 100e18 + 1)
        );
        dsc.burn(alice, 100e18 + 1);
    }

    function test_RevertWhen_MintingToZeroAddress() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)));
        dsc.mint(address(0), 1);
    }

    function test_PermitSetsAllowanceFromASignature() public {
        (address owner, uint256 ownerKey) = makeAddrAndKey("owner");
        uint256 deadline = block.timestamp + 1 hours;
        dsc.mint(owner, 100e18);

        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, mallory, 40e18, dsc.nonces(owner), deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", dsc.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, digest);

        dsc.permit(owner, mallory, 40e18, deadline, v, r, s);

        assertEq(dsc.allowance(owner, mallory), 40e18);
        assertEq(dsc.nonces(owner), 1);
    }
}
