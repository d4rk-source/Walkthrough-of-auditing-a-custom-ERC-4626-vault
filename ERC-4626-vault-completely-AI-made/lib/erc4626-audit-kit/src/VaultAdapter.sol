// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

/// @title VaultAdapter
/// @notice The only part of the kit that knows how to set up the vault under test.
///         Inherit a suite (e.g. ERC4626ComplianceSuite), implement `deployVault()`,
///         and override any hook whose generic default does not fit the target.
abstract contract VaultAdapter is Test {
    IERC4626 internal vault;
    IERC20 internal asset;
    uint8 internal assetDecimals;

    // Actors. `alice` is the primary user, `bob` a receiver, `carol` a second receiver,
    // `spender` a third party operating on someone else's shares, `seeder` pre-funds the vault.
    address internal alice;
    address internal bob;
    address internal carol;
    address internal spender;
    address internal seeder;

    /// @dev Assets the seeder put into the vault in setUp (an inflow for value conservation, E02).
    uint256 internal seededAssets;

    // ------------------------------------------------------------------
    // Required
    // ------------------------------------------------------------------

    /// @notice Deploy (or fork-select) the vault and return its address.
    ///         May be called more than once (security checks redeploy a fresh vault),
    ///         so it must not depend on state left over from a previous call.
    function deployVault() internal virtual returns (address);

    // ------------------------------------------------------------------
    // Optional hooks — generic defaults
    // ------------------------------------------------------------------

    /// @notice Give `user` an extra `amount` of the underlying asset.
    /// @dev Default uses forge-std `deal`, which works for most plain ERC20s.
    ///      Override for rebasing / non-standard storage tokens (e.g. stETH).
    function fundUser(address user, uint256 amount) internal virtual {
        deal(address(asset), user, asset.balanceOf(user) + amount);
    }

    /// @notice Make the vault's share price go up by roughly `amount` assets.
    /// @dev Default donates assets straight to the vault. Vaults that track assets
    ///      internally ignore donations; override to call the real harvest/report path.
    function simulateYield(uint256 amount) internal virtual {
        address donor = makeAddr("yieldDonor");
        fundUser(donor, amount);
        vm.prank(donor);
        _safeTransfer(address(asset), address(vault), amount);
    }

    /// @notice Make the vault lose roughly `amount` assets (strategy loss, slashing, bad debt).
    /// @dev Disabled by default: there is no generic way to make a vault lose money without risking
    ///      an inconsistent state (and false positives). Override and return true to enable the
    ///      stateful handler's `loss` action, e.g. `deal` the vault's idle balance down, or call a mock
    ///      strategy's `simulateLoss`.
    function simulateLoss(uint256 /* amount */ ) internal virtual returns (bool supported) {
        return false;
    }

    // ------------------------------------------------------------------
    // Feature flags (phase 3 economic invariants)
    // ------------------------------------------------------------------

    /// @notice True if the vault charges fees that lower the share price or mint shares outside the
    ///         user's action (management/performance fees minted to a treasury, fee accrual on interaction).
    ///         Disables E05 (share price monotonic) and E08 (supply moves exactly by action shares).
    function hasFees() internal view virtual returns (bool) {
        return false;
    }

    /// @notice True if the vault legitimately restricts exits (withdrawal queues, cooldowns, liquidity
    ///         limits, lockups). Disables E03/E04/E09 (everyone can fully exit, fairly, with redeem(balanceOf)).
    function hasWithdrawalLimits() internal view virtual returns (bool) {
        return false;
    }

    /// @notice Rounding slack, in asset wei, for value conservation (E02) and exit fairness (E04).
    function valueToleranceWei() internal view virtual returns (uint256) {
        return 10;
    }

    /// @notice Whether share-price perturbation (via `simulateYield`) is used to explore non 1:1 prices.
    function perturbSharePrice() internal view virtual returns (bool) {
        return true;
    }

    /// @notice Largest asset amount fuzzed in a single action. Default: 1e12 whole tokens.
    function maxFuzzAssets() internal view virtual returns (uint256) {
        return 1e12 * 10 ** assetDecimals;
    }

    /// @notice Assets deposited by `seeder` in setUp so the vault is not empty. 0 disables seeding.
    function seedAmount() internal view virtual returns (uint256) {
        return 1000 * 10 ** assetDecimals;
    }

    /// @notice Whether `deployVault()` can produce a brand-new, empty vault (false in fork mode).
    function canDeployFreshVault() internal view virtual returns (bool) {
        return true;
    }

    /// @notice Max acceptable victim loss in the first-depositor griefing check, in bps of the deposit.
    function inflationMaxVictimLossBps() internal view virtual returns (uint256) {
        return 100; // 1%
    }

    // ------------------------------------------------------------------
    // Setup
    // ------------------------------------------------------------------

    function setUp() public virtual {
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        carol = makeAddr("carol");
        spender = makeAddr("spender");
        seeder = makeAddr("seeder");

        _useVault(deployVault());
        _seed();
    }

    function _useVault(address v) internal {
        vault = IERC4626(v);
        vm.label(v, "VAULT");
        asset = IERC20(vault.asset());
        vm.label(address(asset), "ASSET");
        assetDecimals = _readDecimals(address(asset));
    }

    function _seed() internal virtual {
        uint256 amt = seedAmount();
        uint256 cap = vault.maxDeposit(seeder);
        if (cap < amt) amt = cap;
        if (amt == 0) return;
        (bool ok,) = _tryDeposit(seeder, amt, seeder); // failure is surfaced by test_S01
        if (ok) seededAssets = amt;
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    /// @dev Fund `caller`, approve, and deposit. Never reverts; returns ok=false if the deposit reverted.
    function _tryDeposit(address caller, uint256 assets, address receiver) internal returns (bool ok, uint256 shares) {
        fundUser(caller, assets);
        _approveVault(caller, assets);
        vm.prank(caller);
        try vault.deposit(assets, receiver) returns (uint256 s) {
            return (true, s);
        } catch {
            return (false, 0);
        }
    }

    function _approveVault(address owner, uint256 amount) internal {
        vm.prank(owner);
        _safeApprove(address(asset), address(vault), 0); // USDT-style tokens
        vm.prank(owner);
        _safeApprove(address(asset), address(vault), amount);
    }

    /// @dev Push the share price away from 1:1 for ~3/4 of fuzz runs.
    function _perturbSharePrice(uint256 seed) internal {
        if (!perturbSharePrice() || seed % 4 == 0) return;
        uint256 ta = vault.totalAssets();
        uint256 amt = bound(seed, 1, ta * 3 + 10 ** assetDecimals);
        simulateYield(amt);
        emit log_named_uint("state: yield donated", amt);
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    /// @dev Pick an amount in [1, limit], or exactly `limit` when `useMax`. Returns 0 when limit is 0.
    function _pick(uint256 raw, uint256 limit, bool useMax) internal pure returns (uint256) {
        if (limit == 0) return 0;
        return useMax ? limit : bound(raw, 1, limit);
    }

    /// @dev Upper bound on "reasonable" share amounts, derived from maxFuzzAssets.
    function _maxFuzzShares() internal view returns (uint256) {
        try vault.convertToShares(maxFuzzAssets()) returns (uint256 s) {
            return s == 0 ? maxFuzzAssets() : s;
        } catch {
            return maxFuzzAssets();
        }
    }

    function _readDecimals(address token) internal view returns (uint8) {
        (bool ok, bytes memory data) = token.staticcall(abi.encodeWithSignature("decimals()"));
        if (ok && data.length >= 32) return abi.decode(data, (uint8));
        return 18;
    }

    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(abi.encodeWithSelector(IERC20.transfer.selector, to, amount));
        require(ok && (data.length == 0 || abi.decode(data, (bool))), "VaultAdapter: transfer failed");
    }

    function _safeApprove(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(abi.encodeWithSelector(IERC20.approve.selector, to, amount));
        require(ok && (data.length == 0 || abi.decode(data, (bool))), "VaultAdapter: approve failed");
    }
}
