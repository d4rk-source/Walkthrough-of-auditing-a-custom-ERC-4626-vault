// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IStrategy} from "../interfaces/IStrategy.sol";
import {ILendingPool} from "../interfaces/ILendingPool.sol";

/// @title LendingPoolStrategy
/// @notice Tidewater strategy that supplies the vault's idle assets to a lending pool to earn interest.
contract LendingPoolStrategy is IStrategy {
    using SafeERC20 for IERC20;

    /// @inheritdoc IStrategy
    address public immutable asset;
    /// @inheritdoc IStrategy
    address public immutable vault;
    /// @notice The lending pool assets are supplied to.
    ILendingPool public immutable pool;

    error OnlyVault();
    error ZeroAddress();
    error WithdrawShortfall(uint256 requested, uint256 received);

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    constructor(address asset_, address vault_, ILendingPool pool_) {
        if (asset_ == address(0) || vault_ == address(0) || address(pool_) == address(0)) revert ZeroAddress();
        asset = asset_;
        vault = vault_;
        pool = pool_;
    }

    /// @inheritdoc IStrategy
    function totalAssets() public view returns (uint256) {
        return pool.balanceOf(asset, address(this));
    }

    /// @inheritdoc IStrategy
    function maxWithdraw() external view returns (uint256) {
        return Math.min(totalAssets(), pool.availableLiquidity(asset));
    }

    /// @inheritdoc IStrategy
    function deposit(uint256 assets) external onlyVault {
        IERC20(asset).safeTransferFrom(vault, address(this), assets);
        IERC20(asset).forceApprove(address(pool), assets);
        pool.supply(asset, assets, address(this));
    }

    /// @inheritdoc IStrategy
    function withdraw(uint256 assets, address receiver) external onlyVault {
        uint256 received = pool.withdraw(asset, assets, receiver);
        if (received != assets) revert WithdrawShortfall(assets, received);
    }
}
