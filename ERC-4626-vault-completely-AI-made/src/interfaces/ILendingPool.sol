// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ILendingPool
/// @notice Interface of the (hypothetical) money market Tidewater's lending strategy supplies to.
/// @dev Modeled after common index-based lending markets: supplied balances grow over time as the
///      reserve's liquidity index increases.
interface ILendingPool {
    /// @notice Supplies `amount` of `asset` from msg.sender, crediting `onBehalfOf`.
    function supply(address asset, uint256 amount, address onBehalfOf) external;

    /// @notice Withdraws `amount` of `asset` from msg.sender's position and sends it to `to`.
    /// @return withdrawn The amount actually withdrawn.
    function withdraw(address asset, uint256 amount, address to) external returns (uint256 withdrawn);

    /// @notice Current supplied balance of `account` in `asset`, including accrued interest (rounded down).
    function balanceOf(address asset, address account) external view returns (uint256);

    /// @notice Unborrowed `asset` liquidity currently held by the pool.
    function availableLiquidity(address asset) external view returns (uint256);
}
