// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IStrategy
/// @notice Minimal interface a Tidewater strategy must implement to be plugged into a TidewaterVault.
/// @dev A strategy manages assets on behalf of exactly one vault. All state-changing functions are
///      restricted to that vault.
interface IStrategy {
    /// @notice The underlying token managed by the strategy. MUST equal the vault's asset.
    function asset() external view returns (address);

    /// @notice The vault this strategy reports to.
    function vault() external view returns (address);

    /// @notice Total underlying currently controlled by the strategy, including accrued yield.
    /// @dev MUST NOT revert. MUST round down.
    function totalAssets() external view returns (uint256);

    /// @notice Underlying that can be withdrawn from the strategy right now.
    /// @dev MUST NOT revert. MUST round down (underestimate if necessary).
    function maxWithdraw() external view returns (uint256);

    /// @notice Pulls `assets` from the vault (which must have approved them) and puts them to work.
    function deposit(uint256 assets) external;

    /// @notice Withdraws exactly `assets` underlying and sends them to `receiver`.
    /// @dev MUST revert if exactly `assets` cannot be delivered.
    function withdraw(uint256 assets, address receiver) external;
}
