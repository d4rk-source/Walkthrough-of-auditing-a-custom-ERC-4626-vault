// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Vm} from "forge-std/Vm.sol";
import {VaultAdapter} from "./VaultAdapter.sol";

/// @title ERC4626Checks
/// @notice The EIP-4626 compliance checks, written against *whatever state the vault is in now*.
///         Both front-ends call these:
///          - ERC4626ComplianceSuite (phase 1): fuzz tests from a seeded state (+ optional yield)
///          - ERC4626StatefulSuite  (phase 2): invariants probed after random multi-actor sequences
///
/// Conventions: `u` is the actor under test. For withdraw-side checks it must hold shares.
/// `raw` is entropy used to pick amounts; `useMax` selects exactly the max* value.
/// Checks `return` early (a skip) when the situation they test cannot be set up.
abstract contract ERC4626Checks is VaultAdapter {
    bytes32 internal constant DEPOSIT_SIG = keccak256("Deposit(address,address,uint256,uint256)");
    bytes32 internal constant WITHDRAW_SIG = keccak256("Withdraw(address,address,address,uint256,uint256)");

    /// @dev Receiver for probe actions. Never an actor, so its balances are not mixed with positions.
    address internal probeReceiver = address(uint160(uint256(keccak256("erc4626-kit.probeReceiver"))));

    struct Obs {
        bool ok;
        uint256 amount;
        uint256 preview;
        uint256 ret;
        uint256 callerAssetsOut;
        uint256 receiverSharesIn;
        uint256 ownerSharesOut;
        uint256 receiverAssetsIn;
    }

    uint256 internal _lastFunded;

    // ==================================================================
    // C0x: views MUST NOT revert
    // ==================================================================

    function _c01() internal view {
        vault.totalAssets();
    }

    function _c02(uint256 raw) internal view {
        vault.convertToShares(bound(raw, 0, maxFuzzAssets()));
    }

    function _c03(uint256 raw) internal view {
        vault.convertToAssets(bound(raw, 0, _maxFuzzShares()));
    }

    function _c04(address u, address other) internal view {
        vault.maxDeposit(u);
        vault.maxDeposit(other);
    }

    function _c05(address u, address other) internal view {
        vault.maxMint(u);
        vault.maxMint(other);
    }

    function _c06(address u, address other) internal view {
        vault.maxWithdraw(u);
        vault.maxWithdraw(other);
    }

    function _c07(address u, address other) internal view {
        vault.maxRedeem(u);
        vault.maxRedeem(other);
    }

    // ==================================================================
    // C1x: preview vs action, exactness
    // ==================================================================

    function _c10(address u, uint256 raw) internal {
        Obs memory o = _obsDeposit(u, raw);
        if (!o.ok) return;
        assertLe(o.preview, o.ret, "previewDeposit > shares returned by deposit");
        assertLe(o.preview, o.receiverSharesIn, "previewDeposit > shares credited by deposit");
    }

    function _c11(address u, uint256 raw) internal {
        Obs memory o = _obsDeposit(u, raw);
        if (!o.ok) return;
        assertEq(o.callerAssetsOut, o.amount, "deposit pulled != `assets` from caller");
        assertEq(o.receiverSharesIn, o.ret, "deposit return value != shares credited to receiver");
    }

    function _c12(address u, uint256 raw) internal {
        Obs memory o = _obsMint(u, raw);
        if (!o.ok) return;
        assertGe(o.preview, o.ret, "previewMint < assets returned by mint");
        assertGe(o.preview, o.callerAssetsOut, "previewMint < assets pulled by mint");
    }

    function _c13(address u, uint256 raw) internal {
        Obs memory o = _obsMint(u, raw);
        if (!o.ok) return;
        assertEq(o.receiverSharesIn, o.amount, "mint credited != `shares` to receiver");
        assertEq(o.callerAssetsOut, o.ret, "mint return value != assets pulled from caller");
    }

    function _c14(address u, uint256 raw) internal {
        Obs memory o = _obsWithdraw(u, raw);
        if (!o.ok) return;
        assertGe(o.preview, o.ret, "previewWithdraw < shares returned by withdraw");
        assertGe(o.preview, o.ownerSharesOut, "previewWithdraw < shares burned by withdraw");
    }

    function _c15(address u, uint256 raw) internal {
        Obs memory o = _obsWithdraw(u, raw);
        if (!o.ok) return;
        assertEq(o.receiverAssetsIn, o.amount, "withdraw sent != `assets` to receiver");
        assertEq(o.ownerSharesOut, o.ret, "withdraw return value != shares burned from owner");
    }

    function _c16(address u, uint256 raw) internal {
        Obs memory o = _obsRedeem(u, raw);
        if (!o.ok) return;
        assertLe(o.preview, o.ret, "previewRedeem > assets returned by redeem");
        assertLe(o.preview, o.receiverAssetsIn, "previewRedeem > assets received from redeem");
    }

    function _c17(address u, uint256 raw) internal {
        Obs memory o = _obsRedeem(u, raw);
        if (!o.ok) return;
        assertEq(o.ownerSharesOut, o.amount, "redeem burned != `shares` from owner");
        assertEq(o.receiverAssetsIn, o.ret, "redeem return value != assets sent to receiver");
    }

    // ==================================================================
    // C2x: max* accuracy
    // ==================================================================

    function _c20(address u, uint256 raw, bool useMax) internal {
        uint256 maxD = _safe(abi.encodeCall(vault.maxDeposit, (u)));
        uint256 a = _pick(raw, _min(maxD, maxFuzzAssets()), useMax);
        if (a == 0 || _previewOr0(abi.encodeCall(vault.previewDeposit, (a))) == 0) return;
        emit log_named_uint("maxDeposit", maxD);
        emit log_named_uint("input assets", a);
        (bool ok,) = _tryDeposit(u, a, u);
        assertTrue(ok, "deposit(assets <= maxDeposit) reverted");
    }

    function _c21(address u, uint256 raw, bool useMax) internal {
        uint256 maxM = _safe(abi.encodeCall(vault.maxMint, (u)));
        uint256 s = _pick(raw, _min(maxM, _maxFuzzShares()), useMax);
        if (s == 0) return;
        (bool okP,) = _view(abi.encodeCall(vault.previewMint, (s)));
        if (!okP) return;
        emit log_named_uint("maxMint", maxM);
        emit log_named_uint("input shares", s);
        (bool ok,) = _tryMint(u, s, u);
        assertTrue(ok, "mint(shares <= maxMint) reverted");
    }

    function _c22(address u, uint256 raw, bool useMax) internal {
        uint256 maxW = _safe(abi.encodeCall(vault.maxWithdraw, (u)));
        uint256 a = _pick(raw, maxW, useMax);
        if (a == 0) return;
        emit log_named_uint("maxWithdraw", maxW);
        emit log_named_uint("input assets", a);
        vm.prank(u);
        try vault.withdraw(a, u, u) {}
        catch {
            assertTrue(false, "withdraw(assets <= maxWithdraw) reverted");
        }
    }

    function _c23(address u, uint256 raw, bool useMax) internal {
        uint256 maxR = _safe(abi.encodeCall(vault.maxRedeem, (u)));
        uint256 s = _pick(raw, maxR, useMax);
        if (s == 0 || _previewOr0(abi.encodeCall(vault.previewRedeem, (s))) == 0) return;
        emit log_named_uint("maxRedeem", maxR);
        emit log_named_uint("input shares", s);
        vm.prank(u);
        try vault.redeem(s, u, u) {}
        catch {
            assertTrue(false, "redeem(shares <= maxRedeem) reverted");
        }
    }

    function _c24(address owner) internal view {
        if (vault.balanceOf(owner) != 0) return;
        assertEq(_safe(abi.encodeCall(vault.maxRedeem, (owner))), 0, "maxRedeem > 0 for owner with no shares");
        assertEq(_safe(abi.encodeCall(vault.maxWithdraw, (owner))), 0, "maxWithdraw > 0 for owner with no shares");
    }

    function _c25(address u, uint256 raw) internal {
        uint256 maxD = _safe(abi.encodeCall(vault.maxDeposit, (u)));
        uint256 maxM = _safe(abi.encodeCall(vault.maxMint, (u)));
        fundUser(u, bound(raw, 1, maxFuzzAssets()));
        assertEq(_safe(abi.encodeCall(vault.maxDeposit, (u))), maxD, "maxDeposit changed with owner's asset balance");
        assertEq(_safe(abi.encodeCall(vault.maxMint, (u))), maxM, "maxMint changed with owner's asset balance");
    }

    // ==================================================================
    // C3x: rounding
    // ==================================================================

    function _c30(address u, uint256 raw) internal {
        if (vault.totalSupply() == 0) return; // empty-vault capture is C38, not a rounding bug
        uint256 a = _pick(raw, _min(_safe(abi.encodeCall(vault.maxDeposit, (u))), maxFuzzAssets()), false);
        if (a == 0 || _previewOr0(abi.encodeCall(vault.previewDeposit, (a))) == 0) return;
        emit log_named_uint("input assets", a);
        uint256 sh0 = vault.balanceOf(u);
        (bool ok,) = _tryDeposit(u, a, u);
        if (!ok) return;
        uint256 shares = vault.balanceOf(u) - sh0;
        if (shares == 0 || shares > _safe(abi.encodeCall(vault.maxRedeem, (u)))) return;
        vm.prank(u);
        try vault.redeem(shares, u, u) returns (uint256 back) {
            assertLe(back, a, "deposit -> redeem returned more assets than deposited");
        } catch {}
    }

    function _c31(address u, uint256 raw) internal {
        if (vault.totalSupply() == 0) return; // see C38
        uint256 s = _pick(raw, _min(_safe(abi.encodeCall(vault.maxMint, (u))), _maxFuzzShares()), false);
        if (s == 0) return;
        emit log_named_uint("input shares", s);
        uint256 balBefore = asset.balanceOf(u);
        (bool ok,) = _tryMint(u, s, u);
        if (!ok) return;
        uint256 paid = _sub0(balBefore + _lastFunded, asset.balanceOf(u));
        if (s > _safe(abi.encodeCall(vault.maxRedeem, (u)))) return;
        vm.prank(u);
        try vault.redeem(s, u, u) returns (uint256 back) {
            assertLe(back, paid, "mint -> redeem returned more assets than paid");
        } catch {}
    }

    function _c32(address u, uint256 raw) internal {
        uint256 a = _pick(raw, _safe(abi.encodeCall(vault.maxWithdraw, (u))), false);
        if (a == 0) return;
        emit log_named_uint("input assets", a);
        uint256 sh0 = vault.balanceOf(u);
        vm.prank(u);
        try vault.withdraw(a, u, u) {}
        catch {
            return;
        }
        uint256 burned = _sub0(sh0, vault.balanceOf(u));
        if (vault.totalSupply() == 0) return; // share counts across an empty-vault reset aren't comparable (C38)
        if (a > _safe(abi.encodeCall(vault.maxDeposit, (u))) || _previewOr0(abi.encodeCall(vault.previewDeposit, (a))) == 0) return;
        _approveVault(u, a);
        uint256 sh1 = vault.balanceOf(u);
        vm.prank(u);
        try vault.deposit(a, u) {
            uint256 got = vault.balanceOf(u) - sh1;
            assertLe(got, burned, "withdraw -> deposit of same assets yielded more shares than burned");
        } catch {}
    }

    function _c33(address u, uint256 raw) internal {
        uint256 s = _pick(raw, _safe(abi.encodeCall(vault.maxRedeem, (u))), false);
        if (s == 0 || _previewOr0(abi.encodeCall(vault.previewRedeem, (s))) == 0) return;
        emit log_named_uint("input shares", s);
        uint256 a0 = asset.balanceOf(u);
        vm.prank(u);
        try vault.redeem(s, u, u) {}
        catch {
            return;
        }
        uint256 received = asset.balanceOf(u) - a0;
        if (vault.totalSupply() == 0) return; // see C38
        if (s > _safe(abi.encodeCall(vault.maxMint, (u)))) return;
        uint256 balBefore = asset.balanceOf(u);
        (bool ok,) = _tryMint(u, s, u);
        if (!ok) return;
        uint256 paid = _sub0(balBefore + _lastFunded, asset.balanceOf(u));
        assertGe(paid, received, "redeem -> mint of same shares cost fewer assets than received");
    }

    function _c34(uint256 raw) internal view {
        uint256 a = bound(raw, 1, maxFuzzAssets());
        (bool ok, uint256 p) = _view(abi.encodeCall(vault.previewDeposit, (a)));
        (bool okC, uint256 c) = _view(abi.encodeCall(vault.convertToShares, (a)));
        if (!ok || !okC) return;
        assertLe(p, c, "previewDeposit > convertToShares (rounds in user's favour?)");
    }

    function _c35(uint256 raw) internal view {
        uint256 s = bound(raw, 1, _maxFuzzShares());
        (bool ok, uint256 p) = _view(abi.encodeCall(vault.previewMint, (s)));
        (bool okC, uint256 c) = _view(abi.encodeCall(vault.convertToAssets, (s)));
        if (!ok || !okC) return;
        assertGe(p, c, "previewMint < convertToAssets (rounds in user's favour?)");
    }

    function _c36(uint256 raw) internal view {
        uint256 a = bound(raw, 1, maxFuzzAssets());
        (bool ok, uint256 p) = _view(abi.encodeCall(vault.previewWithdraw, (a)));
        (bool okC, uint256 c) = _view(abi.encodeCall(vault.convertToShares, (a)));
        if (!ok || !okC) return;
        assertGe(p, c, "previewWithdraw < convertToShares (rounds in user's favour?)");
    }

    function _c37(uint256 raw) internal view {
        uint256 s = bound(raw, 1, _maxFuzzShares());
        (bool ok, uint256 p) = _view(abi.encodeCall(vault.previewRedeem, (s)));
        (bool okC, uint256 c) = _view(abi.encodeCall(vault.convertToAssets, (s)));
        if (!ok || !okC) return;
        assertLe(p, c, "previewRedeem > convertToAssets (rounds in user's favour?)");
    }

    /// @dev Only meaningful when the vault is empty of shares but still holds assets.
    function _c38(address u, uint256 raw) internal {
        if (vault.totalSupply() != 0) return;
        uint256 held = _safe(abi.encodeCall(vault.totalAssets, ()));
        if (held == 0) return;
        uint256 a = _pick(raw, _min(_safe(abi.encodeCall(vault.maxDeposit, (u))), maxFuzzAssets()), false);
        if (a == 0 || _previewOr0(abi.encodeCall(vault.previewDeposit, (a))) == 0) return;
        emit log_named_uint("state: assets held with totalSupply == 0", held);
        emit log_named_uint("input assets", a);
        uint256 sh0 = vault.balanceOf(u);
        (bool ok,) = _tryDeposit(u, a, u);
        if (!ok) return;
        uint256 shares = vault.balanceOf(u) - sh0;
        if (shares == 0 || shares > _safe(abi.encodeCall(vault.maxRedeem, (u)))) return;
        vm.prank(u);
        try vault.redeem(shares, u, u) returns (uint256 back) {
            assertLe(back, a, "next depositor captured assets held by the empty vault");
        } catch {}
    }

    // ==================================================================
    // C4x: caller independence
    // ==================================================================

    function _c40(uint256 raw, address[3] memory callers) internal {
        uint256 a = bound(raw, 0, maxFuzzAssets());
        uint256 s = bound(raw, 0, _maxFuzzShares());
        uint256 refS = _safe(abi.encodeCall(vault.convertToShares, (a)));
        uint256 refA = _safe(abi.encodeCall(vault.convertToAssets, (s)));
        for (uint256 i; i < 3; i++) {
            vm.prank(callers[i]);
            assertEq(_safe(abi.encodeCall(vault.convertToShares, (a))), refS, "convertToShares varies by caller");
            vm.prank(callers[i]);
            assertEq(_safe(abi.encodeCall(vault.convertToAssets, (s))), refA, "convertToAssets varies by caller");
        }
    }

    function _c41(uint256 raw, address[3] memory callers) internal {
        uint256 a = bound(raw, 1, maxFuzzAssets());
        uint256 s = bound(raw, 1, _maxFuzzShares());
        bytes[4] memory calls = [
            abi.encodeCall(vault.previewDeposit, (a)),
            abi.encodeCall(vault.previewMint, (s)),
            abi.encodeCall(vault.previewWithdraw, (a)),
            abi.encodeCall(vault.previewRedeem, (s))
        ];
        string[4] memory names = [string("previewDeposit"), "previewMint", "previewWithdraw", "previewRedeem"];
        for (uint256 j; j < 4; j++) {
            (bool okRef, uint256 ref) = _view(calls[j]);
            if (!okRef) continue;
            for (uint256 i; i < 3; i++) {
                vm.prank(callers[i]);
                (bool ok, uint256 v) = _view(calls[j]);
                assertTrue(ok && v == ref, string.concat(names[j], " varies by caller"));
            }
        }
    }

    // ==================================================================
    // C5x: allowances
    // ==================================================================

    function _c50(address u, uint256 raw) internal {
        if (vault.allowance(u, spender) != 0) return;
        uint256 a = _pick(raw, _safe(abi.encodeCall(vault.maxWithdraw, (u))), false);
        if (a == 0) return;
        emit log_named_uint("input assets", a);
        vm.prank(spender);
        try vault.withdraw(a, spender, u) {
            assertTrue(false, "spender withdrew owner's assets without share allowance");
        } catch {}
    }

    function _c51(address u, uint256 raw) internal {
        if (vault.allowance(u, spender) != 0) return;
        uint256 s = _pick(raw, _safe(abi.encodeCall(vault.maxRedeem, (u))), false);
        if (s == 0 || _previewOr0(abi.encodeCall(vault.previewRedeem, (s))) == 0) return;
        emit log_named_uint("input shares", s);
        vm.prank(spender);
        try vault.redeem(s, spender, u) {
            assertTrue(false, "spender redeemed owner's shares without share allowance");
        } catch {}
    }

    function _c52(address u, uint256 raw, uint256 extra) internal {
        uint256 a = _pick(raw, _safe(abi.encodeCall(vault.maxWithdraw, (u))), false);
        if (a == 0) return;
        emit log_named_uint("input assets", a);
        (bool okP, uint256 need) = _view(abi.encodeCall(vault.previewWithdraw, (a)));
        if (!okP || need > 1e60) return;
        uint256 allowance = need + bound(extra, 0, 1e36);
        vm.prank(u);
        vault.approve(spender, allowance);
        uint256 sh0 = vault.balanceOf(u);
        uint256 r0 = asset.balanceOf(probeReceiver);
        vm.prank(spender);
        try vault.withdraw(a, probeReceiver, u) {}
        catch {
            return;
        }
        uint256 burned = _sub0(sh0, vault.balanceOf(u));
        assertEq(vault.allowance(u, spender), allowance - burned, "withdraw by spender did not spend share allowance");
        assertEq(asset.balanceOf(probeReceiver) - r0, a, "withdraw by spender did not send assets to receiver");
    }

    function _c53(address u, uint256 raw, uint256 extra) internal {
        uint256 s = _pick(raw, _safe(abi.encodeCall(vault.maxRedeem, (u))), false);
        if (s == 0 || _previewOr0(abi.encodeCall(vault.previewRedeem, (s))) == 0) return;
        emit log_named_uint("input shares", s);
        uint256 allowance = s + bound(extra, 0, 1e36);
        vm.prank(u);
        vault.approve(spender, allowance);
        vm.prank(spender);
        try vault.redeem(s, probeReceiver, u) {}
        catch {
            return;
        }
        assertEq(vault.allowance(u, spender), allowance - s, "redeem by spender did not spend share allowance");
    }

    // ==================================================================
    // C6x: events
    // ==================================================================

    function _c60(address u, uint256 raw) internal {
        uint256 a = _pick(raw, _min(_safe(abi.encodeCall(vault.maxDeposit, (u))), maxFuzzAssets()), false);
        if (a == 0 || _previewOr0(abi.encodeCall(vault.previewDeposit, (a))) == 0) return;
        emit log_named_uint("input assets", a);
        fundUser(u, a);
        _approveVault(u, a);
        vm.recordLogs();
        vm.prank(u);
        try vault.deposit(a, probeReceiver) returns (uint256 shares) {
            assertTrue(_hasDeposit(vm.getRecordedLogs(), u, probeReceiver, a, shares), "deposit: no matching Deposit event");
        } catch {}
    }

    function _c61(address u, uint256 raw) internal {
        uint256 s = _pick(raw, _min(_safe(abi.encodeCall(vault.maxMint, (u))), _maxFuzzShares()), false);
        if (s == 0) return;
        emit log_named_uint("input shares", s);
        if (!_fundForMint(u, s)) return;
        vm.recordLogs();
        vm.prank(u);
        try vault.mint(s, probeReceiver) returns (uint256 assets) {
            assertTrue(_hasDeposit(vm.getRecordedLogs(), u, probeReceiver, assets, s), "mint: no matching Deposit event");
        } catch {}
    }

    function _c62(address u, uint256 raw) internal {
        uint256 a = _pick(raw, _safe(abi.encodeCall(vault.maxWithdraw, (u))), false);
        if (a == 0) return;
        emit log_named_uint("input assets", a);
        vm.recordLogs();
        vm.prank(u);
        try vault.withdraw(a, probeReceiver, u) returns (uint256 shares) {
            assertTrue(
                _hasWithdraw(vm.getRecordedLogs(), u, probeReceiver, u, a, shares),
                "withdraw: no matching Withdraw event"
            );
        } catch {}
    }

    function _c63(address u, uint256 raw) internal {
        uint256 s = _pick(raw, _safe(abi.encodeCall(vault.maxRedeem, (u))), false);
        if (s == 0 || _previewOr0(abi.encodeCall(vault.previewRedeem, (s))) == 0) return;
        emit log_named_uint("input shares", s);
        vm.recordLogs();
        vm.prank(u);
        try vault.redeem(s, probeReceiver, u) returns (uint256 assets) {
            assertTrue(
                _hasWithdraw(vm.getRecordedLogs(), u, probeReceiver, u, assets, s), "redeem: no matching Withdraw event"
            );
        } catch {}
    }

    // ==================================================================
    // Observation helpers
    // ==================================================================

    function _obsDeposit(address u, uint256 raw) internal returns (Obs memory o) {
        o.amount = _pick(raw, _min(_safe(abi.encodeCall(vault.maxDeposit, (u))), maxFuzzAssets()), false);
        if (o.amount == 0) return o;
        emit log_named_uint("input assets", o.amount);
        (bool okP, uint256 p) = _view(abi.encodeCall(vault.previewDeposit, (o.amount)));
        if (!okP || p == 0) return o;
        o.preview = p;
        fundUser(u, o.amount);
        _approveVault(u, o.amount);
        uint256 a0 = asset.balanceOf(u);
        uint256 s0 = vault.balanceOf(probeReceiver);
        vm.prank(u);
        try vault.deposit(o.amount, probeReceiver) returns (uint256 r) {
            o.ret = r;
        } catch {
            return o;
        }
        o.ok = true;
        o.callerAssetsOut = _sub0(a0, asset.balanceOf(u));
        o.receiverSharesIn = _sub0(vault.balanceOf(probeReceiver), s0);
    }

    function _obsMint(address u, uint256 raw) internal returns (Obs memory o) {
        o.amount = _pick(raw, _min(_safe(abi.encodeCall(vault.maxMint, (u))), _maxFuzzShares()), false);
        if (o.amount == 0) return o;
        emit log_named_uint("input shares", o.amount);
        (bool okP, uint256 p) = _view(abi.encodeCall(vault.previewMint, (o.amount)));
        if (!okP) return o;
        o.preview = p;
        if (!_fundForMint(u, o.amount)) return o;
        uint256 a0 = asset.balanceOf(u);
        uint256 s0 = vault.balanceOf(probeReceiver);
        vm.prank(u);
        try vault.mint(o.amount, probeReceiver) returns (uint256 r) {
            o.ret = r;
        } catch {
            return o;
        }
        o.ok = true;
        o.callerAssetsOut = _sub0(a0, asset.balanceOf(u));
        o.receiverSharesIn = _sub0(vault.balanceOf(probeReceiver), s0);
    }

    function _obsWithdraw(address u, uint256 raw) internal returns (Obs memory o) {
        o.amount = _pick(raw, _safe(abi.encodeCall(vault.maxWithdraw, (u))), false);
        if (o.amount == 0) return o;
        emit log_named_uint("input assets", o.amount);
        (bool okP, uint256 p) = _view(abi.encodeCall(vault.previewWithdraw, (o.amount)));
        if (!okP) return o;
        o.preview = p;
        uint256 s0 = vault.balanceOf(u);
        uint256 a0 = asset.balanceOf(probeReceiver);
        vm.prank(u);
        try vault.withdraw(o.amount, probeReceiver, u) returns (uint256 r) {
            o.ret = r;
        } catch {
            return o;
        }
        o.ok = true;
        o.ownerSharesOut = _sub0(s0, vault.balanceOf(u));
        o.receiverAssetsIn = _sub0(asset.balanceOf(probeReceiver), a0);
    }

    function _obsRedeem(address u, uint256 raw) internal returns (Obs memory o) {
        o.amount = _pick(raw, _safe(abi.encodeCall(vault.maxRedeem, (u))), false);
        if (o.amount == 0) return o;
        emit log_named_uint("input shares", o.amount);
        (bool okP, uint256 p) = _view(abi.encodeCall(vault.previewRedeem, (o.amount)));
        if (!okP || p == 0) return o;
        o.preview = p;
        uint256 s0 = vault.balanceOf(u);
        uint256 a0 = asset.balanceOf(probeReceiver);
        vm.prank(u);
        try vault.redeem(o.amount, probeReceiver, u) returns (uint256 r) {
            o.ret = r;
        } catch {
            return o;
        }
        o.ok = true;
        o.ownerSharesOut = _sub0(s0, vault.balanceOf(u));
        o.receiverAssetsIn = _sub0(asset.balanceOf(probeReceiver), a0);
    }

    /// @dev Fund `user` generously for mint(shares) (2x preview + 1) and approve max.
    function _fundForMint(address user, uint256 shares) internal returns (bool) {
        (bool okP, uint256 p) = _view(abi.encodeCall(vault.previewMint, (shares)));
        if (!okP || p > type(uint256).max / 4) return false;
        _lastFunded = p * 2 + 1;
        fundUser(user, _lastFunded);
        _approveVault(user, type(uint256).max);
        return true;
    }

    function _tryMint(address caller, uint256 shares, address receiver) internal returns (bool ok, uint256 assets) {
        if (!_fundForMint(caller, shares)) return (false, 0);
        vm.prank(caller);
        try vault.mint(shares, receiver) returns (uint256 a) {
            return (true, a);
        } catch {
            return (false, 0);
        }
    }

    // ==================================================================
    // Low-level helpers
    // ==================================================================

    function _view(bytes memory data) internal view returns (bool ok, uint256 value) {
        bytes memory ret;
        (ok, ret) = address(vault).staticcall(data);
        if (!ok || ret.length < 32) return (false, 0);
        value = abi.decode(ret, (uint256));
    }

    /// @dev View call where a revert means "skip this check" (0). Reverts of these views are
    ///      reported by their own checks (C01–C07), not by checks that merely depend on them.
    function _safe(bytes memory data) internal view returns (uint256) {
        (bool ok, uint256 v) = _view(data);
        return ok ? v : 0;
    }

    function _previewOr0(bytes memory data) internal view returns (uint256) {
        (bool ok, uint256 v) = _view(data);
        return ok ? v : 0;
    }

    function _sub0(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : 0;
    }

    function _hasDeposit(Vm.Log[] memory logs, address sender, address owner, uint256 assets, uint256 shares)
        internal
        view
        returns (bool)
    {
        for (uint256 i; i < logs.length; i++) {
            Vm.Log memory l = logs[i];
            if (l.emitter != address(vault) || l.topics.length != 3 || l.topics[0] != DEPOSIT_SIG) continue;
            if (address(uint160(uint256(l.topics[1]))) != sender) continue;
            if (address(uint160(uint256(l.topics[2]))) != owner) continue;
            (uint256 a, uint256 s) = abi.decode(l.data, (uint256, uint256));
            if (a == assets && s == shares) return true;
        }
        return false;
    }

    function _hasWithdraw(
        Vm.Log[] memory logs,
        address sender,
        address receiver,
        address owner,
        uint256 assets,
        uint256 shares
    ) internal view returns (bool) {
        for (uint256 i; i < logs.length; i++) {
            Vm.Log memory l = logs[i];
            if (l.emitter != address(vault) || l.topics.length != 4 || l.topics[0] != WITHDRAW_SIG) continue;
            if (address(uint160(uint256(l.topics[1]))) != sender) continue;
            if (address(uint160(uint256(l.topics[2]))) != receiver) continue;
            if (address(uint160(uint256(l.topics[3]))) != owner) continue;
            (uint256 a, uint256 s) = abi.decode(l.data, (uint256, uint256));
            if (a == assets && s == shares) return true;
        }
        return false;
    }
}
