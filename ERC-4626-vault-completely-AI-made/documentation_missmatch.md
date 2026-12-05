# Tidewater Vault: documentation vs. code mismatches

**Scope:** every claim in `README.md` (unchanged since the initial commit `cbc69b6`), checked against
`src/TidewaterVault.sol`, `src/strategies/LendingPoolStrategy.sol`, `src/interfaces/IStrategy.sol` and `script/Deploy.s.sol`.
**Method:** I read the README line by line and traced each claim through the code. A claim counts as a mismatch only
if a test reproduces it. The PoC suite is in the appendix: 8 tests, 8 pass.

| ID | README claim | What the code does | Severity |
|---|---|---|---|
| DM-01 | `max*` "never revert" (line 50) | All four `max*` functions revert if `strategy.totalAssets()` reverts | Low / Informational |
| DM-02 | "Shares always have 18 decimals", `decimalsOffset = 18 - assetDecimals` (lines 36–37) | Assets with more than 18 decimals get offset 0, so share decimals = asset decimals | Informational |
| DM-03 | "views never overflow-revert" (line 67) | `maxMint`, and therefore `mint()`, overflow-revert when the finite deposit cap is above ~1.16e65 (assets with fewer than 18 decimals) | Informational |

---

## DM-01: `max*` functions revert when `strategy.totalAssets()` reverts

**README, line 50:**
> `maxWithdraw`/`maxRedeem` include balance and liquidity | `min(owner balance, idle + strategy.maxWithdraw())`; the
> strategy call is in `try/catch` so these never revert.

**Code:** only `strategy.maxWithdraw()` is wrapped in `try/catch` (`_availableLiquidity`, `TidewaterVault.sol:703`).
Before getting there, every `max*` function calls `strategy.totalAssets()` with no `try/catch`:

```solidity
// maxWithdraw / maxRedeem / maxMint  (TidewaterVault.sol:263, 270, 256)
(uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();   // -> totalAssets() -> s.totalAssets()
// maxDeposit                        (TidewaterVault.sol:250)
return _remainingCap(totalAssets());                                  // -> s.totalAssets()
```

So if the strategy's `totalAssets()` reverts, all four of `maxDeposit`, `maxMint`, `maxWithdraw` and `maxRedeem` revert.
That covers `maxDeposit` and `maxMint` as well as the two functions line 50 names. The only exception is while the vault
is paused, because `if (paused()) return 0;` runs before anything touches the strategy.

**The README contradicts itself.** Line 66 says: "If `strategy.totalAssets()` reverts, the vault's accounting views
revert too. This is deliberate." Line 50 says the limit functions never revert. Both can't hold, and the code follows
line 66.

**Why it matters:**
- EIP-4626 says the `max*` functions "MUST NOT revert". Routers, aggregators and front ends call `maxWithdraw` and
  `maxRedeem` to decide whether an exit is possible, and expect 0 rather than a revert.
- The reason line 66 gives for reverting ("reporting 0 would let someone mint shares at a fake low price") applies to
  pricing (`convert*`, `preview*`, the actions). It doesn't apply to limits. A `max*` that returns 0 can't be used to
  mint cheaply.

**Reachability:** `IStrategy.totalAssets()` is specified as "MUST NOT revert". The shipped `LendingPoolStrategy` only
does `pool.balanceOf(...)`, which doesn't revert in the mock. So this needs a strategy that breaks its own spec, or a
real pool that reverts on `balanceOf`, for example while it is paused or mid-upgrade. Hence Low / Informational.

**PoC:**
- `test_maxFunctions_revertWhenStrategyTotalAssetsReverts`: all four `max*` revert with the strategy's error.
- `test_maxFunctions_returnZeroWhenPausedEvenIfStrategyBroken` is a control: while paused, all four return 0.
- `test_maxWithdraw_survivesWhenOnlyStrategyMaxWithdrawReverts` is a control: the `try/catch` that line 50 refers to
  works as described. The gap is only the `totalAssets()` call.

**Recommendation:** in the `max*` paths, wrap the total-assets read in `try/catch` and return 0 on failure. Keep the
reverting behaviour for `convert*`, `preview*` and the actions. Or, if the team prefers the current behaviour, correct
line 50 to say the `max*` functions revert when `strategy.totalAssets()` reverts.

---

## DM-02: shares don't always have 18 decimals

**README, lines 36–37:**
> `decimalsOffset = 18 - assetDecimals`. Shares always have 18 decimals.

**Code (`TidewaterVault.sol:177`, `:199`):**

```solidity
_decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;
...
return _underlyingDecimals + _decimalsOffset;
```

For an asset with more than 18 decimals the offset is 0, and share decimals equal the asset's decimals: 24 for a
24-decimal token. Read literally, the README formula would underflow for such an asset. The in-code NatSpec
(`TidewaterVault.sol:24–25`) is correct ("Shares have 18 decimals for any asset with <= 18 decimals"). Only the README
is wrong.

**Related:** with offset 0, which covers assets with 18 decimals or more, the vault has a single virtual share. The
README's blanket statement that virtual shares make first-depositor attacks unprofitable is technically still true,
because the attacker loses at least what the victim loses. Rounding-to-zero deposits are still possible, though. See
**F-02** in `audit_findings.md`.

**PoC:** `test_shareDecimals_assetWith24Decimals` gives share decimals = 24.

**Recommendation:** change the README to "`decimalsOffset = max(0, 18 - assetDecimals)`. Shares have 18 decimals for
assets with ≤ 18 decimals, otherwise the asset's decimals". Or reject assets with more than 18 decimals in the
constructor.

---

## DM-03: `maxMint` and `mint()` overflow-revert with a very large finite cap

**README, line 67:**
> Pending fee shares are capped so supply + virtual shares always fit in a uint256, so views never overflow-revert.

**Code:** only `type(uint256).max` is treated as "uncapped" (`TidewaterVault.sol:648`, `:657`). For any other cap,
`_maxMint` converts the whole remaining cap into shares:

```solidity
return _convertToSharesWithTotals(remaining, newTotalSupply, newTotalAssets, Math.Rounding.Floor);
//  = remaining.mulDiv(supply + 10**offset, totalAssets + 1)   -> Math.mulDiv reverts if the result > 2^256-1
```

For a 6-decimal asset, shares per asset unit are about 1e12. Any cap above `type(uint256).max / 1e12`, which is about
1.16e65 base units, makes `maxMint` overflow. Values an owner might pick to mean "effectively uncapped" trigger it, such
as `type(uint256).max - 1` or `2**255`.

**Consequences:**
- `maxMint()` reverts, which breaks EIP-4626's "MUST NOT revert".
- The `mint()` action calls the same `_maxMint` (`TidewaterVault.sol:358`), so **`mint()` reverts for every user and
  every amount, including 1 share**, while `deposit()` keeps working.

**Reachability:**
- Only an owner-chosen cap triggers it. Realistic caps, such as `type(uint128).max`, are far below the threshold.
- Assets with 18 decimals or more (offset 0) aren't affected, because the share/asset ratio stays around 1.
- The a16z compliance suite doesn't catch it because it runs with `_unlimitedAmount = false`, and the unit tests only use
  `type(uint256).max` or small caps.

**PoC:**
- `test_maxMint_overflowsWithHugeFiniteCap`: `maxDeposit` works and `maxMint` reverts.
- `test_maxMint_overflowThreshold`: the cap `type(uint256).max / 1e12` works and one wei more reverts.
- `test_mintAction_revertsWithHugeFiniteCap_depositWorks`: `deposit` succeeds and `mint(1)` reverts.
- `test_maxMint_noOverflowFor18Decimals` is a control: the same cap is fine for an 18-decimal asset.

**Recommendation:** saturate in `_maxMint`, for example
`if (remaining > type(uint256).max / (newTotalSupply + 10 ** _decimalsOffset)) return type(uint256).max;` (or the
exact `Math.tryMul` equivalent). Or bound `depositCap` in the constructor and `setDepositCap`, or document the limit.
Apart from this, the claim holds: every other view either works on real token amounts or is exempt as an
"unreasonably large input" (`convert*` and `preview*`).

---

## Claims that were checked and hold

| README | Claim | Result |
|---|---|---|
| 4, 9 | Keeper moves idle → strategy; funds are pulled from the strategy on withdraw | ✅ `allocate`, `_ensureIdle`. The diagram's "idle buffer" is just the label for the vault's idle balance, not a promised minimum reserve, so I don't report it as a mismatch. |
| 17 | Full ERC-4626 written here, uses OZ `ERC20`, `Ownable2Step`, `Pausable`, `ReentrancyGuard` | ✅ |
| 18 | Only the vault can call strategy `deposit`/`withdraw` | ✅ `onlyVault` |
| 21 | Mock pool: linear APR index, simulated borrows | ✅ |
| 28–31 | Role table | ✅ Owner passes `onlyKeeper`, `onlyGuardian` and `onlyKeeperOrGuardian`; only the owner can `unpause`; `accrueFee` is open to anyone |
| 35 | `totalAssets = idle + strategy.totalAssets()` | ✅ |
| 36 | Share price `(totalAssets + 1) / (totalSupply + 10**offset)` | ✅ (offset formula: see DM-02) |
| 38 | Fee default 10%, max 20% | ✅ The 10% default comes from `Deploy.s.sol` (`PERFORMANCE_FEE_BPS` default 1 000), not the contract; the 20% max is enforced in the constructor and setter |
| 39 | `fee × yield` worth of shares minted to `feeRecipient` | ✅ Algebraically exact: shares priced at `TA − feeAssets` are worth exactly `feeAssets` once minted (rounded down) |
| 40, 48 | Views simulate accrual, so previews are exact | ✅ Views use `totalSupply() + feeShares` and the same `totalAssets`, which is exactly the state actions see after `_accrueFee()` |
| 46 | `convert*` "ignore … fees" | ✅ in the EIP sense: there are no entry/exit fees. They do include the pending performance fee, as the "post-fee totals" wording on the same line says (same as MetaMorpho) |
| 47 | Preview rounding directions | ✅ |
| 49 | `maxDeposit`/`maxMint` honour cap and pause; `type(uint256).max` when uncapped; `previewMint(maxMint) ≤ remaining` | ✅ (overflow edge: see DM-03) |
| 51 | All four `max*` return 0 while paused | ✅ |
| 52 | Each action checks against the same max it reports | ✅ Same internal functions, same post-accrual totals. When paused, actions revert with `EnforcedPause` rather than `ERC4626ExceededMax*`, which is harmless |
| 53 | Third-party withdraw/redeem spends share allowance | ✅ |
| 54 | `Deposit`/`Withdraw` events with exact args | ✅ |
| 55 | `decimals ≥ asset decimals` | ✅ |
| 57–58 | a16z suite run twice: all idle, and half allocated | ✅ `TidewaterVaultComplianceTest` and `TidewaterVaultWithStrategyComplianceTest` (`allocate(idle / 2)`) |
| 62 | No high-water mark | ✅ (applies when a checkpoint lands during the loss, which any interaction does) |
| 63 | Donations count as yield and are charged the fee | ✅ Every path that resets the checkpoint (`allocate`, `deallocate`, `setStrategy`) accrues first |
| 64 | Fee-on-transfer and rebasing tokens unsupported | ✅ (stated limitation) |
| 65 | Pause blocks deposit/mint/withdraw/redeem/`allocate`; `deallocate` still works | ✅ |
| 66 | `totalAssets` trusts the strategy; accounting views revert | ✅ (but contradicts line 50: see DM-01) |
| 67 | Pending fee shares capped so supply + virtual shares fit; deposits over ~1e65 still revert | ✅ (except `maxMint`: see DM-03) |
| 68 | Fee recipient balance moves during other users' actions | ✅ |
| 74 | `forge test`: 75 tests | ✅ for the original repo: 23 unit + 26 × 2 compliance, all pass. Audit test files added later raise the count |
| 77 | Deploy env vars | ✅ |

---

## Appendix: PoC (`test/DocumentationMismatch.t.sol`)

Run with `forge test --match-path test/DocumentationMismatch.t.sol -vv`. All 8 tests pass against the current code. A
passing test means the mismatch exists, or for the controls, that the documented behaviour holds.

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TidewaterVault} from "../src/TidewaterVault.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// Strategy whose totalAssets()/maxWithdraw() can be switched to revert.
contract BrokenStrategy is IStrategy {
    address public asset;
    address public vault;
    bool public broken;

    constructor(address a, address v) {
        asset = a;
        vault = v;
    }

    function breakIt() external {
        broken = true;
    }

    function totalAssets() external view returns (uint256) {
        require(!broken, "strategy down");
        return 0;
    }

    function maxWithdraw() external view returns (uint256) {
        require(!broken, "strategy down");
        return 0;
    }

    function deposit(uint256) external {}
    function withdraw(uint256, address) external {}
}

/// Strategy where only maxWithdraw() reverts (the call README line 50 refers to).
contract HalfBrokenStrategy is IStrategy {
    address public asset;
    address public vault;

    constructor(address a, address v) {
        asset = a;
        vault = v;
    }

    function totalAssets() external pure returns (uint256) {
        return 0;
    }

    function maxWithdraw() external pure returns (uint256) {
        revert("maxWithdraw down");
    }

    function deposit(uint256) external {}
    function withdraw(uint256, address) external {}
}

contract DocumentationMismatchTest is Test {
    address owner = makeAddr("owner");
    address treasury = makeAddr("treasury");
    address alice = makeAddr("alice");

    function _usdcVault(uint256 cap) internal returns (MockERC20 usdc, TidewaterVault v) {
        usdc = new MockERC20("USDC", "USDC", 6);
        v = new TidewaterVault(IERC20(address(usdc)), "v", "v", owner, treasury, 1_000, cap);
    }

    function _deposit(MockERC20 t, TidewaterVault v, uint256 amount) internal {
        t.mint(alice, amount);
        vm.startPrank(alice);
        t.approve(address(v), type(uint256).max);
        v.deposit(amount, alice);
        vm.stopPrank();
    }

    /*////////////////////////////// DM-01 //////////////////////////////*/

    function test_maxFunctions_revertWhenStrategyTotalAssetsReverts() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max);
        BrokenStrategy s = new BrokenStrategy(address(usdc), address(v));
        vm.prank(owner);
        v.setStrategy(s);
        _deposit(usdc, v, 1e6);

        s.breakIt();

        vm.expectRevert(bytes("strategy down"));
        v.maxWithdraw(alice);
        vm.expectRevert(bytes("strategy down"));
        v.maxRedeem(alice);
        vm.expectRevert(bytes("strategy down"));
        v.maxDeposit(alice);
        vm.expectRevert(bytes("strategy down"));
        v.maxMint(alice);
    }

    /// Control: pause short-circuits to 0 before the strategy is touched.
    function test_maxFunctions_returnZeroWhenPausedEvenIfStrategyBroken() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max);
        BrokenStrategy s = new BrokenStrategy(address(usdc), address(v));
        vm.prank(owner);
        v.setStrategy(s);
        s.breakIt();
        vm.prank(owner);
        v.pause();

        assertEq(v.maxWithdraw(alice), 0);
        assertEq(v.maxRedeem(alice), 0);
        assertEq(v.maxDeposit(alice), 0);
        assertEq(v.maxMint(alice), 0);
    }

    /// Control: the try/catch around strategy.maxWithdraw() works as documented.
    function test_maxWithdraw_survivesWhenOnlyStrategyMaxWithdrawReverts() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max);
        HalfBrokenStrategy s = new HalfBrokenStrategy(address(usdc), address(v));
        vm.prank(owner);
        v.setStrategy(s);
        _deposit(usdc, v, 1e6);

        assertEq(v.maxWithdraw(alice), 1e6); // idle only, no revert
    }

    /*////////////////////////////// DM-02 //////////////////////////////*/

    function test_shareDecimals_assetWith24Decimals() public {
        MockERC20 t = new MockERC20("T", "T", 24);
        TidewaterVault v =
            new TidewaterVault(IERC20(address(t)), "v", "v", owner, treasury, 1_000, type(uint256).max);
        emit log_named_uint("share decimals", v.decimals());
        assertEq(v.decimals(), 24); // README: "Shares always have 18 decimals"
    }

    /*////////////////////////////// DM-03 //////////////////////////////*/

    function test_maxMint_overflowsWithHugeFiniteCap() public {
        (, TidewaterVault v) = _usdcVault(type(uint256).max - 1);
        v.maxDeposit(alice); // fine
        vm.expectRevert(); // Math.mulDiv overflow
        v.maxMint(alice);
    }

    function test_maxMint_overflowThreshold() public {
        uint256 cap = type(uint256).max / 1e12;
        (, TidewaterVault v) = _usdcVault(cap);
        v.maxMint(alice); // largest safe cap
        vm.prank(owner);
        v.setDepositCap(cap + 1);
        vm.expectRevert();
        v.maxMint(alice);
        emit log_named_uint("first overflowing cap", cap + 1);
    }

    function test_mintAction_revertsWithHugeFiniteCap_depositWorks() public {
        (MockERC20 usdc, TidewaterVault v) = _usdcVault(type(uint256).max - 1);
        _deposit(usdc, v, 1e6); // deposit works
        usdc.mint(alice, 1e6);
        vm.prank(alice);
        vm.expectRevert(); // overflow inside _maxMint
        v.mint(1, alice);
    }

    /// Control: 18-decimal assets (offset 0) are not affected.
    function test_maxMint_noOverflowFor18Decimals() public {
        MockERC20 t = new MockERC20("T", "T", 18);
        TidewaterVault v =
            new TidewaterVault(IERC20(address(t)), "v", "v", owner, treasury, 1_000, type(uint256).max - 1);
        assertEq(v.maxMint(alice), type(uint256).max - 1);
    }
}
```
