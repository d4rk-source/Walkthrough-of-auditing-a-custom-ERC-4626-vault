// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TidewaterVault} from "../src/TidewaterVault.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// Strategy whose totalAssets()/maxWithdraw() can be switched to revert.
contract BrokenStrategy is IStrategy {
    address public asset;
    address public vault;
    bool public broken;

    constructor(address a, address v) {
        asset = a;
        vault = v;
    }

    function breakIt() external {
        broken = true;
    }

    function totalAssets() external view returns (uint256) {
        require(!broken, "strategy down");
        return 0;
    }

    function maxWithdraw() external view returns (uint256) {
        require(!broken, "strategy down");
        return 0;
    }

    function deposit(uint256) external {}
    function withdraw(uint256, address) external {}
}

/// Strategy where only maxWithdraw() reverts (the call README line 50 refers to).
contract HalfBrokenStrategy is IStrategy {
    address public asset;
    address public vault;

    constructor(address a, address v) {
        asset = a;
        vault = v;
    }

    function totalAssets() external pure returns (uint256) {
        return 0;
    }

    function maxWithdraw() external pure returns (uint256) {
        revert("maxWithdraw down");
    }

    function deposit(uint256) external {}
    function withdraw(uint256, address) external {}
}

contract DocumentationMismatchTest is Test {
    address owner = makeAddr("owner");
    address treasury = makeAddr("treasury");
    address alice = makeAddr("alice");

    function _usdcVault(uint256 cap) internal returns (MockERC20 usdc, TidewaterVault v) {
        usdc = new MockERC20("USDC", "USDC", 6);
        v = new TidewaterVault(IERC20(address(usdc)), "v", "v", owner, treasury, 1_000, cap);
    }

    function _deposit(MockERC20 t, TidewaterVault v, uint256 amount) internal {
        t.mint(alice, amount);
        vm.startPrank(alice);
        t.approve(address(v), type(uint256).max);
        v.deposit(amount, alice);
        vm.stopPrank();
    }

    /*////////////////////////////// DM-01 //////////////////////////////*/

    function test_maxFunctions_revertWhenStrategyTotalAssetsReverts() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max);
        BrokenStrategy s = new BrokenStrategy(address(usdc), address(v));
        vm.prank(owner);
        v.setStrategy(s);
        _deposit(usdc, v, 1e6);

        s.breakIt();

        vm.expectRevert(bytes("strategy down"));
        v.maxWithdraw(alice);
        vm.expectRevert(bytes("strategy down"));
        v.maxRedeem(alice);
        vm.expectRevert(bytes("strategy down"));
        v.maxDeposit(alice);
        vm.expectRevert(bytes("strategy down"));
        v.maxMint(alice);
    }

    /// Control: pause short-circuits to 0 before the strategy is touched.
    function test_maxFunctions_returnZeroWhenPausedEvenIfStrategyBroken() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max);
        BrokenStrategy s = new BrokenStrategy(address(usdc), address(v));
        vm.prank(owner);
        v.setStrategy(s);
        s.breakIt();
        vm.prank(owner);
        v.pause();

        assertEq(v.maxWithdraw(alice), 0);
        assertEq(v.maxRedeem(alice), 0);
        assertEq(v.maxDeposit(alice), 0);
        assertEq(v.maxMint(alice), 0);
    }

    /// Control: the try/catch around strategy.maxWithdraw() works as documented.
    function test_maxWithdraw_survivesWhenOnlyStrategyMaxWithdrawReverts() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max);
        HalfBrokenStrategy s = new HalfBrokenStrategy(address(usdc), address(v));
        vm.prank(owner);
        v.setStrategy(s);
        _deposit(usdc, v, 1e6);

        assertEq(v.maxWithdraw(alice), 1e6); // idle only, no revert
    }

    /*////////////////////////////// DM-02 //////////////////////////////*/

    function test_shareDecimals_assetWith24Decimals() public {
        MockERC20 t = new MockERC20("T", "T", 24);
        TidewaterVault v =
            new TidewaterVault(IERC20(address(t)), "v", "v", owner, treasury, 1_000, type(uint256).max);
        emit log_named_uint("share decimals", v.decimals());
        assertEq(v.decimals(), 24); // README: "Shares always have 18 decimals"
    }

    /*////////////////////////////// DM-03 //////////////////////////////*/

    function test_maxMint_overflowsWithHugeFiniteCap() public {
        (, TidewaterVault v) = _usdcVault(type(uint256).max - 1);
        v.maxDeposit(alice); // fine
        vm.expectRevert(); // Math.mulDiv overflow
        v.maxMint(alice);
    }

    function test_maxMint_overflowThreshold() public {
        uint256 cap = type(uint256).max / 1e12;
        (, TidewaterVault v) = _usdcVault(cap);
        v.maxMint(alice); // largest safe cap
        vm.prank(owner);
        v.setDepositCap(cap + 1);
        vm.expectRevert();
        v.maxMint(alice);
        emit log_named_uint("first overflowing cap", cap + 1);
    }

    function test_mintAction_revertsWithHugeFiniteCap_depositWorks() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max - 1);
        _deposit(usdc, v, 1e6); // deposit works
        usdc.mint(alice, 1e6);
        vm.prank(alice);
        vm.expectRevert(); // overflow inside _maxMint
        v.mint(1, alice);
    }

    /// Control: 18-decimal assets (offset 0) are not affected.
    function test_maxMint_noOverflowFor18Decimals() public {
        MockERC20 t = new MockERC20("T", "T", 18);
        TidewaterVault v =
            new TidewaterVault(IERC20(address(t)), "v", "v", owner, treasury, 1_000, type(uint256).max - 1);
        assertEq(v.maxMint(alice), type(uint256).max - 1);
    }
}
