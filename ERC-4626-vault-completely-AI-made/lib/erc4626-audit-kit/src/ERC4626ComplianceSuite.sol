// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {ERC4626Checks} from "./ERC4626Checks.sol";

/// @title ERC4626ComplianceSuite (phase 1)
/// @notice EIP-4626 compliance checks as Foundry fuzz tests, run from a seeded vault with an
///         optional simulated-yield perturbation. Test names follow `test_<ID>_<description>`;
///         the ID maps to metadata (EIP clause, severity hint) in `report/properties.json`.
///         The checks themselves live in ERC4626Checks and are shared with the stateful suite.
abstract contract ERC4626ComplianceSuite is ERC4626Checks {
    // ==================================================================
    // S: setup sanity (failures here mean other results may be vacuous)
    // ==================================================================

    function test_S00_assetFundingWorks() public {
        uint256 amt = 10 ** assetDecimals;
        uint256 before = asset.balanceOf(alice);
        fundUser(alice, amt);
        assertEq(asset.balanceOf(alice) - before, amt, "fundUser() did not credit assets; override fundUser()");
    }

    function test_S01_vaultAcceptsDeposits() public {
        uint256 amt = 10 ** assetDecimals;
        assertGt(vault.maxDeposit(alice), 0, "maxDeposit(user) == 0: vault paused/permissioned? action checks are vacuous");
        (bool ok,) = _tryDeposit(alice, _min(amt, vault.maxDeposit(alice)), alice);
        assertTrue(ok, "a 1-token deposit reverted: action checks are vacuous; fix the adapter setup");
    }

    function test_S02_yieldSimulationMovesPrice() public {
        if (vault.totalSupply() == 0) vm.skip(true, "vault empty");
        uint256 unitShares = 10 ** _readDecimals(address(vault));
        uint256 before = vault.convertToAssets(unitShares);
        simulateYield(vault.totalAssets() / 10 + 10 ** assetDecimals);
        assertGt(
            vault.convertToAssets(unitShares),
            before,
            "simulateYield() did not raise share price (donations ignored?): override simulateYield() for better coverage"
        );
    }

    // ==================================================================
    // C0x: views MUST NOT revert
    // ==================================================================

    function test_C01_totalAssetsMustNotRevert(uint256 seed) public {
        _perturbSharePrice(seed);
        _c01();
    }

    function test_C02_convertToSharesMustNotRevert(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c02(raw);
    }

    function test_C03_convertToAssetsMustNotRevert(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c03(raw);
    }

    function test_C04_maxDepositMustNotRevert(uint256 seed, address owner) public {
        _perturbSharePrice(seed);
        _c04(seeder, owner);
    }

    function test_C05_maxMintMustNotRevert(uint256 seed, address owner) public {
        _perturbSharePrice(seed);
        _c05(seeder, owner);
    }

    function test_C06_maxWithdrawMustNotRevert(uint256 seed, address owner) public {
        _perturbSharePrice(seed);
        _c06(seeder, owner);
    }

    function test_C07_maxRedeemMustNotRevert(uint256 seed, address owner) public {
        _perturbSharePrice(seed);
        _c07(seeder, owner);
    }

    // ==================================================================
    // C1x: preview vs action, exactness
    // ==================================================================

    function test_C10_previewDepositMustNotExceedDeposit(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c10(alice, raw);
    }

    function test_C11_depositIsExact(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c11(alice, raw);
    }

    function test_C12_previewMintMustNotBeLessThanMint(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c12(alice, raw);
    }

    function test_C13_mintIsExact(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c13(alice, raw);
    }

    function test_C14_previewWithdrawMustNotBeLessThanWithdraw(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c14(alice, raw);
    }

    function test_C15_withdrawIsExact(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c15(alice, raw);
    }

    function test_C16_previewRedeemMustNotExceedRedeem(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c16(alice, raw);
    }

    function test_C17_redeemIsExact(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c17(alice, raw);
    }

    // ==================================================================
    // C2x: max* accuracy
    // ==================================================================

    function test_C20_depositUpToMaxDepositMustNotRevert(uint256 seed, uint256 raw, bool useMax) public {
        _perturbSharePrice(seed);
        _c20(alice, raw, useMax);
    }

    function test_C21_mintUpToMaxMintMustNotRevert(uint256 seed, uint256 raw, bool useMax) public {
        _perturbSharePrice(seed);
        _c21(alice, raw, useMax);
    }

    function test_C22_withdrawUpToMaxWithdrawMustNotRevert(uint256 dep, uint256 seed, uint256 raw, bool useMax)
        public
    {
        if (_aliceHoldsShares(dep, seed)) _c22(alice, raw, useMax);
    }

    function test_C23_redeemUpToMaxRedeemMustNotRevert(uint256 dep, uint256 seed, uint256 raw, bool useMax) public {
        if (_aliceHoldsShares(dep, seed)) _c23(alice, raw, useMax);
    }

    function test_C24_maxWithdrawAndMaxRedeemZeroWithoutShares(uint256 seed, address owner) public {
        _perturbSharePrice(seed);
        _c24(owner);
    }

    function test_C25_maxDepositAndMaxMintIgnoreAssetBalance(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c25(alice, raw);
    }

    // ==================================================================
    // C3x: rounding
    // ==================================================================

    function test_C30_depositRedeemRoundTripNoProfit(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c30(alice, raw);
    }

    function test_C31_mintRedeemRoundTripNoProfit(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c31(alice, raw);
    }

    function test_C32_withdrawDepositRoundTripNoProfit(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c32(alice, raw);
    }

    function test_C33_redeemMintRoundTripNoProfit(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c33(alice, raw);
    }

    function test_C34_previewDepositNotAboveConvertToShares(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c34(raw);
    }

    function test_C35_previewMintNotBelowConvertToAssets(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c35(raw);
    }

    function test_C36_previewWithdrawNotBelowConvertToShares(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c36(raw);
    }

    function test_C37_previewRedeemNotAboveConvertToAssets(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c37(raw);
    }

    function test_C38_emptyVaultAssetsNotCapturedByNextDepositor(uint256 seed, uint256 raw) public {
        // Build the state: the seeder (sole holder) fully exits, then yield arrives.
        uint256 bal = vault.balanceOf(seeder);
        if (bal == 0 || vault.totalSupply() != bal || vault.maxRedeem(seeder) < bal) return;
        vm.prank(seeder);
        try vault.redeem(bal, seeder, seeder) {}
        catch {
            return;
        }
        if (perturbSharePrice()) simulateYield(bound(seed, 1, 10 ** assetDecimals));
        _c38(alice, raw);
    }

    // ==================================================================
    // C4x: caller independence
    // ==================================================================

    function test_C40_convertFunctionsIgnoreCaller(uint256 dep, uint256 seed, uint256 raw, address caller) public {
        _aliceHoldsShares(dep, seed);
        _c40(raw, [alice, seeder, caller]);
    }

    function test_C41_previewFunctionsIgnoreCaller(uint256 dep, uint256 seed, uint256 raw, address caller) public {
        _aliceHoldsShares(dep, seed);
        _c41(raw, [alice, seeder, caller]);
    }

    // ==================================================================
    // C5x: allowances
    // ==================================================================

    function test_C50_withdrawWithoutAllowanceMustRevert(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c50(alice, raw);
    }

    function test_C51_redeemWithoutAllowanceMustRevert(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c51(alice, raw);
    }

    function test_C52_withdrawSpendsAllowance(uint256 dep, uint256 seed, uint256 raw, uint256 extra) public {
        if (_aliceHoldsShares(dep, seed)) _c52(alice, raw, extra);
    }

    function test_C53_redeemSpendsAllowance(uint256 dep, uint256 seed, uint256 raw, uint256 extra) public {
        if (_aliceHoldsShares(dep, seed)) _c53(alice, raw, extra);
    }

    // ==================================================================
    // C6x: events
    // ==================================================================

    function test_C60_depositEmitsDepositEvent(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c60(alice, raw);
    }

    function test_C61_mintEmitsDepositEvent(uint256 seed, uint256 raw) public {
        _perturbSharePrice(seed);
        _c61(alice, raw);
    }

    function test_C62_withdrawEmitsWithdrawEvent(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c62(alice, raw);
    }

    function test_C63_redeemEmitsWithdrawEvent(uint256 dep, uint256 seed, uint256 raw) public {
        if (_aliceHoldsShares(dep, seed)) _c63(alice, raw);
    }

    // ==================================================================
    // C7x: security (phase 1 only: needs a fresh, empty vault)
    // ==================================================================

    function test_C70_firstDepositorInflationNotProfitable(uint256 rawA0, uint256 rawD, uint256 rawV) public {
        (bool ran, uint256 attackerShares, uint256 spent,,) = _inflationScenario(rawA0, rawD, rawV);
        if (!ran) return;
        uint256 attackerValue = vault.convertToAssets(attackerShares);
        emit log_named_uint("attacker spent", spent);
        emit log_named_uint("attacker value", attackerValue);
        assertLe(attackerValue, spent, "first-depositor donation attack is profitable");
    }

    function test_C71_firstDepositorInflationVictimLossBounded(uint256 rawA0, uint256 rawD, uint256 rawV) public {
        (bool ran,,, uint256 victimShares, uint256 v) = _inflationScenario(rawA0, rawD, rawV);
        if (!ran) return;
        uint256 victimValue = vault.convertToAssets(victimShares);
        uint256 loss = _sub0(v, victimValue);
        emit log_named_uint("victim deposit", v);
        emit log_named_uint("victim loss", loss);
        assertLe(loss * 10_000, v * inflationMaxVictimLossBps(), "victim loses > tolerance to a donation attack");
    }

    function test_C72_vaultDecimalsNotBelowAssetDecimals() public view {
        assertGe(_readDecimals(address(vault)), assetDecimals, "vault decimals < asset decimals");
    }

    // ==================================================================
    // Scenario helpers
    // ==================================================================

    /// @dev alice deposits a fuzzed amount for herself, then the share price is perturbed.
    ///      Returns false if she ends up with no shares.
    function _aliceHoldsShares(uint256 dep, uint256 seed) internal returns (bool) {
        uint256 a = _pick(dep, _min(vault.maxDeposit(alice), maxFuzzAssets()), false);
        if (a == 0 || _previewOr0(abi.encodeCall(vault.previewDeposit, (a))) == 0) return false;
        (bool ok,) = _tryDeposit(alice, a, alice);
        emit log_named_uint("state: alice deposited", a);
        _perturbSharePrice(seed);
        return ok && vault.balanceOf(alice) > 0;
    }

    /// @dev Fresh vault: attacker deposits a0, donates D, victim deposits V.
    function _inflationScenario(uint256 rawA0, uint256 rawD, uint256 rawV)
        internal
        returns (bool ran, uint256 attackerShares, uint256 spent, uint256 victimShares, uint256 v)
    {
        if (!canDeployFreshVault()) vm.skip(true, "cannot deploy a fresh vault (fork mode)");
        _useVault(deployVault());
        if (vault.totalSupply() != 0) vm.skip(true, "fresh vault is not empty");

        uint256 unit = 10 ** assetDecimals;
        v = bound(rawV, unit, 1e6 * unit);
        uint256 a0 = bound(rawA0, 1, 100);
        uint256 d = bound(rawD, 1, 2 * v);

        address attacker = makeAddr("attacker");
        bool ok;
        (ok, attackerShares) = _tryDeposit(attacker, a0, attacker);
        if (!ok || attackerShares == 0) return (false, 0, 0, 0, v);
        fundUser(attacker, d);
        vm.prank(attacker);
        _safeTransfer(address(asset), address(vault), d);
        spent = a0 + d;

        (ok, victimShares) = _tryDeposit(alice, v, alice);
        // A reverting victim deposit (e.g. zero-share guard) means the victim was protected.
        if (!ok) return (false, 0, 0, 0, v);
        ran = true;
    }
}
