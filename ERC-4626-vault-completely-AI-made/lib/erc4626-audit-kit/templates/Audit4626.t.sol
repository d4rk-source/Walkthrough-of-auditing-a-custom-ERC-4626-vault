// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

// Copy into your audit repo's test/ folder and fill in deployVault().
// Run both phases:  python3 lib/erc4626-audit-kit/report/audit4626.py --match-contract Audit4626 --md erc4626-report.md
// Phase 1 only:     add --phase 1   (fast, ~seconds)
// Phases 2+3 only: add --phase 2   (stateful + economic invariants; tune with --runs / --depth)
//
// Inheriting ERC4626ComplianceSuite instead gives phase 1 only.

import {ERC4626StatefulSuite} from "erc4626-audit-kit/ERC4626StatefulSuite.sol";

contract Audit4626 is ERC4626StatefulSuite {
    /// REQUIRED: deploy the vault exactly as the protocol would (strategies, roles, unpaused…).
    /// Must be callable more than once: the inflation checks call it again to get a fresh, empty vault.
    function deployVault() internal override returns (address) {
        // MockERC20 token = new MockERC20();
        // MyVault v = new MyVault(address(token), ...);
        // v.setStrategy(...); v.unpause();
        // return address(v);
        revert("Audit4626: implement deployVault()");
    }

    // ---- Optional overrides (delete what you don't need) ----

    // Real yield path instead of a raw donation (vaults with internal accounting ignore donations; see S02):
    // function simulateYield(uint256 amount) internal override { strategy.simulateProfit(amount); vault.harvest(); }

    // Enable the stateful `loss` action (strategy loss, slashing, bad debt). Off by default:
    // function simulateLoss(uint256 amount) internal override returns (bool) { strategy.simulateLoss(amount); vault.harvest(); return true; }

    // Phase 3 feature flags (economic invariants E01-E09):
    // function hasFees() internal pure override returns (bool) { return true; }             // disables E05, E08
    // function hasWithdrawalLimits() internal pure override returns (bool) { return true; } // disables E03, E04, E09
    // function valueToleranceWei() internal pure override returns (uint256) { return 100; } // E02/E04 rounding slack

    // Token where `deal` can't find the balance slot (rebasing, packed storage…):
    // function fundUser(address user, uint256 amount) internal override { vm.prank(whale); asset.transfer(user, amount); }

    // Fuzz range, seeding, griefing tolerance:
    // function maxFuzzAssets() internal view override returns (uint256) { return 1e9 * 10 ** assetDecimals; }
    // function seedAmount() internal view override returns (uint256) { return 0; }  // test from an empty vault
    // function inflationMaxVictimLossBps() internal view override returns (uint256) { return 10; }

    // Permissioned vault? alice, bob, carol, seeder and spender are already set when deployVault() runs:
    // whitelist them there.

    // Vault seeds itself on deploy, or can't be redeployed:
    // function canDeployFreshVault() internal pure override returns (bool) { return false; }
}
