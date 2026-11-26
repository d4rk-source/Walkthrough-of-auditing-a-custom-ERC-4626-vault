// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {ILendingPool} from "../../src/interfaces/ILendingPool.sol";

/// @notice Index-based money market mock. Supplied balances grow linearly at a configurable APR.
///         Interest must be backed by real tokens: tests mint underlying to the pool to simulate
///         borrower repayments, and can call `simulateBorrow` to drain liquidity.
contract MockLendingPool is ILendingPool {
    using SafeERC20 for IERC20;
    using Math for uint256;

    uint256 internal constant RAY = 1e27;
    uint256 internal constant YEAR = 365 days;

    struct Reserve {
        uint256 index;
        uint256 lastUpdate;
        uint256 aprBps;
    }

    mapping(address => Reserve) internal _reserves;
    mapping(address => mapping(address => uint256)) public scaledBalanceOf;

    error InsufficientBalance();
    error InsufficientPoolLiquidity();

    function setApr(address asset, uint256 aprBps) external {
        _update(asset);
        _reserves[asset].aprBps = aprBps;
    }

    function currentIndex(address asset) public view returns (uint256) {
        Reserve memory r = _reserves[asset];
        if (r.index == 0) return RAY;
        uint256 elapsed = block.timestamp - r.lastUpdate;
        return r.index + r.index.mulDiv(r.aprBps * elapsed, 10_000 * YEAR);
    }

    function supply(address asset, uint256 amount, address onBehalfOf) external {
        uint256 index = _update(asset);
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        scaledBalanceOf[asset][onBehalfOf] += amount.mulDiv(RAY, index, Math.Rounding.Floor);
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        uint256 index = _update(asset);
        if (amount > IERC20(asset).balanceOf(address(this))) revert InsufficientPoolLiquidity();

        uint256 scaled = amount.mulDiv(RAY, index, Math.Rounding.Ceil);
        uint256 bal = scaledBalanceOf[asset][msg.sender];
        if (scaled > bal) revert InsufficientBalance();
        scaledBalanceOf[asset][msg.sender] = bal - scaled;

        IERC20(asset).safeTransfer(to, amount);
        return amount;
    }

    function balanceOf(address asset, address account) external view returns (uint256) {
        return scaledBalanceOf[asset][account].mulDiv(currentIndex(asset), RAY, Math.Rounding.Floor);
    }

    function availableLiquidity(address asset) external view returns (uint256) {
        return IERC20(asset).balanceOf(address(this));
    }

    /// @notice Test helper: a borrower takes `amount` of liquidity out of the pool.
    function simulateBorrow(address asset, uint256 amount, address to) external {
        IERC20(asset).safeTransfer(to, amount);
    }

    function _update(address asset) internal returns (uint256 index) {
        index = currentIndex(asset);
        _reserves[asset].index = index;
        _reserves[asset].lastUpdate = block.timestamp;
    }
}
