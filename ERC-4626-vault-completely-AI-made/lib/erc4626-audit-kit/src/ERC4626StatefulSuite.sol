// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {ERC4626ComplianceSuite} from "./ERC4626ComplianceSuite.sol";
import {ERC4626Handler, IKitHooks} from "./ERC4626Handler.sol";

/// @title ERC4626StatefulSuite (phase 1 + phase 2 + phase 3)
/// @notice Includes every phase 1 fuzz test, plus invariants that re-run the compliance checks as invariants: after every step of a random multi-actor
///         history (deposits, exits, transfers, approvals, yield, losses, time), each invariant
///         probes the *current* vault state with one check, inside a snapshot that is reverted
///         afterwards, so probes never leak into the history.
///         Same IDs as phase 1; a failure here that phase 1 did not report means the bug is
///         reachable only after a particular history, which the report prints as an action trace.
///         Phase 3 adds economic invariants (E01–E08) over the same histories: actor isolation,
///         value conservation, everyone can exit fairly, share-price monotonicity, accounting direction,
///         no free shares, and supply/action consistency.
abstract contract ERC4626StatefulSuite is ERC4626ComplianceSuite, IKitHooks {
    ERC4626Handler internal handler;

    function setUp() public virtual override {
        super.setUp();
        address[] memory actors = new address[](4);
        string[] memory names = new string[](4);
        (actors[0], names[0]) = (seeder, "seeder");
        (actors[1], names[1]) = (alice, "alice");
        (actors[2], names[2]) = (bob, "bob");
        (actors[3], names[3]) = (carol, "carol");
        handler = new ERC4626Handler(vault, IKitHooks(address(this)), actors, names, assetDecimals, maxFuzzAssets());
        vm.label(address(handler), "HANDLER");
        targetContract(address(handler));
    }

    // ------------------------------------------------------------------
    // Hooks called by the handler (route to the adapter's overridable hooks)
    // ------------------------------------------------------------------

    modifier onlyHandler() {
        require(msg.sender == address(handler), "only handler");
        _;
    }

    function kitFund(address user, uint256 amount) external onlyHandler {
        fundUser(user, amount);
    }

    function kitYield(uint256 amount) external onlyHandler {
        simulateYield(amount);
    }

    function kitLoss(uint256 amount) external onlyHandler returns (bool) {
        return simulateLoss(amount);
    }

    // ------------------------------------------------------------------
    // Setup sanity: the handler can actually operate this vault
    // ------------------------------------------------------------------

    function test_S10_statefulHandlerSmoke() public {
        uint256 amt = 100 * 10 ** assetDecimals;
        amt = amt - (amt % 8) + 2; // handler amount mode 2 = "uniform", i.e. used as-is when in range
        handler.deposit(1, amt); // alice
        handler.deposit(2, amt); // bob
        assertGt(handler.okCalls(handler.deposit.selector), 0, "handler deposits all reverted: stateful results are vacuous");
        handler.yield(amt + 1);
        handler.warp(1 days);
        handler.redeem(1, 0, 1); // alice: mode 0 = full exit
        handler.withdraw(2, amt / 2 - ((amt / 2) % 8) + 3, 2); // bob: partial
        assertGt(
            handler.okCalls(handler.redeem.selector) + handler.okCalls(handler.withdraw.selector),
            0,
            "handler exits all reverted: stateful results are vacuous"
        );
    }

    // ------------------------------------------------------------------
    // Probe plumbing
    // ------------------------------------------------------------------

    modifier probe() {
        uint256 snap = vm.snapshotState();
        _;
        vm.revertToStateAndDelete(snap);
    }

    function _raw(uint256 id) internal view returns (uint256) {
        return uint256(keccak256(abi.encode(handler.entropy(), id)));
    }

    function _useMax(uint256 id) internal view returns (bool) {
        return (_raw(id) >> 128) % 3 == 0;
    }

    function _anyActor(uint256 id) internal view returns (address) {
        return handler.actorAt(_raw(id) % handler.actorCount());
    }

    /// @dev An actor holding shares, or address(0) if nobody does.
    function _holder(uint256 id) internal view returns (address) {
        uint256 n = handler.actorCount();
        uint256 start = _raw(id) % n;
        for (uint256 i; i < n; i++) {
            address a = handler.actorAt((start + i) % n);
            if (vault.balanceOf(a) > 0) return a;
        }
        return address(0);
    }

    /// @dev An actor that holds no shares (e.g. fully exited), else a fresh address.
    function _nonHolder(uint256 id) internal view returns (address) {
        uint256 n = handler.actorCount();
        for (uint256 i; i < n; i++) {
            address a = handler.actorAt(i);
            if (vault.balanceOf(a) == 0) return a;
        }
        return address(uint160(_raw(id)));
    }

    function _callers(uint256 id) internal view returns (address[3] memory c) {
        uint256 n = handler.actorCount();
        uint256 r = _raw(id);
        c[0] = handler.actorAt(r % n);
        c[1] = handler.actorAt((r >> 64) % n);
        c[2] = address(uint160(r >> 96));
    }

    // ==================================================================
    // C0x: views MUST NOT revert
    // ==================================================================

    function invariant_C01_totalAssetsMustNotRevert() public probe {
        _c01();
    }

    function invariant_C02_convertToSharesMustNotRevert() public probe {
        _c02(_raw(2));
    }

    function invariant_C03_convertToAssetsMustNotRevert() public probe {
        _c03(_raw(3));
    }

    function invariant_C04_maxDepositMustNotRevert() public probe {
        _c04(_anyActor(4), address(uint160(_raw(104))));
    }

    function invariant_C05_maxMintMustNotRevert() public probe {
        _c05(_anyActor(5), address(uint160(_raw(105))));
    }

    function invariant_C06_maxWithdrawMustNotRevert() public probe {
        _c06(_anyActor(6), address(uint160(_raw(106))));
    }

    function invariant_C07_maxRedeemMustNotRevert() public probe {
        _c07(_anyActor(7), address(uint160(_raw(107))));
    }

    // ==================================================================
    // C1x: preview vs action, exactness
    // ==================================================================

    function invariant_C10_previewDepositMustNotExceedDeposit() public probe {
        _c10(_anyActor(10), _raw(10));
    }

    function invariant_C11_depositIsExact() public probe {
        _c11(_anyActor(11), _raw(11));
    }

    function invariant_C12_previewMintMustNotBeLessThanMint() public probe {
        _c12(_anyActor(12), _raw(12));
    }

    function invariant_C13_mintIsExact() public probe {
        _c13(_anyActor(13), _raw(13));
    }

    function invariant_C14_previewWithdrawMustNotBeLessThanWithdraw() public probe {
        address u = _holder(14);
        if (u != address(0)) _c14(u, _raw(14));
    }

    function invariant_C15_withdrawIsExact() public probe {
        address u = _holder(15);
        if (u != address(0)) _c15(u, _raw(15));
    }

    function invariant_C16_previewRedeemMustNotExceedRedeem() public probe {
        address u = _holder(16);
        if (u != address(0)) _c16(u, _raw(16));
    }

    function invariant_C17_redeemIsExact() public probe {
        address u = _holder(17);
        if (u != address(0)) _c17(u, _raw(17));
    }

    // ==================================================================
    // C2x: max* accuracy
    // ==================================================================

    function invariant_C20_depositUpToMaxDepositMustNotRevert() public probe {
        _c20(_anyActor(20), _raw(20), _useMax(20));
    }

    function invariant_C21_mintUpToMaxMintMustNotRevert() public probe {
        _c21(_anyActor(21), _raw(21), _useMax(21));
    }

    function invariant_C22_withdrawUpToMaxWithdrawMustNotRevert() public probe {
        address u = _holder(22);
        if (u != address(0)) _c22(u, _raw(22), _useMax(22));
    }

    function invariant_C23_redeemUpToMaxRedeemMustNotRevert() public probe {
        address u = _holder(23);
        if (u != address(0)) _c23(u, _raw(23), _useMax(23));
    }

    function invariant_C24_maxWithdrawAndMaxRedeemZeroWithoutShares() public probe {
        _c24(_nonHolder(24));
    }

    function invariant_C25_maxDepositAndMaxMintIgnoreAssetBalance() public probe {
        _c25(_anyActor(25), _raw(25));
    }

    // ==================================================================
    // C3x: rounding
    // ==================================================================

    function invariant_C30_depositRedeemRoundTripNoProfit() public probe {
        _c30(_anyActor(30), _raw(30));
    }

    function invariant_C31_mintRedeemRoundTripNoProfit() public probe {
        _c31(_anyActor(31), _raw(31));
    }

    function invariant_C32_withdrawDepositRoundTripNoProfit() public probe {
        address u = _holder(32);
        if (u != address(0)) _c32(u, _raw(32));
    }

    function invariant_C33_redeemMintRoundTripNoProfit() public probe {
        address u = _holder(33);
        if (u != address(0)) _c33(u, _raw(33));
    }

    function invariant_C34_previewDepositNotAboveConvertToShares() public probe {
        _c34(_raw(34));
    }

    function invariant_C35_previewMintNotBelowConvertToAssets() public probe {
        _c35(_raw(35));
    }

    function invariant_C36_previewWithdrawNotBelowConvertToShares() public probe {
        _c36(_raw(36));
    }

    function invariant_C37_previewRedeemNotAboveConvertToAssets() public probe {
        _c37(_raw(37));
    }

    function invariant_C38_emptyVaultAssetsNotCapturedByNextDepositor() public probe {
        _c38(_anyActor(38), _raw(38));
    }

    // ==================================================================
    // C4x: caller independence
    // ==================================================================

    function invariant_C40_convertFunctionsIgnoreCaller() public probe {
        _c40(_raw(40), _callers(40));
    }

    function invariant_C41_previewFunctionsIgnoreCaller() public probe {
        _c41(_raw(41), _callers(41));
    }

    // ==================================================================
    // C5x: allowances
    // ==================================================================

    function invariant_C50_withdrawWithoutAllowanceMustRevert() public probe {
        address u = _holder(50);
        if (u != address(0)) _c50(u, _raw(50));
    }

    function invariant_C51_redeemWithoutAllowanceMustRevert() public probe {
        address u = _holder(51);
        if (u != address(0)) _c51(u, _raw(51));
    }

    function invariant_C52_withdrawSpendsAllowance() public probe {
        address u = _holder(52);
        if (u != address(0)) _c52(u, _raw(52), _raw(152));
    }

    function invariant_C53_redeemSpendsAllowance() public probe {
        address u = _holder(53);
        if (u != address(0)) _c53(u, _raw(53), _raw(153));
    }

    // ==================================================================
    // C6x: events
    // ==================================================================

    function invariant_C60_depositEmitsDepositEvent() public probe {
        _c60(_anyActor(60), _raw(60));
    }

    function invariant_C61_mintEmitsDepositEvent() public probe {
        _c61(_anyActor(61), _raw(61));
    }

    function invariant_C62_withdrawEmitsWithdrawEvent() public probe {
        address u = _holder(62);
        if (u != address(0)) _c62(u, _raw(62));
    }

    function invariant_C63_redeemEmitsWithdrawEvent() public probe {
        address u = _holder(63);
        if (u != address(0)) _c63(u, _raw(63));
    }

    // ==================================================================
    // E0x: economic invariants (phase 3)
    // ==================================================================

    function invariant_E01_actorBalancesChangeOnlyThroughOwnActions() public view {
        _noViolation("E01");
    }

    /// @dev Assets actors took out + what they can still claim never exceed what came in:
    ///      the seed, actor deposits, and value that arrived exogenously (yield, time).
    function invariant_E02_noValueCreated() public {
        (uint256 claims, bool ok) = handler.actorClaims();
        if (!ok) return; // convertToAssets reverting is reported by C03
        uint256 outflow = handler.ghostAssetsOut() + claims;
        uint256 inflow = seededAssets + handler.ghostAssetsIn() + handler.ghostExogenous();
        if (outflow > inflow + valueToleranceWei()) {
            emit log_named_uint("assets paid to actors", handler.ghostAssetsOut());
            emit log_named_uint("actors' remaining claims (convertToAssets)", claims);
            emit log_named_uint("seeded", seededAssets);
            emit log_named_uint("deposited by actors", handler.ghostAssetsIn());
            emit log_named_uint("exogenous value (yield, time)", handler.ghostExogenous());
            assertLe(outflow, inflow + valueToleranceWei(), "actors can extract more value than entered the vault");
        }
    }

    function invariant_E03_everyActorCanFullyExit() public probe {
        if (hasWithdrawalLimits()) vm.skip(true, "disabled by hasWithdrawalLimits()");
        _exitAll(EXIT_STUCK);
    }

    function invariant_E04_exitOrderDoesNotMatter() public probe {
        if (hasWithdrawalLimits()) vm.skip(true, "disabled by hasWithdrawalLimits()");
        _exitAll(EXIT_FAIR);
    }

    function invariant_E05_sharePriceOnlyDropsOnLoss() public {
        if (hasFees()) vm.skip(true, "disabled by hasFees()");
        _noViolation("E05");
    }

    function invariant_E06_entriesAndExitsMoveTotalAssetsTheRightWay() public view {
        _noViolation("E06");
    }

    function invariant_E07_noFreeSharesOrAssets() public view {
        _noViolation("E07");
    }

    function invariant_E08_supplyMovesExactlyByActionShares() public {
        if (hasFees()) vm.skip(true, "disabled by hasFees()");
        _noViolation("E08");
    }

    function _noViolation(string memory id) internal view {
        string memory v = handler.violation(id);
        assertEq(bytes(v).length, 0, v);
    }

    function invariant_E09_fullBalanceRedeemWorksOnFullExit() public probe {
        if (hasWithdrawalLimits()) vm.skip(true, "disabled by hasWithdrawalLimits()");
        _exitAll(EXIT_FULL_BALANCE);
    }

    uint8 internal constant EXIT_STUCK = 0; // E03: value stays stuck (High)
    uint8 internal constant EXIT_FAIR = 1; // E04: exit order matters (High)
    uint8 internal constant EXIT_FULL_BALANCE = 2; // E09: redeem(balanceOf) reverts, maxRedeem path leaves dust (Low)

    /// @dev Every actor exits, in an entropy-chosen order. An exit tries redeem(balanceOf) first; if that
    ///      reverts it falls back to redeem(maxRedeem) and measures the value left behind. An actor has
    ///      "exited" when what's left is worth <= valueToleranceWei().
    ///        EXIT_STUCK:        fails if any actor cannot exit (value stuck beyond tolerance).
    ///        EXIT_FAIR:         fails if an exited actor got less than its pre-run previewRedeem.
    ///        EXIT_FULL_BALANCE: fails if redeem(balanceOf) reverted although the maxRedeem path exited.
    ///      Failure messages don't name the actor: forge reports the message from the original run but
    ///      the trace from the shrunk replay, so the actor is shown in the trace logs instead.
    function _exitAll(uint8 mode) internal {
        uint256 n = handler.actorCount();
        uint256[] memory before = new uint256[](n);
        for (uint256 i; i < n; i++) {
            uint256 bal = vault.balanceOf(handler.actorAt(i));
            if (bal != 0) before[i] = _previewOr0(abi.encodeCall(vault.previewRedeem, (bal)));
        }
        uint256 start = _raw(70) % n;
        for (uint256 k; k < n; k++) {
            uint256 i = (start + k) % n;
            address a = handler.actorAt(i);
            uint256 bal = vault.balanceOf(a);
            if (bal == 0 || before[i] <= valueToleranceWei()) continue; // dust: may round to 0 and revert
            emit log_named_uint(string.concat("exit #", vm.toString(k + 1), " ", vm.getLabel(a), " redeems shares"), bal);

            (bool fullOk, bool exited, uint256 got, uint256 stuck) = _exitOne(a, bal);

            if (!exited) {
                if (mode == EXIT_STUCK) {
                    emit log_named_uint("value left after redeem(balanceOf) and redeem(maxRedeem)", stuck);
                    assertTrue(false, "an actor cannot fully exit: value stays stuck beyond valueToleranceWei()");
                }
                return; // later exits aren't meaningful; E03 reports this
            }
            if (mode == EXIT_FAIR && got + valueToleranceWei() < before[i]) {
                emit log_named_uint("previewRedeem before anyone exited", before[i]);
                emit log_named_uint("received", got);
                assertTrue(false, "an actor got less than its pre-run previewRedeem: exit order matters");
            }
            if (mode == EXIT_FULL_BALANCE && !fullOk) {
                emit log_named_uint("shares left after redeem(maxRedeem)", vault.balanceOf(a));
                emit log_named_uint("value of the shares left behind", stuck);
                assertTrue(false, "redeem(balanceOf) reverts on a full exit; only redeem(maxRedeem) works, leaving dust");
            }
        }
    }

    /// @return fullOk redeem(balanceOf) succeeded
    /// @return exited the actor got out, leaving at most valueToleranceWei() behind
    /// @return got assets received in total
    /// @return stuck value (convertToAssets) of the shares left behind
    function _exitOne(address a, uint256 bal) internal returns (bool fullOk, bool exited, uint256 got, uint256 stuck) {
        uint256 a0 = asset.balanceOf(a);
        vm.prank(a);
        try vault.redeem(bal, a, a) {
            return (true, true, asset.balanceOf(a) - a0, 0);
        } catch {}

        uint256 mr = _safe(abi.encodeCall(vault.maxRedeem, (a)));
        if (mr > bal) mr = bal;
        if (mr != 0) {
            vm.prank(a);
            try vault.redeem(mr, a, a) {} catch {}
        }
        uint256 left = vault.balanceOf(a);
        got = asset.balanceOf(a) - a0;
        if (left == 0) return (false, true, got, 0);
        (bool ok, uint256 v) = _view(abi.encodeCall(vault.convertToAssets, (left)));
        stuck = ok ? v : type(uint256).max;
        exited = stuck <= valueToleranceWei();
    }
}
