// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {CommonBase} from "forge-std/Base.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

/// @notice Callbacks into the suite, so the handler uses the adapter's (possibly overridden) hooks.
interface IKitHooks {
    function kitFund(address user, uint256 amount) external;
    function kitYield(uint256 amount) external;
    function kitLoss(uint256 amount) external returns (bool supported);
}

/// @title ERC4626Handler
/// @notice Drives the vault through random multi-actor histories for the stateful suite:
///         deposits, mints, withdrawals and redemptions (own or via an approved actor), share
///         transfers, yield, losses and time passing. Amounts are biased toward the edges where
///         vault bugs live: dust, exact max* values (full exits), and large positions.
///
///         Phase 3: every action is bracketed by a snapshot of the system (supply, assets, share
///         price, every actor's balances, total actor claims). Per-action economic invariants
///         (E01, E05–E08) are checked against the before/after pair and the first violation of each
///         is recorded in `violation[id]`; the suite's invariants assert those are empty.
///         Ghost totals feed the global value-conservation invariant (E02).
/// @dev Vault calls are wrapped in try/catch so a legitimate revert never aborts the sequence;
///      whether a revert was legitimate is judged by the C2x probes, not here.
///      Every successful action emits a human-readable `log`, which forge replays for the
///      shrunk failing sequence, giving the report an action trace.
contract ERC4626Handler is CommonBase, StdUtils {
    event log(string);

    enum Kind {
        Deposit,
        Mint,
        Withdraw,
        Redeem,
        Transfer,
        Exogenous, // yield, time passing: no actor acts
        Loss
    }

    struct Snap {
        uint256 supply;
        uint256 assets;
        bool assetsOk;
        uint256 price;
        bool priceOk;
        uint256 claims;
        bool claimsOk;
        uint256[] shares;
        uint256[] tokens;
    }

    IERC4626 public immutable vault;
    IERC20 public immutable asset;
    IKitHooks internal immutable hooks;
    uint256 internal immutable unit;
    uint256 internal immutable maxAssets;
    uint256 internal immutable priceUnit;

    address[] internal actors;
    string[] internal names;

    /// @notice Mixed from every call's inputs; probes derive their amounts from it.
    uint256 public entropy;

    // Ghost accounting
    uint256 public ghostAssetsIn; // assets actually pulled from actors by deposit/mint
    uint256 public ghostAssetsOut; // assets actually paid to actors by withdraw/redeem
    uint256 public ghostExogenous; // increase in totalAssets during yield / time steps (no actor acts)
    uint256 public ghostYield; // nominal yield injected
    uint256 public ghostLoss; // nominal loss applied
    mapping(bytes4 => uint256) public okCalls;

    /// @notice First violation message per economic-invariant ID ("E01", "E05", ...); empty if none.
    mapping(string => string) public violation;

    constructor(
        IERC4626 vault_,
        IKitHooks hooks_,
        address[] memory actors_,
        string[] memory names_,
        uint8 assetDecimals,
        uint256 maxAssets_
    ) {
        vault = vault_;
        asset = IERC20(vault_.asset());
        hooks = hooks_;
        actors = actors_;
        names = names_;
        unit = 10 ** assetDecimals;
        maxAssets = maxAssets_;
        (bool ok, bytes memory d) = address(vault_).staticcall(abi.encodeWithSignature("decimals()"));
        uint256 vd = ok && d.length >= 32 ? abi.decode(d, (uint8)) : 18;
        priceUnit = 10 ** (vd + 6); // extra precision for the share-price measurement
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function actorAt(uint256 i) external view returns (address) {
        return actors[i];
    }

    /// @notice Sum over actors of convertToAssets(balance); ok=false if any call reverts.
    function actorClaims() public view returns (uint256 total, bool ok) {
        for (uint256 i; i < actors.length; i++) {
            uint256 b = vault.balanceOf(actors[i]);
            if (b == 0) continue;
            (bool k, uint256 v) = _view(abi.encodeCall(vault.convertToAssets, (b)));
            if (!k) return (0, false);
            total += v;
        }
        return (total, true);
    }

    modifier mix(uint256 a, uint256 b, uint256 c) {
        entropy = uint256(keccak256(abi.encode(entropy, msg.sig, a, b, c)));
        _;
    }

    // ------------------------------------------------------------------
    // Actions
    // ------------------------------------------------------------------

    function deposit(uint256 actorSeed, uint256 amount) external mix(actorSeed, amount, 0) {
        (uint256 iu, address u, string memory n) = _actor(actorSeed);
        uint256 a = _amount(amount, _min(_safe(abi.encodeCall(vault.maxDeposit, (u))), maxAssets));
        if (a == 0) return;
        _fundAndApprove(u, a);
        Snap memory pre = _snap();
        vm.prank(u);
        try vault.deposit(a, u) returns (uint256 s) {
            uint256 pulled = _sub0(pre.tokens[iu], asset.balanceOf(u));
            ghostAssetsIn += pulled;
            _ok(string.concat(n, " deposit ", vm.toString(a), " assets -> ", vm.toString(s), " shares"));
            _checkAction(pre, Kind.Deposit, iu, iu, s, pulled);
        } catch {}
    }

    function mint(uint256 actorSeed, uint256 shares) external mix(actorSeed, shares, 0) {
        (uint256 iu, address u, string memory n) = _actor(actorSeed);
        uint256 maxS = _min(_safe(abi.encodeCall(vault.maxMint, (u))), _sharesFor(maxAssets));
        uint256 s = _amount(shares, maxS);
        if (s == 0) return;
        (bool okP, uint256 need) = _view(abi.encodeCall(vault.previewMint, (s)));
        if (!okP || need > type(uint256).max / 4) return;
        _fundAndApprove(u, need * 2 + 1);
        Snap memory pre = _snap();
        vm.prank(u);
        try vault.mint(s, u) returns (uint256 a) {
            uint256 pulled = _sub0(pre.tokens[iu], asset.balanceOf(u));
            ghostAssetsIn += pulled;
            _ok(string.concat(n, " mint ", vm.toString(s), " shares <- ", vm.toString(a), " assets"));
            _checkAction(pre, Kind.Mint, iu, iu, s, pulled);
        } catch {}
    }

    function withdraw(uint256 actorSeed, uint256 amount, uint256 receiverSeed)
        external
        mix(actorSeed, amount, receiverSeed)
    {
        (uint256 iu, address u, string memory n) = _actor(actorSeed);
        (uint256 ir, address r,) = _actor(receiverSeed);
        uint256 a = _exitAmount(amount, _safe(abi.encodeCall(vault.maxWithdraw, (u))));
        if (a == 0) return;
        Snap memory pre = _snap();
        vm.prank(u);
        try vault.withdraw(a, r, u) returns (uint256 s) {
            ghostAssetsOut += _sub0(asset.balanceOf(r), pre.tokens[ir]);
            _ok(string.concat(n, " withdraw ", vm.toString(a), " assets (burned ", vm.toString(s), " shares)"));
            _checkAction(pre, Kind.Withdraw, iu, ir, s, a);
        } catch {}
    }

    function redeem(uint256 actorSeed, uint256 shares, uint256 receiverSeed)
        external
        mix(actorSeed, shares, receiverSeed)
    {
        (uint256 iu, address u, string memory n) = _actor(actorSeed);
        (uint256 ir, address r,) = _actor(receiverSeed);
        uint256 s = _exitAmount(shares, _safe(abi.encodeCall(vault.maxRedeem, (u))));
        if (s == 0) return;
        Snap memory pre = _snap();
        vm.prank(u);
        try vault.redeem(s, r, u) returns (uint256 a) {
            ghostAssetsOut += _sub0(asset.balanceOf(r), pre.tokens[ir]);
            _ok(string.concat(n, " redeem ", vm.toString(s), " shares -> ", vm.toString(a), " assets"));
            _checkAction(pre, Kind.Redeem, iu, ir, s, a);
        } catch {}
    }

    /// @notice Owner approves another actor for exactly the shares needed; that actor withdraws.
    function withdrawAsSpender(uint256 ownerSeed, uint256 spenderSeed, uint256 amount)
        external
        mix(ownerSeed, spenderSeed, amount)
    {
        (uint256 io, address o, string memory on) = _actor(ownerSeed);
        (uint256 isp, address sp, string memory sn) = _actor(spenderSeed);
        if (o == sp) return;
        uint256 a = _exitAmount(amount, _safe(abi.encodeCall(vault.maxWithdraw, (o))));
        if (a == 0) return;
        (bool okP, uint256 need) = _view(abi.encodeCall(vault.previewWithdraw, (a)));
        if (!okP) return;
        vm.prank(o);
        vault.approve(sp, need);
        Snap memory pre = _snap();
        vm.prank(sp);
        try vault.withdraw(a, sp, o) returns (uint256 s) {
            ghostAssetsOut += _sub0(asset.balanceOf(sp), pre.tokens[isp]);
            _ok(string.concat(sn, " withdraw ", vm.toString(a), " assets from ", on, " (approved)"));
            _checkAction(pre, Kind.Withdraw, io, isp, s, a);
        } catch {}
    }

    function redeemAsSpender(uint256 ownerSeed, uint256 spenderSeed, uint256 shares)
        external
        mix(ownerSeed, spenderSeed, shares)
    {
        (uint256 io, address o, string memory on) = _actor(ownerSeed);
        (uint256 isp, address sp, string memory sn) = _actor(spenderSeed);
        if (o == sp) return;
        uint256 s = _exitAmount(shares, _safe(abi.encodeCall(vault.maxRedeem, (o))));
        if (s == 0) return;
        vm.prank(o);
        vault.approve(sp, s);
        Snap memory pre = _snap();
        vm.prank(sp);
        try vault.redeem(s, sp, o) returns (uint256 a) {
            ghostAssetsOut += _sub0(asset.balanceOf(sp), pre.tokens[isp]);
            _ok(string.concat(sn, " redeem ", vm.toString(s), " shares of ", on, " (approved)"));
            _checkAction(pre, Kind.Redeem, io, isp, s, a);
        } catch {}
    }

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 shares) external mix(fromSeed, toSeed, shares) {
        (uint256 iF, address f, string memory fn) = _actor(fromSeed);
        (uint256 iT, address t, string memory tn) = _actor(toSeed);
        uint256 s = _exitAmount(shares, vault.balanceOf(f));
        if (s == 0 || f == t) return;
        Snap memory pre = _snap();
        vm.prank(f);
        try vault.transfer(t, s) {
            _ok(string.concat(fn, " transfer ", vm.toString(s), " shares to ", tn));
            _checkAction(pre, Kind.Transfer, iF, iT, s, 0);
        } catch {}
    }

    function yield(uint256 amount) external mix(amount, 0, 0) {
        uint256 ta = _safe(abi.encodeCall(vault.totalAssets, ()));
        uint256 a = amount % 5 == 0 ? bound(amount, 1, 1000) : bound(amount, 1, ta / 2 + unit);
        Snap memory pre = _snap();
        hooks.kitYield(a);
        ghostYield += a;
        _ok(string.concat("yield +", vm.toString(a), " assets"));
        _checkAction(pre, Kind.Exogenous, type(uint256).max, type(uint256).max, 0, 0);
    }

    function loss(uint256 amount) external mix(amount, 0, 0) {
        uint256 ta = _safe(abi.encodeCall(vault.totalAssets, ()));
        if (ta == 0) return;
        uint256 a = amount % 5 == 0 ? bound(amount, 1, _min(1000, ta)) : bound(amount, 1, ta / 2 + 1);
        Snap memory pre = _snap();
        if (!hooks.kitLoss(a)) return;
        ghostLoss += a;
        _ok(string.concat("loss -", vm.toString(a), " assets"));
        _checkAction(pre, Kind.Loss, type(uint256).max, type(uint256).max, 0, 0);
    }

    function warp(uint256 secs) external mix(secs, 0, 0) {
        secs = bound(secs, 1 hours, 30 days);
        Snap memory pre = _snap();
        vm.warp(block.timestamp + secs);
        vm.roll(block.number + secs / 12);
        _ok(string.concat("time +", vm.toString(secs / 1 hours), "h"));
        _checkAction(pre, Kind.Exogenous, type(uint256).max, type(uint256).max, 0, 0);
    }

    // ------------------------------------------------------------------
    // Phase 3: per-action economic checks
    // ------------------------------------------------------------------

    function _snap() internal view returns (Snap memory s) {
        s.supply = vault.totalSupply();
        (s.assetsOk, s.assets) = _view(abi.encodeCall(vault.totalAssets, ()));
        (s.priceOk, s.price) = _view(abi.encodeCall(vault.convertToAssets, (priceUnit)));
        (s.claims, s.claimsOk) = actorClaims();
        s.shares = new uint256[](actors.length);
        s.tokens = new uint256[](actors.length);
        for (uint256 i; i < actors.length; i++) {
            s.shares[i] = vault.balanceOf(actors[i]);
            s.tokens[i] = asset.balanceOf(actors[i]);
        }
    }

    /// @param a1 primary actor index (owner / depositor / sender), max = none
    /// @param a2 secondary actor index (receiver / spender / transfer recipient), max = none
    /// @param shares shares the action reports minted / burned / transferred
    /// @param assets assets pulled (deposit, mint) or requested out (withdraw, redeem)
    function _checkAction(Snap memory pre, Kind k, uint256 a1, uint256 a2, uint256 shares, uint256 assets) internal {
        Snap memory post = _snap();

        // E01: actors not party to the action keep their shares and assets.
        for (uint256 i; i < actors.length; i++) {
            if (i == a1 || i == a2) continue;
            if (post.shares[i] != pre.shares[i]) {
                _flag("E01", string.concat(names[i], "'s share balance changed by an action they were not part of"));
            }
            if (post.tokens[i] != pre.tokens[i]) {
                _flag("E01", string.concat(names[i], "'s asset balance changed by an action they were not part of"));
            }
        }

        // Exogenous value (yield, time) is an inflow for E02. Measured on totalAssets, not on actor
        // claims, so value arriving while nobody holds shares still counts (that case is C38's finding).
        if (k == Kind.Exogenous) {
            if (pre.assetsOk && post.assetsOk) {
                if (post.assets > pre.assets) ghostExogenous += post.assets - pre.assets;
            } else if (pre.claimsOk && post.claimsOk && post.claims > pre.claims) {
                ghostExogenous += post.claims - pre.claims;
            }
        }

        // E05: share price never drops except through a loss (ignores empty-supply resets).
        if (
            k != Kind.Loss && pre.priceOk && post.priceOk && pre.supply != 0 && post.supply != 0
                && post.price < pre.price
        ) {
            _flag(
                "E05",
                string.concat(
                    "share price dropped without a loss: ", vm.toString(pre.price), " -> ", vm.toString(post.price),
                    " assets per 1e6 shares-units"
                )
            );
        }

        bool entry = k == Kind.Deposit || k == Kind.Mint;
        bool exit = k == Kind.Withdraw || k == Kind.Redeem;

        // E06: entries never shrink totalAssets; exits never grow it. (Supply moves are E08's job,
        // since fee-share mints can legitimately move supply against the action.)
        if (pre.assetsOk && post.assetsOk) {
            if (entry && post.assets < pre.assets) {
                _flag("E06", string.concat("deposit/mint decreased totalAssets: ", vm.toString(pre.assets), " -> ", vm.toString(post.assets)));
            }
            if (exit && post.assets > pre.assets) {
                _flag("E06", string.concat("withdraw/redeem increased totalAssets: ", vm.toString(pre.assets), " -> ", vm.toString(post.assets)));
            }
        }

        // E07: no free shares in, no free assets out.
        if (k == Kind.Mint && shares > 0 && assets == 0) {
            _flag("E07", string.concat("mint gave ", vm.toString(shares), " shares for 0 assets"));
        }
        if (k == Kind.Withdraw && assets > 0 && a1 < actors.length && post.shares[a1] >= pre.shares[a1]) {
            _flag("E07", string.concat("withdraw paid ", vm.toString(assets), " assets without burning shares"));
        }

        // E08: totalSupply moves exactly by the shares the action reports.
        int256 dSupply = int256(post.supply) - int256(pre.supply);
        int256 expected = entry ? int256(shares) : exit ? -int256(shares) : int256(0);
        if (dSupply != expected) {
            _flag(
                "E08",
                string.concat(
                    "totalSupply changed by ", vm.toString(dSupply), ", action accounts for ", vm.toString(expected)
                )
            );
        }
    }

    function _flag(string memory id, string memory message) internal {
        if (bytes(violation[id]).length != 0) return;
        violation[id] = message;
        emit log(string.concat("  !! ", id, ": ", message));
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _ok(string memory line) internal {
        okCalls[msg.sig]++;
        emit log(line);
    }

    function _actor(uint256 seed) internal view returns (uint256 i, address a, string memory n) {
        i = seed % actors.length;
        return (i, actors[i], names[i]);
    }

    /// @dev Entry amounts: 1/8 dust, 1/8 exactly `limit`, rest uniform.
    function _amount(uint256 raw, uint256 limit) internal pure returns (uint256) {
        if (limit == 0) return 0;
        uint256 mode = raw % 8;
        if (mode == 0) return bound(raw, 1, _min(1000, limit));
        if (mode == 1) return limit;
        return bound(raw, 1, limit);
    }

    /// @dev Exit amounts: 1/4 exactly `limit` (full exit), 1/8 dust, rest uniform.
    function _exitAmount(uint256 raw, uint256 limit) internal pure returns (uint256) {
        if (limit == 0) return 0;
        uint256 mode = raw % 8;
        if (mode < 2) return limit;
        if (mode == 2) return bound(raw, 1, _min(1000, limit));
        return bound(raw, 1, limit);
    }

    function _fundAndApprove(address u, uint256 amount) internal {
        hooks.kitFund(u, amount);
        vm.prank(u);
        _call(address(asset), abi.encodeCall(IERC20.approve, (address(vault), 0)));
        vm.prank(u);
        _call(address(asset), abi.encodeCall(IERC20.approve, (address(vault), type(uint256).max)));
    }

    function _sharesFor(uint256 assets) internal view returns (uint256) {
        (bool ok, uint256 s) = _view(abi.encodeCall(vault.convertToShares, (assets)));
        return ok && s != 0 ? s : assets;
    }

    function _view(bytes memory data) internal view returns (bool ok, uint256 value) {
        bytes memory ret;
        (ok, ret) = address(vault).staticcall(data);
        if (!ok || ret.length < 32) return (false, 0);
        value = abi.decode(ret, (uint256));
    }

    function _safe(bytes memory data) internal view returns (uint256) {
        (bool ok, uint256 v) = _view(data);
        return ok ? v : 0;
    }

    function _sub0(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : 0;
    }

    function _call(address target, bytes memory data) internal {
        (bool ok, bytes memory ret) = target.call(data);
        require(ok && (ret.length == 0 || abi.decode(ret, (bool))), "ERC4626Handler: token call failed");
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}
