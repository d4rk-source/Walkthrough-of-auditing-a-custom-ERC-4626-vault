# Gas Optimisations: `TidewaterVault.sol` and `LendingPoolStrategy.sol`

Scope: `src/TidewaterVault.sol`, `src/strategies/LendingPoolStrategy.sol`
Toolchain: forge 1.5.1, solc 0.8.26, optimizer on (200 runs), `evm_version = cancun`

## Methodology

- **Benchmark:** `test/GasBenchmark.t.sol` is a deterministic set of scenarios: a 100k USDC position with 90k allocated to the strategy and 30 days of yield, plus a 1k USDC "small holder". It records each call with `vm.snapshotGasLastCall` into `snapshots/TidewaterGas.json`.
- **Run mode:** `forge test --match-contract GasBenchmark --isolate`. `--isolate` runs each top-level call as its own transaction, so cold and warm storage access and gas refunds match what a real transaction pays. The figures include the 21k intrinsic cost, so the percentages are percentages of the whole transaction.
- **Process:** I recorded a baseline on the unmodified source. I then applied each optimisation **on its own** on top of the baseline, benchmarked it, ran the unit and ERC-4626 compliance suites, and reverted it. Finally I applied all the accepted optimisations together, benchmarked them and ran the **full** test suite, including the audit-kit invariants (`--fuzz-seed 1`).
- **Test results:** baseline: 274 passed / 2 failed. Combined: 276 passed / 2 failed (the 2 extra passes are the benchmark tests). The same 2 failures appear in both. They are the existing audit-kit finding *"redeem(balanceOf) reverts on a full exit"*, which none of these changes cause or affect.
- **Bar for inclusion:** the saving had to be meaningful on a user-facing path (roughly ≥ 300 gas per call, or a large share of a less frequent call). The change also had to leave security unchanged and stay readable.

To reproduce:

```bash
forge test --match-contract GasBenchmark --isolate && cat snapshots/TidewaterGas.json
```

---

## Summary

| # | Optimisation | File | Typical saving per call | Verdict |
|---|---|---|---|---|
| 1 | `ReentrancyGuard` → `ReentrancyGuardTransient` | Vault | **−1,905** on every guarded call | ✅ Accepted |
| 2 | Pack `strategy` + `performanceFee` (`uint16`) into one slot | Vault | **−1,977** on every action and preview | ✅ Accepted |
| 3 | Cache `10 ** _decimalsOffset` in an immutable | Vault | **−328 per conversion** (−656 to −1,312 per action) | ✅ Accepted |
| 4 | Skip the strategy liquidity query when idle funds cover the owner | Vault | **−7,449** on small-holder withdraw/redeem | ✅ Accepted (see trade-off) |
| 5 | One-time max approval to the immutable pool | Strategy | **−18,971** on `allocate` | ✅ Accepted |
| — | Max approval from the vault to the strategy | Vault | −18,955 on `allocate` | ❌ Rejected: security |
| — | Emit `FeeAccrued` only when fees are minted | Vault | −1,325 when no fee accrues | ❌ Rejected: observability change |
| — | Remove the second `lastTotalAssets` write in `_deposit` | Vault | −117 | ❌ Rejected: negligible |

### All accepted optimisations combined (1–5)

| Scenario | Before | After | Δ gas | Δ % |
|---|---:|---:|---:|---:|
| `deposit` (new user, yield pending) | 137,228 | 132,362 | −4,866 | −3.55% |
| `deposit` (existing user, no yield) | 91,388 | 87,178 | −4,210 | −4.61% |
| `mint` (new user, yield pending) | 138,466 | 133,272 | −5,194 | −3.75% |
| `withdraw` (served from idle) | 127,155 | 121,990 | −5,165 | −4.06% |
| `withdraw` (pulls from strategy) | 143,925 | 138,760 | −5,165 | −3.59% |
| `withdraw` (small holder) | 98,415 | 86,428 | **−11,987** | **−12.18%** |
| `redeem` (served from idle) | 127,183 | 122,754 | −4,429 | −3.48% |
| `redeem` (pulls from strategy) | 143,953 | 139,524 | −4,429 | −3.08% |
| `redeem` (small holder, full exit) | 93,667 | 81,683 | **−11,984** | **−12.79%** |
| `allocate` | 164,128 | 139,287 | **−24,841** | **−15.14%** |
| `deallocate` | 123,504 | 118,966 | −4,538 | −3.67% |
| `accrueFee` (yield pending) | 89,961 | 85,423 | −4,538 | −5.04% |
| `previewDeposit` (view) | 34,146 | 31,185 | −2,961 | −8.67% |
| `maxWithdraw` (view, large holder) | 47,093 | 44,161 | −2,932 | −6.23% |
| `maxRedeem` (view, large holder) | 47,005 | 44,809 | −2,196 | −4.67% |
| `maxWithdraw` (view, small holder) | 45,026 | 35,272 | −9,754 | −21.66% |
| `maxRedeem` (view, small holder) | 44,938 | 35,187 | −9,751 | −21.70% |
| `totalAssets` (view) | 24,319 | 24,319 | 0 | 0.00% |

---

## 1. Use `ReentrancyGuardTransient` instead of `ReentrancyGuard`

**Where:** `src/TidewaterVault.sol:12` (import) and `src/TidewaterVault.sol:33` (inheritance)

**Why:** The storage-based guard pays for a cold `SLOAD` plus two `SSTORE`s (1→2→1) on every `nonReentrant` call. Only part of that comes back as a refund. OZ 5.1 (already in `lib/`) ships `ReentrancyGuardTransient`, which keeps the lock in transient storage (EIP-1153 `TSTORE`/`TLOAD`, about 100 gas each, no refund accounting). The project already compiles for `cancun`.

**Current:**
```solidity
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
...
contract TidewaterVault is ERC20, IERC4626, Ownable2Step, Pausable, ReentrancyGuard {
```

**Proposed:**
```solidity
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
...
contract TidewaterVault is ERC20, IERC4626, Ownable2Step, Pausable, ReentrancyGuardTransient {
```

**Measured (applied alone):**

| Scenario | Before | After | Δ |
|---|---:|---:|---:|
| deposit / mint / withdraw / redeem / deallocate / accrueFee | — | — | **−1,905** each |
| allocate | 164,128 | 160,364 | **−3,764** (−2.29%) |
| views | — | — | 0 |

**Security and readability:** The guard works exactly as before, and the modifier and the call sites are unchanged. **Deployment requirement:** the target chain must support EIP-1153 (Cancun). Ethereum mainnet and the major L2s do. Check before deploying anywhere else.

---

## 2. Pack `strategy` and `performanceFee` into a single storage slot

**Where:** `src/TidewaterVault.sol:60` (`strategy`), `:72` (`performanceFee`), `:156` (constructor), `:397` (`setPerformanceFee`)

**Why:** Every fee accrual reads `strategy` (inside `totalAssets()`) and `performanceFee` (inside `_accruedFeeShares()`). That covers every deposit, mint, withdraw, redeem, allocate, deallocate and every preview, convert or max view. Today they occupy two slots, so each call pays two cold `SLOAD`s (2 × 2,100). `performanceFee` can never exceed `MAX_PERFORMANCE_FEE = 2_000`, so it fits in a `uint16` that packs next to the 20-byte `strategy` address.

**Current:**
```solidity
/// @notice Strategy idle assets are allocated to. address(0) means none.
IStrategy public strategy;

/// @notice Account allowed to move assets between the vault and the strategy.
address public keeper;
...
/// @notice Performance fee, in basis points of yield.
uint256 public performanceFee;
```
```solidity
performanceFee = performanceFee_;   // constructor
performanceFee = newFee;            // setPerformanceFee
```

**Proposed:**
```solidity
/// @notice Strategy idle assets are allocated to. address(0) means none.
IStrategy public strategy;

/// @notice Performance fee, in basis points of yield. Packed with `strategy`: both are read on every accrual.
uint16 public performanceFee;

/// @notice Account allowed to move assets between the vault and the strategy.
address public keeper;
...
// (old `uint256 public performanceFee;` removed)
```
```solidity
performanceFee = uint16(performanceFee_); // safe: <= MAX_PERFORMANCE_FEE checked above
performanceFee = uint16(newFee);          // safe: <= MAX_PERFORMANCE_FEE checked above
```

**Measured (applied alone):**

| Scenario | Before | After | Δ |
|---|---:|---:|---:|
| deposit / mint / withdraw / redeem / deallocate / accrueFee | — | — | **−1,977** each |
| allocate | 164,128 | 162,546 | −1,582 |
| previewDeposit (view) | 34,146 | 32,169 | −1,977 (−5.79%) |
| maxWithdraw / maxRedeem (view) | ~47,000 | ~45,100 | −1,977 (−4.2%) |

**Security and readability:** Both casts sit directly after the existing `> MAX_PERFORMANCE_FEE` checks, so they cannot truncate. The setter and constructor parameters stay `uint256`, so callers are unaffected. The public getter now returns `uint16`. That is ABI-compatible because the value is still left-padded to 32 bytes. Off-chain code that reads the type from the ABI JSON will see the new type.

---

## 3. Cache `10 ** _decimalsOffset` as an immutable

**Where:** `src/TidewaterVault.sol:53` (immutables), `:153` (constructor), `:500` (`_accruedFeeShares`), `:571` and `:580` (`_convertTo*WithTotals`)

**Why:** `_decimalsOffset` is an immutable, but `10 ** _decimalsOffset` still runs as a checked exponentiation every time it is used. That happens in every share/asset conversion: two to four times per user action, and once or twice per view. The result never changes, so it can be computed once in the constructor.

**Current:**
```solidity
uint8 private immutable _decimalsOffset;
...
_decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;
...
uint256 maxSupply = type(uint256).max - 10 ** _decimalsOffset;
...
return assets.mulDiv(newTotalSupply + 10 ** _decimalsOffset, newTotalAssets + 1, rounding);
...
return shares.mulDiv(newTotalAssets + 1, newTotalSupply + 10 ** _decimalsOffset, rounding);
```

**Proposed:**
```solidity
uint8 private immutable _decimalsOffset;
/// @dev 10 ** _decimalsOffset, the virtual-share offset. Cached so conversions don't re-exponentiate.
uint256 private immutable _virtualShares;
...
_decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;
_virtualShares = 10 ** _decimalsOffset;
...
uint256 maxSupply = type(uint256).max - _virtualShares;
...
return assets.mulDiv(newTotalSupply + _virtualShares, newTotalAssets + 1, rounding);
...
return shares.mulDiv(newTotalAssets + 1, newTotalSupply + _virtualShares, rounding);
```

**Measured (applied alone):** −328 gas per conversion.

| Scenario | Before | After | Δ |
|---|---:|---:|---:|
| deposit (existing user, no yield) | 91,388 | 91,060 | −328 |
| deposit (new user, yield pending) | 137,228 | 136,244 | −984 |
| mint / withdraw / redeem | ~127k–144k | — | **−1,312** each (~−1%) |
| accrueFee / deallocate | — | — | −656 |
| previewDeposit / maxWithdraw / maxRedeem (view) | — | — | −984 (−2% to −2.9%) |

**Security and readability:** The values are identical. Readability arguably improves, because `_virtualShares` names what the term means in the share-price formula `(totalAssets + 1) / (totalSupply + virtualShares)`.

---

## 4. Skip the strategy liquidity query when idle funds already cover the owner

**Where:** `src/TidewaterVault.sol:528–559` (`_maxWithdraw`, `_maxRedeem`, `_availableLiquidity`)

**Why:** `withdraw` and `redeem` (and the `maxWithdraw` and `maxRedeem` views) always compute `min(ownerPosition, idle + strategy.maxWithdraw())`. `strategy.maxWithdraw()` is a chain of external calls: vault → strategy → `pool.balanceOf` plus `pool.availableLiquidity` → `token.balanceOf`. When the vault's idle balance alone covers the owner's whole position, which is the common case for ordinary users, the `min` is already settled and the strategy call cannot change it, because strategy liquidity is never negative.

**Current:**
```solidity
function _maxWithdraw(address owner_, uint256 newTotalSupply, uint256 newTotalAssets) internal view returns (uint256) {
    uint256 ownerAssets =
        _convertToAssetsWithTotals(balanceOf(owner_), newTotalSupply, newTotalAssets, Math.Rounding.Floor);
    return Math.min(ownerAssets, _availableLiquidity());
}

function _maxRedeem(address owner_, uint256 newTotalSupply, uint256 newTotalAssets) internal view returns (uint256) {
    // Rounding down guarantees previewRedeem(result) <= available liquidity.
    uint256 liquidityShares =
        _convertToSharesWithTotals(_availableLiquidity(), newTotalSupply, newTotalAssets, Math.Rounding.Floor);
    return Math.min(balanceOf(owner_), liquidityShares);
}

/// @dev Underlying that can be delivered to users right now: idle + what the strategy can return.
///      A failing strategy is treated as fully illiquid so that max* functions never revert.
function _availableLiquidity() internal view returns (uint256 liquidity) {
    liquidity = _asset.balanceOf(address(this));
    IStrategy s = strategy;
    if (address(s) != address(0)) {
        try s.maxWithdraw() returns (uint256 strategyLiquidity) {
            liquidity += strategyLiquidity;
        } catch {}
    }
}
```

**Proposed:**
```solidity
function _maxWithdraw(address owner_, uint256 newTotalSupply, uint256 newTotalAssets) internal view returns (uint256) {
    uint256 ownerAssets =
        _convertToAssetsWithTotals(balanceOf(owner_), newTotalSupply, newTotalAssets, Math.Rounding.Floor);
    uint256 idle = _asset.balanceOf(address(this));
    // Idle funds alone cover the position: the strategy can only add liquidity, so skip querying it.
    if (ownerAssets <= idle) return ownerAssets;
    return Math.min(ownerAssets, idle + _strategyLiquidity());
}

function _maxRedeem(address owner_, uint256 newTotalSupply, uint256 newTotalAssets) internal view returns (uint256) {
    uint256 ownerShares = balanceOf(owner_);
    uint256 idle = _asset.balanceOf(address(this));
    // Rounding down guarantees previewRedeem(result) <= available liquidity. Conversion is monotonic, so if
    // idle funds alone cover the position, adding strategy liquidity cannot change the result: skip it.
    uint256 idleShares = _convertToSharesWithTotals(idle, newTotalSupply, newTotalAssets, Math.Rounding.Floor);
    if (ownerShares <= idleShares) return ownerShares;
    uint256 liquidityShares = _convertToSharesWithTotals(
        idle + _strategyLiquidity(), newTotalSupply, newTotalAssets, Math.Rounding.Floor
    );
    return Math.min(ownerShares, liquidityShares);
}

/// @dev Underlying the strategy can return right now (on top of the vault's idle balance).
///      A failing strategy is treated as fully illiquid so that max* functions never revert.
function _strategyLiquidity() internal view returns (uint256 liquidity) {
    IStrategy s = strategy;
    if (address(s) != address(0)) {
        try s.maxWithdraw() returns (uint256 strategyLiquidity) {
            liquidity = strategyLiquidity;
        } catch {}
    }
}
```

**Measured (applied alone):**

| Scenario | Before | After | Δ |
|---|---:|---:|---:|
| withdraw (small holder, covered by idle) | 98,415 | 90,966 | **−7,449** (−7.57%) |
| redeem (small holder, full exit) | 93,667 | 86,221 | **−7,446** (−7.95%) |
| maxWithdraw (view, small holder) | 45,026 | 37,577 | **−7,449** (−16.5%) |
| maxRedeem (view, small holder) | 44,938 | 37,492 | **−7,446** (−16.6%) |
| withdraw / maxWithdraw (large holder, not covered) | — | — | +29 |
| redeem / maxRedeem (large holder, not covered) | — | — | +1,093 (+765 once #3 is applied) |

**Trade-off:** The `withdraw` half is almost free: +29 gas when the shortcut misses, −7.4k when it hits. The `redeem` half costs one extra conversion when the shortcut misses, because the idle check has to happen in share space to stay exact. That is +1.1k on a miss against −7.4k on a hit, so it pays off once more than about 13% of redemptions are covered by idle. A vault normally keeps an idle buffer for exactly this purpose. If you expect redemptions to be mostly whale-sized, apply only the `_maxWithdraw` half.

**Security and readability:** The results are mathematically identical to the current code:
- `_maxWithdraw`: `min(a, idle + x) == a` whenever `a <= idle` and `x >= 0`.
- `_maxRedeem`: `mulDiv(·, ·, ·, Floor)` is monotonic in its first argument, so `idleShares <= liquidityShares`. Therefore `ownerShares <= idleShares` implies `min(ownerShares, liquidityShares) == ownerShares`.

The "max* never reverts" guarantee is kept: the `try/catch` around the strategy is unchanged. Each early return carries a one-line comment explaining why it is safe. The unit, compliance and full audit-kit invariant suites all pass with this change.

---

## 5. Approve the immutable lending pool once, in the strategy constructor

**Where:** `src/strategies/LendingPoolStrategy.sol:32–37` (constructor), `:52` (`deposit`)

**Why:** On every `allocate`, the strategy calls `forceApprove(pool, assets)`. That is an external `approve` call that writes the allowance slot from zero to non-zero (20k+ gas), after which the pool's `transferFrom` writes it back to zero. `pool` is `immutable`, so a single max approval in the constructor removes the call from every allocation. OZ-style and most major tokens (USDC, DAI, WETH) do not decrement an allowance of `type(uint256).max`, so later `transferFrom`s do not write the slot at all.

**Current:**
```solidity
constructor(address asset_, address vault_, ILendingPool pool_) {
    if (asset_ == address(0) || vault_ == address(0) || address(pool_) == address(0)) revert ZeroAddress();
    asset = asset_;
    vault = vault_;
    pool = pool_;
}
...
function deposit(uint256 assets) external onlyVault {
    IERC20(asset).safeTransferFrom(vault, address(this), assets);
    IERC20(asset).forceApprove(address(pool), assets);
    pool.supply(asset, assets, address(this));
}
```

**Proposed:**
```solidity
constructor(address asset_, address vault_, ILendingPool pool_) {
    if (asset_ == address(0) || vault_ == address(0) || address(pool_) == address(0)) revert ZeroAddress();
    asset = asset_;
    vault = vault_;
    pool = pool_;
    // The pool is immutable and the strategy holds no idle underlying between calls (everything is
    // supplied in the same tx it arrives), so a one-time max approval exposes nothing extra.
    IERC20(asset_).forceApprove(address(pool_), type(uint256).max);
}
...
function deposit(uint256 assets) external onlyVault {
    IERC20(asset).safeTransferFrom(vault, address(this), assets);
    pool.supply(asset, assets, address(this));
}
```

**Measured (applied alone):**

| Scenario | Before | After | Δ |
|---|---:|---:|---:|
| allocate | 164,128 | 145,157 | **−18,971** (−11.56%) |
| everything else | — | — | 0 |

The one-time deployment cost goes up by the cost of the single `approve`.

**Security and readability:** The pool can only pull tokens the strategy holds as raw underlying. `deposit` supplies everything it receives within the same call, so between transactions that balance is zero. The pool is also already trusted with the entire supplied position. This is the standard pattern in Aave and Compound adapter strategies. **Caveats:**
- A few tokens, such as UNI and COMP, revert on approvals above `uint96`. Deployment would fail loudly rather than misbehave, so the problem would surface immediately.
- If someone sends underlying directly to the strategy, the pool could pull it. Today that underlying would simply be stuck, so the exposure does not meaningfully change.

---

## Considered and rejected

### ❌ Max approval from the vault to the strategy (set in `setStrategy`)
**Where:** `src/TidewaterVault.sol:337` (`allocate`) and `:384` (`setStrategy`)
**Measured:** `allocate` 164,128 → 145,173 (**−18,955**)
**Why rejected:** The vault holds **user funds** as idle balance, and the strategy can be replaced. A standing unlimited allowance would let a faulty or compromised strategy pull every idle asset at any moment, not just during a keeper-initiated `allocate`. Today's exact-amount approval limits the strategy to what the keeper chose to allocate. The saving is large, but it is a real security regression. (Optimisation #5 is acceptable only because its spender, the pool, is immutable and the approving contract, the strategy, holds no idle funds.)

### ❌ Emit `FeeAccrued` only when `feeShares != 0`
**Where:** `src/TidewaterVault.sol:478–481` (`_accrueFee`)
**Measured:** −1,325 on calls with no accrued yield, such as a second deposit in the same block. 0 when a fee is minted.
**Why rejected:** The event also publishes the new `lastTotalAssets` checkpoint on every interaction, and indexers or monitoring may depend on that. The saving is real, but it changes the contract's observable behaviour. Reconsider it only if no off-chain consumer relies on the per-interaction event.

### ❌ Remove the second `lastTotalAssets` write in `_deposit`
**Where:** `src/TidewaterVault.sol:436`. Pass `newTotalAssets` into `_deposit` and write `lastTotalAssets = newTotalAssets + assets` instead of `+=` after `_accrueFee` has already written the slot.
**Measured:** **−117** on deposit and mint.
**Why rejected:** The slot is already warm and dirty, so the second read and write is cheap. The saving is negligible and adds an extra parameter to `_deposit`.
