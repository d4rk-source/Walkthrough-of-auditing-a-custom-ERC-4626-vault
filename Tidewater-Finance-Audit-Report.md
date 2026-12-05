# Tidewater Finance: Security Review

| | |
|---|---|
| **Protocol** | Tidewater Finance: ERC-4626 USDC yield vault (`twUSDC`) |
| **Prepared by** | Alex Cipher |
| **Report date** | December 5, 2026 |
| **Report version** | 1.0 |
| **Review period** | November 26 to December 5, 2026 |
| **Methods** | Manual review, static analysis, symbolic execution, ERC-4626 property and invariant fuzzing, AI-assisted pattern review (manually verified) |

---

## Table of Contents

1. [About the Auditor](#1-about-the-auditor)
2. [Disclaimer](#2-disclaimer)
3. [Risk Classification](#3-risk-classification)
4. [Protocol Summary](#4-protocol-summary)
5. [Audit Scope](#5-audit-scope)
6. [Methodology](#6-methodology)
7. [Executive Summary](#7-executive-summary)
8. [Findings](#8-findings)
   - [8.1 Low Risk](#81-low-risk)
   - [8.2 Informational](#82-informational)
   - [8.3 Gas Optimizations](#83-gas-optimizations)
9. [Appendices](#9-appendices)
   - [A. Tooling](#appendix-a-tooling)
   - [B. Static Analysis Triage](#appendix-b-static-analysis-triage)
   - [C. Test Suite Results](#appendix-c-test-suite-results)
   - [D. Areas Reviewed With No Findings](#appendix-d-areas-reviewed-with-no-findings)
   - [E. Acknowledged Design Decisions](#appendix-e-acknowledged-design-decisions)

---

## 1. About the Auditor

Alex Cipher is an independent smart contract security researcher. They wrote [erc4626-audit-kit](https://github.com/d4rk-source), an open-source toolkit for ERC-4626 compliance and stateful invariant testing, which was used in this review.

## 2. Disclaimer

This review tried to find as many vulnerabilities in the code as possible within a limited time. It makes no guarantee that the code is free of vulnerabilities, and the findings below are not necessarily a complete list of security issues. It covered only the security of the Solidity code listed in [Audit Scope](#5-audit-scope), at the stated commit. It does not cover the underlying business, economic design, off-chain components, or deployment operations, and it is not an endorsement of the protocol. Any later change to the code, its dependencies, or its configuration needs a new review.

## 3. Risk Classification

Severity combines the **impact** of an issue with the **likelihood** that it happens.

| | **Impact: High** | **Impact: Medium** | **Impact: Low** |
|---|---|---|---|
| **Likelihood: High** | Critical | High | Medium |
| **Likelihood: Medium** | High | Medium | Low |
| **Likelihood: Low** | Medium | Low | Low |

**Impact**
- **High:** Funds are directly or nearly directly at risk, or the protocol is severely disrupted.
- **Medium:** Funds are indirectly at risk, or some protocol functionality is disrupted.
- **Low:** Funds are not at risk, but a function behaves incorrectly or state is handled poorly.

**Likelihood**
- **High:** Any account can trigger it at any time, at little cost.
- **Medium:** It needs specific but realistic conditions, or someone to act at a particular time.
- **Low:** It needs unlikely conditions, an unusual configuration, or a mistake by a trusted party.

**Informational** findings carry no direct security risk: deviations from the documentation, best-practice issues, and centralization notes. **Gas optimizations** were measured and checked to keep security and readability intact.

---

## 4. Protocol Summary

Tidewater Finance is a single-asset yield vault. Users deposit an underlying token (USDC in the reference deployment) and receive ERC-4626 shares (`twUSDC`). A keeper moves idle assets into a pluggable strategy. The shipped strategy, `LendingPoolStrategy`, supplies those assets to an index-based lending pool modelled on Aave v3. Users withdraw from the vault's idle balance, and any shortfall is pulled from the strategy.

All ERC-4626 logic is written by hand. It does not inherit OpenZeppelin's `ERC4626`, but it does use OpenZeppelin's `ERC20`, `Ownable2Step`, `Pausable`, `ReentrancyGuard`, `SafeERC20` and `Math`.

**Accounting**
- `totalAssets = idle balance + strategy.totalAssets()`, so unrealized lending interest is included.
- Share price is `(totalAssets + 1) / (totalSupply + 10**decimalsOffset)`, with `decimalsOffset = 18 − assetDecimals` (0 when the asset has 18 or more decimals). For USDC that means 10¹² virtual shares, which defend against first-depositor inflation.
- **Performance fee:** 10% by default (`Deploy.s.sol`), capped at 20%. Every interaction mints fee shares to `feeRecipient` worth `fee × (totalAssets − lastTotalAssets)`. All `convert*`, `preview*` and `max*` views simulate the pending fee, so previews are exact within the same block.
- `maxWithdraw` and `maxRedeem` are limited by the owner's balance and by `idle + strategy.maxWithdraw()`.

**Roles**

| Role | Capabilities |
|---|---|
| Owner (`Ownable2Step`) | Set the strategy, performance fee (≤ 20%), fee recipient, deposit cap, keeper and guardian; unpause. Also passes every keeper and guardian check. |
| Keeper | `allocate` (idle → strategy), `deallocate` (strategy → idle). |
| Guardian | `pause`, and `deallocate` for emergency exits. |
| Anyone | ERC-4626 `deposit`, `mint`, `withdraw`, `redeem`; ERC-20 share transfers; `accrueFee`. |

**Centralization and trust assumptions.** Users must fully trust the owner. The owner can install any contract as the strategy and immediately move every vault asset into it ([I-01](#i-01-the-owner-can-move-all-vault-assets-to-an-arbitrary-strategy-and-privileged-actions-have-no-delay)). There is no timelock. The guardian can pause withdrawals indefinitely, and only the owner can unpause. Neither the keeper nor the guardian can take funds.

**Note on provenance.** Tidewater Finance is a hypothetical protocol. An AI model generated the codebase from a short specification ("a standard, fully ERC-4626-compliant vault for a hypothetical but realistic protocol"). This review treats it as a production candidate.

---

## 5. Audit Scope

| | |
|---|---|
| **Repository** | `d4rk-source/Walkthrough-of-auditing-a-custom-ERC-4626-vault`, directory `ERC-4626-vault-completely-AI-made/` |
| **Commit reviewed** | `cbc69b69ff1db597254c8bbad1bb3a31e2791932` |
| **Line references** | `99ee91cf04fe06ed83cca920b5deaf0421580357`. This commit only reformats the code (whitespace-identical token stream), so the logic is the same as the reviewed commit. |
| **Compiler** | solc 0.8.26, optimizer 200 runs, `evm_version = cancun` |
| **Dependencies** | OpenZeppelin Contracts 5.1.0 |

| File | nSLOC | SHA-256 (at line-reference commit) |
|---|---:|---|
| `src/TidewaterVault.sol` | 530 | `76c96cf3…6850703d8ea` |
| `src/strategies/LendingPoolStrategy.sol` | 40 | `b2a1143d…f85b6d36e7f4` |
| `src/interfaces/IStrategy.sol` | 9 | n/a |
| `src/interfaces/ILendingPool.sol` | 7 | n/a |
| **Total** | **586** | |

**Out of scope:** `lib/`, `test/` (including `test/mocks/`), and `script/Deploy.s.sol`. The deploy script was read only to establish deployment assumptions. The real lending pool is outside the scope. It is assumed to behave like Aave v3: permissionless `supply(asset, amount, onBehalfOf)`, a non-reverting `balanceOf`, and continuous interest accrual.

**Assumed deployment:** USDC (6 decimals) through `Deploy.s.sol`, on a chain that supports Cancun (EIP-1153). Where a finding depends on a different asset, it says so.

---

## 6. Methodology

**Threat model.** The main adversary is an **unprivileged account**: no role and not the fee recipient. It can use flash liquidity, front-run and back-run, donate to the vault or the strategy, and interact directly with the lending pool. Privileged roles are assumed to act in the protocol's interest. Their powers are still reported as centralization risks.

The review had four phases:

1. **Context building.** Read the README and NatSpec. Mapped the entry points and their modifiers with Slither's `entry-points` printer. Built actor and call-flow diagrams of both contracts, with state-changing paths highlighted. Collected an initial list of areas to examine.
2. **Automated analysis.**
   - Slither 0.11.3 and Mythril v0.24.8. Every result was triaged by hand ([Appendix B](#appendix-b-static-analysis-triage)).
   - The [a16z ERC-4626 property suite](https://github.com/a16z/erc4626-tests), run twice: with all assets idle, and with half allocated to the strategy.
   - erc4626-audit-kit: 47 stateless properties, plus a stateful handler that runs random sequences of deposits, exits, yield and losses, then checks exit, solvency and fairness invariants. It ran in two configurations: 10% fee and no fee.
   - AI-assisted pattern review aimed at unprivileged exploit paths and gas efficiency. Every AI result was reproduced by hand, and the false positives were thrown out.
3. **Manual review.** Went through each entry point against the threat model: rounding direction, parity between views and actions, fee accrual timing, allowances, reentrancy, pause coverage and liquidity limits. Reviewed privileged powers. Checked every claim in the README against the code.
4. **Verification.** Every finding has a Foundry PoC that runs against the unmodified code. The key conditions were fuzzed, and counter-arguments (for example, atomic batching for L-01) were tested. Recommended fixes were applied to a scratch copy to confirm that each PoC fails once its fix is in and that the existing test suites still pass.

---

## 7. Executive Summary

The review found **no Critical, High or Medium issues** in the assumed USDC deployment. The vault's core accounting is sound. Rounding always favours the vault. Views and actions use the same post-fee totals, so previews are exact. Virtual shares make inflation attacks infeasible for 6-decimal assets. All mutating entry points are `nonReentrant`. The a16z suite passes in both configurations, and so does every applicable audit-kit property except one (E09, reported as L-03).

The issues found fall into four themes:

- **Liveness and escape hatches** ([L-01](#l-01-anyone-can-block-strategy-migration-and-detachment-by-supplying-dust-on-behalf-of-the-current-strategy), [I-02](#i-02-no-way-to-detach-a-strategy-whose-totalassets-reverts-which-freezes-all-funds-including-idle)). Swapping or detaching a strategy needs it to report exactly 0, so an attacker can block the swap with dust. If the strategy itself fails, nothing lets the owner detach it, and even the idle funds freeze.
- **ERC-4626 edge cases** ([L-03](#l-03-redeembalanceof-reverts-on-a-full-exit-after-a-loss), [L-04](#l-04-max-functions-revert-when-strategytotalassets-reverts), [I-04](#i-04-maxmint-and-mint-overflow-revert-with-a-very-large-finite-deposit-cap)). `max*` functions that revert or underestimate break "withdraw all" integrations, which violates the EIP and the README.
- **Configuration-dependent inflation** ([L-02](#l-02-assets-with-18-or-more-decimals-get-a-single-virtual-share-zero-share-deposits-are-accepted-and-can-be-captured)). Deployed over an 18-decimal asset, the vault has a single virtual share and accepts deposits that mint 0 shares.
- **Centralization** ([I-01](#i-01-the-owner-can-move-all-vault-assets-to-an-arbitrary-strategy-and-privileged-actions-have-no-delay)). The owner can move every asset to an arbitrary strategy in a single transaction, with no delay.

Four gas optimizations were measured and recommended. Together they save **4.2k to 5.2k gas on every user action** and **24.8k gas on `allocate`**.

### Summary

| | |
|---|---|
| Project | Tidewater Finance |
| Commit | `cbc69b6` |
| Review period | November 26 to December 5, 2026 |
| nSLOC in scope | 586 |

### Issues Found

| Severity | Count |
|---|---:|
| Critical | 0 |
| High | 0 |
| Medium | 0 |
| Low | 4 |
| Informational | 8 |
| Gas Optimizations | 4 |
| **Total** | **16** |

### Summary of Findings

| ID | Title | Severity | Status |
|---|---|---|---|
| [L-01](#l-01-anyone-can-block-strategy-migration-and-detachment-by-supplying-dust-on-behalf-of-the-current-strategy) | Anyone can block strategy migration and detachment by supplying dust on behalf of the current strategy | Low | Open |
| [L-02](#l-02-assets-with-18-or-more-decimals-get-a-single-virtual-share-zero-share-deposits-are-accepted-and-can-be-captured) | Assets with 18 or more decimals get a single virtual share; zero-share deposits are accepted and can be captured | Low | Open |
| [L-03](#l-03-redeembalanceof-reverts-on-a-full-exit-after-a-loss) | `redeem(balanceOf)` reverts on a full exit after a loss | Low | Open |
| [L-04](#l-04-max-functions-revert-when-strategytotalassets-reverts) | `max*` functions revert when `strategy.totalAssets()` reverts | Low | Open |
| [I-01](#i-01-the-owner-can-move-all-vault-assets-to-an-arbitrary-strategy-and-privileged-actions-have-no-delay) | The owner can move all vault assets to an arbitrary strategy, and privileged actions have no delay | Info | Open |
| [I-02](#i-02-no-way-to-detach-a-strategy-whose-totalassets-reverts-which-freezes-all-funds-including-idle) | No way to detach a strategy whose `totalAssets()` reverts, which freezes all funds, including idle | Info | Open |
| [I-03](#i-03-performance-fee-is-truncated-to-zero-when-fees-are-accrued-frequently) | Performance fee is truncated to zero when fees are accrued frequently | Info | Open |
| [I-04](#i-04-maxmint-and-mint-overflow-revert-with-a-very-large-finite-deposit-cap) | `maxMint` and `mint()` overflow-revert with a very large finite deposit cap | Info | Open |
| [I-05](#i-05-readme-states-that-shares-always-have-18-decimals) | README states that shares always have 18 decimals | Info | Open |
| [I-06](#i-06-zero-amount-actions-on-behalf-of-arbitrary-owners-emit-misleading-events) | Zero-amount actions on behalf of arbitrary owners emit misleading events | Info | Open |
| [I-07](#i-07-any-depositor-can-fill-the-deposit-cap-and-block-other-users) | Any depositor can fill the deposit cap and block other users | Info | Open |
| [I-08](#i-08-asset-assumptions-are-documented-but-not-enforced) | Asset assumptions are documented but not enforced | Info | Open |
| [G-01](#g-01-use-reentrancyguardtransient) | Use `ReentrancyGuardTransient` | Gas | Open |
| [G-02](#g-02-pack-strategy-and-performancefee-into-one-storage-slot) | Pack `strategy` and `performanceFee` into one storage slot | Gas | Open |
| [G-03](#g-03-cache-10--_decimalsoffset-in-an-immutable) | Cache `10 ** _decimalsOffset` in an immutable | Gas | Open |
| [G-04](#g-04-approve-the-immutable-pool-once-in-the-strategy-constructor) | Approve the immutable pool once in the strategy constructor | Gas | Open |

### Codebase Maturity

| Category | Rating | Notes |
|---|---|---|
| Arithmetic and rounding | Strong | Rounding favours the vault in every direction. Views and actions use the same totals. Fee shares are capped against overflow. Edge cases remain only at the extremes ([L-03](#l-03-redeembalanceof-reverts-on-a-full-exit-after-a-loss), [I-04](#i-04-maxmint-and-mint-overflow-revert-with-a-very-large-finite-deposit-cap)). |
| Access control | Satisfactory | Modifiers are applied correctly and consistently. `deallocate` correctly stays available while paused. Ownership transfer is two-step. |
| Decentralization | Weak | The owner has unbounded control over the strategy and there are no timelocks ([I-01](#i-01-the-owner-can-move-all-vault-assets-to-an-arbitrary-strategy-and-privileged-actions-have-no-delay)). |
| Liveness and emergency handling | Moderate | Pause and `deallocate` exist, but there is no forced-detach path ([I-02](#i-02-no-way-to-detach-a-strategy-whose-totalassets-reverts-which-freezes-all-funds-including-idle)), and strategy swaps can be blocked ([L-01](#l-01-anyone-can-block-strategy-migration-and-detachment-by-supplying-dust-on-behalf-of-the-current-strategy)). |
| Documentation | Moderate | The README and NatSpec are clear and list the design decisions, but three statements don't match the code ([L-04](#l-04-max-functions-revert-when-strategytotalassets-reverts), [I-04](#i-04-maxmint-and-mint-overflow-revert-with-a-very-large-finite-deposit-cap), [I-05](#i-05-readme-states-that-shares-always-have-18-decimals)). |
| Testing | Strong | Unit and fuzz tests, plus the a16z property suite run against both idle and allocated states. The gaps are huge finite caps and stateful loss scenarios. |

---

## 8. Findings

### 8.1 Low Risk

#### [L-01] Anyone can block strategy migration and detachment by supplying dust on behalf of the current strategy

**Severity:** Low (Impact: Low, Likelihood: Medium) · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L475-L477`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L475-L477)

**Description.** `setStrategy` only replaces or detaches the current strategy when it reports exactly zero:

```solidity
if (
    address(oldStrategy) != address(0) && oldStrategy.totalAssets() != 0
) revert StrategyNotEmpty();
```

`LendingPoolStrategy.totalAssets()` returns `pool.balanceOf(asset, strategy)`. The pool integration lets anyone credit any address: `ILendingPool.supply(asset, amount, onBehalfOf)`, as in Aave v3, where aTokens can also be transferred to the strategy directly. The documented migration flow takes two transactions, usually sent by two different roles:

1. The keeper or guardian calls `deallocate(type(uint256).max)`.
2. The owner (a multisig) calls `setStrategy(newStrategy)` or `setStrategy(address(0))`.

Between the two, anyone can call `pool.supply(asset, 2, oldStrategy)`, and step 2 then reverts with `StrategyNotEmpty`. Each blocked attempt costs the attacker 2 wei plus gas. The attacker can back-run the public `Deallocated` event, so watching the mempool isn't even necessary.

**Impact.** The protocol can't migrate away from the current strategy or detach it for as long as the attacker keeps this up. No funds are lost directly. The harm is worst exactly when the detach is most needed: when the pool looks unsafe. If the old pool's `balanceOf` later starts reverting, the vault freezes completely ([I-02](#i-02-no-way-to-detach-a-strategy-whose-totalassets-reverts-which-freezes-all-funds-including-idle)).

**Likelihood.** Medium. The attack is permissionless and cheap. But an owner that sends `deallocate(max)` and `setStrategy` atomically in one batch (Safe MultiSend, EIP-7702, or a private bundle) sweeps the dust away and defeats it. The owner passes the `onlyKeeperOrGuardian` check, so it can do this.

**Proof of Concept.** `test/AuditFindings.t.sol`:
- `test_F01_dustDonationToStrategy_blocksSetStrategy` blocks 11 consecutive migration attempts for 22 wei in total.
- `test_F01_control_migrationWorksWithoutAttacker` is the control.
- `test/AuditFindingsVerify.t.sol::testFuzz_F01_dustAlwaysBlocks` (2,000 runs, APR 0 to 100%, 0 to 5 years, 1 to 1e9 USDC) shows that `deallocate(max)` always empties the strategy and that dust always blocks the swap.
- `test_F01_counter_atomicBatchDefeatsAttack` confirms the operational mitigation.

```solidity
vm.prank(guardian);
vault.deallocate(type(uint256).max);            // strategy now reports 0
vm.prank(attacker);
pool.supply(address(usdc), 2, address(strategy)); // strategy reports 1 wei again
vm.prank(owner);
vm.expectRevert(TidewaterVault.StrategyNotEmpty.selector);
vault.setStrategy(next);
```

**Recommended Mitigation.** Don't require an exact zero. Have `setStrategy` sweep the old strategy itself, and accept a small dust threshold:

```diff
 function setStrategy(IStrategy newStrategy) external nonReentrant onlyOwner {
     IStrategy oldStrategy = strategy;
-    if (address(oldStrategy) != address(0) && oldStrategy.totalAssets() != 0) revert StrategyNotEmpty();
+    _accrueFee();
+    if (address(oldStrategy) != address(0)) {
+        uint256 withdrawable = oldStrategy.maxWithdraw();
+        if (withdrawable != 0) oldStrategy.withdraw(withdrawable, address(this));
+        if (oldStrategy.totalAssets() > STRATEGY_DUST) revert StrategyNotEmpty(); // STRATEGY_DUST: small constant, e.g. 1e3
+    }
     ...
-    _accrueFee();
     strategy = newStrategy;
     _syncTotalAssets();
```

Until the code is fixed, make sure every migration batches `deallocate(type(uint256).max)` and `setStrategy` into one transaction.

---

#### [L-02] Assets with 18 or more decimals get a single virtual share; zero-share deposits are accepted and can be captured

**Severity:** Low (Impact: Medium, Likelihood: Low) · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L177`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L177), [`#L331-L348`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L331-L348) (`deposit`)

**Description.** The inflation defence is `10 ** decimalsOffset` virtual shares:

```solidity
_decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;
```

For USDC that's 10¹². For WETH, DAI or any other 18-decimal asset, and for tokens without `decimals()` (treated as 18), it's **one** virtual share. Meanwhile, the NatSpec says the offset makes inflation attacks unprofitable "for any asset with <= 18 decimals". `deposit` also mints whatever `floor(assets × (S + V) / (TA + 1))` comes to, **including 0**, without reverting.

An attacker who is first into a fresh vault deposits 1 wei (1 share) and donates `D`. Every later deposit below about `totalAssets / 2` then mints 0 shares. The attacker's 1 share is half of the effective supply (1 real + 1 virtual), so redeeming it returns half of everything. The performance fee doesn't help: with a supply of 1, the fee on the donation rounds down to 0 shares.

**Impact.** Users who deposit without checking the shares they get back lose the whole deposit. With several such victims the attack is profitable.
- Donation of 10 ETH, then four victims deposit 4, 6, 9 and 12 ETH and each receives 0 shares. The attacker redeems for **+10.5 ETH of profit**, and the **victims lose 31 ETH**.
- With a single victim the attack isn't profitable, but the victim loses about **2 wei for every 1 wei** the attacker spends.

**Likelihood.** Low for this protocol. The reference deployment is USDC, which `test_F02_control_usdcDeploymentIsSafe` shows is unaffected: a 1 USDC deposit still receives fairly priced shares after a 10M USDC donation. Exploitation needs all of the following:
- a deployment over an 18-decimal asset or one without `decimals()`;
- the attacker being the first depositor, which is easy because `Deploy.s.sol` doesn't seed dead shares;
- victims who don't check the shares they receive: direct calls, routers without slippage protection, or other vaults allocating into this one.

**Proof of Concept.** `test/AuditFindings.t.sol::test_F02_offsetZero_zeroShareDeposits_attackerProfits` and `test_F02_offsetZero_singleVictim_griefing`. The fuzz tests `testFuzz_F02_singleVictim_closedForm` (2,000 runs; the attacker recovers exactly `⌊(D + V + 2) / 2⌋`) and `testFuzz_F02_multiVictim_profitableOnceDepositsExceedDonation` (1,000 runs) are in `test/AuditFindingsVerify.t.sol`.

**Recommended Mitigation.** Revert on zero-output actions, and seed dead shares at deployment:

```diff
 shares = _convertToSharesWithTotals(assets, totalSupply(), newTotalAssets, Math.Rounding.Floor);
+if (shares == 0) revert ZeroShares();
 _deposit(msg.sender, receiver, assets, shares);
```

Apply the same check in `redeem` (`assets == 0`). Alternatively, use a minimum virtual-share offset that doesn't depend on decimals, for example at least 10⁶ virtual shares, as OpenZeppelin recommends for exposed deployments. If the protocol only intends to support assets with fewer than 18 decimals, enforce that in the constructor ([I-08](#i-08-asset-assumptions-are-documented-but-not-enforced)).

---

#### [L-03] `redeem(balanceOf)` reverts on a full exit after a loss

**Severity:** Low (Impact: Low, Likelihood: Medium) · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L682-L695`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L682-L695) (`_maxRedeem`)

**Description.** `_maxRedeem` converts the available liquidity into shares and takes the minimum with the owner's balance:

```solidity
uint256 liquidityShares = _convertToSharesWithTotals(_availableLiquidity(), newTotalSupply, newTotalAssets, Math.Rounding.Floor);
return Math.min(balanceOf(owner_), liquidityShares);
```

Take a fully liquid vault (`L = TA`) and a holder with the whole supply (`B = S`). Then `liquidityShares = ⌊TA·(S + V) / (TA + 1)⌋`, which is less than `S` whenever `S > V·TA`, that is, as soon as the share price has fallen below its initial value. Redeeming the full balance would pay `⌊S·(TA + 1) / (S + V)⌋ = TA`, which liquidity fully covers. But `redeem` enforces the underestimated `maxRedeem`, so it reverts with `ERC4626ExceededMaxRedeem`. The EIP allows `maxRedeem` to underestimate. The problem is that the vault reverts on an exit it could actually pay.

**Impact.** After any loss, the last holder, or any holder with almost the whole supply, can't exit with `redeem(balanceOf(owner))`. Integrations that "withdraw all" this way revert. Users who exit with `redeem(maxRedeem)` leave shares behind: 240,001 shares, worth 0, plus 1 wei, in the PoC. No meaningful value is lost. Holders whose balance is clearly below the total supply are unaffected (`test_E09_doesNotAffectOrdinaryHolders`).

**Likelihood.** Medium. It only needs one loss event (in the PoC, a 240-wei loss) and a large holder who exits completely.

**Proof of Concept.** The erc4626-audit-kit invariant **E09** failed in both configurations (10% fee and no fee). It is reproduced in `test/AdditionalFindings.t.sol::test_E09_soleHolder_redeemBalanceReverts_butIsFullyPayable`:

```solidity
uint256 shares = _dep(alice, 1_000e6);
token.burn(address(vault), 240);                         // small loss, vault fully liquid
assertEq(vault.previewRedeem(shares), vault.totalAssets()); // full exit is payable...
vm.expectRevert(/* ERC4626ExceededMaxRedeem(alice, shares, maxR) */);
vault.redeem(shares, alice, alice);                       // ...but reverts
```

**Recommended Mitigation.** Return the full balance whenever the whole position can be paid out:

```diff
 function _maxRedeem(address owner_, uint256 newTotalSupply, uint256 newTotalAssets) internal view returns (uint256) {
-    uint256 liquidityShares =
-        _convertToSharesWithTotals(_availableLiquidity(), newTotalSupply, newTotalAssets, Math.Rounding.Floor);
-    return Math.min(balanceOf(owner_), liquidityShares);
+    uint256 bal = balanceOf(owner_);
+    uint256 liq = _availableLiquidity();
+    // Liquidity is not the binding limit if the whole position can be paid out.
+    if (_convertToAssetsWithTotals(bal, newTotalSupply, newTotalAssets, Math.Rounding.Floor) <= liq) return bal;
+    uint256 liquidityShares = _convertToSharesWithTotals(liq, newTotalSupply, newTotalAssets, Math.Rounding.Floor);
+    return Math.min(bal, liquidityShares);
 }
```

*Verified:* with this patch the E09 invariant passes in both audit-kit configurations (256 runs, 16,384 calls), and the a16z suites (26 + 26) and the unit tests all pass.

---

#### [L-04] `max*` functions revert when `strategy.totalAssets()` reverts

**Severity:** Low (Impact: Low, Likelihood: Low) · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L248-L272`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L248-L272), [`#L213-L217`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L213-L217), [`#L698`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L698); README line 50

**Description.** The README (line 50) says `maxWithdraw` and `maxRedeem` wrap the strategy call in `try/catch` "so these never revert". The NatSpec at `#L698` says "max* functions never revert". In fact only `strategy.maxWithdraw()` is wrapped (`_availableLiquidity`). Before that point, all four limit functions call `totalAssets()`, either directly (`maxDeposit`) or through `_accruedFeeShares()`, and `totalAssets()` calls `strategy.totalAssets()` unguarded. When it reverts, `maxDeposit`, `maxMint`, `maxWithdraw` and `maxRedeem` all revert. The only exception is while the vault is paused, because `if (paused()) return 0` short-circuits first.

The README contradicts itself. Line 66 says accounting views deliberately revert, to avoid mispricing shares. That reasoning applies to pricing (`convert*`, `preview*`, the actions) but not to limits: a `max*` that returns 0 can't be used to mint cheaply.

**Impact.** EIP-4626 says the `max*` functions "MUST NOT revert". Routers, aggregators and front ends that call them to check whether an action is possible get a revert instead of 0.

**Likelihood.** Low. `IStrategy` requires `totalAssets()` not to revert, and the shipped strategy only calls `pool.balanceOf`. This needs a strategy that breaks its own specification, or a pool whose `balanceOf` reverts (paused, mid-upgrade, or exploited).

**Proof of Concept.** `test/DocumentationMismatch.t.sol`:
- `test_maxFunctions_revertWhenStrategyTotalAssetsReverts` shows all four reverting.
- `test_maxFunctions_returnZeroWhenPausedEvenIfStrategyBroken` and `test_maxWithdraw_survivesWhenOnlyStrategyMaxWithdrawReverts` are controls.

**Recommended Mitigation.** Return 0 from the limit functions when the strategy can't report. Keep the pricing paths reverting:

```diff
 function maxWithdraw(address owner_) public view returns (uint256) {
-    if (paused()) return 0;
+    if (paused() || !_strategyReports()) return 0;
     ...
 }
+
+function _strategyReports() internal view returns (bool) {
+    IStrategy s = strategy;
+    if (address(s) == address(0)) return true;
+    try s.totalAssets() returns (uint256) { return true; } catch { return false; }
+}
```

Apply the same change to `maxDeposit`, `maxMint` and `maxRedeem`. *Verified:* the PoC fails as expected after the change, and the unit, a16z and PoC suites still pass. If the current behaviour is intended, correct README line 50 and the NatSpec at `#L698` instead.

---

### 8.2 Informational

#### [I-01] The owner can move all vault assets to an arbitrary strategy, and privileged actions have no delay

**Severity:** Informational (centralization) · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L425-L453`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L425-L453), [`#L471-L493`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L471-L493)

**Description.** `setStrategy` accepts any contract that reports the right `asset()` and `vault()`. The owner also passes the keeper and guardian checks. In a single batched transaction, the owner can:
1. call `deallocate(type(uint256).max)`;
2. call `setStrategy(malicious)`;
3. call `allocate(idleBalance)`.

The malicious strategy pulls the approved assets and sends them anywhere. This takes **all** vault assets, idle balance included, not only what was in the strategy. The strategy can keep reporting a plausible `totalAssets()`, so the problem only shows when withdrawals fail.

There is no timelock on `setStrategy`, `setPerformanceFee` or `setFeeRecipient`. The guardian can `pause()`, which also blocks withdrawals, with no maximum duration, and only the owner can unpause. The keeper and guardian can't take funds: the keeper only moves assets between the vault and the strategy the owner set.

**Proof of Concept.** `test/AdditionalFindings.t.sol::test_owner_stealsIdleAndStrategyFunds_inOneBatch`: the owner ends up with all 1,000,000 USDC deposited, of which 600,000 had been allocated and 400,000 were idle.

**Recommendation.**
- Put the owner's configuration functions (at least `setStrategy`, `setPerformanceFee` and `setFeeRecipient`) behind a timelock, for example OpenZeppelin's `TimelockController`, so users can exit before a change takes effect.
- Consider an allowlist of audited strategy implementations.
- Bound the pause duration, or keep withdrawals open while deposits are paused.
- Document the trust assumptions for users.

---

#### [I-02] No way to detach a strategy whose `totalAssets()` reverts, which freezes all funds, including idle

**Severity:** Informational · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L213-L217`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L213-L217), [`#L471-L477`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L471-L477)

**Description.** Every action calls `strategy.totalAssets()` through `totalAssets()`: `deposit`, `mint`, `withdraw`, `redeem`, `accrueFee`, `allocate`, `deallocate`, `setPerformanceFee` and `setFeeRecipient`. `setStrategy` also calls it on the old strategy. If it starts reverting, for example because the pool is paused, upgraded or exploited, all of these revert, and nothing in the contract can remove the strategy. Funds sitting idle in the vault, which have nothing to do with the strategy, can no longer be withdrawn either. The README documents that accounting views revert in this case (see [Appendix E](#appendix-e-acknowledged-design-decisions)), but not that no recovery path exists. Combined with [L-01](#l-01-anyone-can-block-strategy-migration-and-detachment-by-supplying-dust-on-behalf-of-the-current-strategy), an attacker can keep a strategy that has already been emptied attached until this happens.

**Proof of Concept.** `test/AuditFindings.t.sol::test_F01_escalation_brokenOldPool_freezesAllIdleFunds`. After the guardian moves everything back to idle and the pool's `balanceOf` starts reverting, `redeem`, `withdraw` and `setStrategy(address(0))` all revert, with more than 100k USDC idle in the vault.

**Recommendation.** Add an emergency detach that never calls into the strategy. Restrict it to the owner, and preferably require the vault to be paused:

```solidity
function emergencyDetachStrategy() external onlyOwner whenPaused {
    emit StrategyUpdated(address(strategy), address(0));
    strategy = IStrategy(address(0));
    lastTotalAssets = _asset.balanceOf(address(this)); // writes off what the strategy reported
}
```

Whatever is stuck in the strategy is written off and the share price drops. Assets recovered later can be swept back into the vault as a donation.

---

#### [I-03] Performance fee is truncated to zero when fees are accrued frequently

**Severity:** Informational · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L619`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L619), [`#L599`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L599)

**Description.** `feeAssets = (newTotalAssets − last) × fee / BPS` rounds down, but `lastTotalAssets` moves forward anyway. At a 10% fee, an accrual with less than 10 wei of yield charges nothing, and that yield is never charged later. `accrueFee()` is permissionless, and every user action truncates the same way.

**Impact.** The protocol loses fees on small or slow-growing vaults. A 1,000 USDC vault at 10% APR on a chain with 2-second blocks earns the treasury **1,140 wei** over one hour when nobody pokes it, and **0** when `accrueFee()` is called every block. The amounts are tiny, and the attacker pays far more in gas than they save.

**Proof of Concept.** `test/AuditFindings.t.sol::test_F03_feeTruncation_pokingEveryBlockZeroesFee`. `test/AuditFindingsVerify.t.sol::testFuzz_F03_truncation` (TVL 100 to 5,000 USDC, block time 1 to 12 s) shows the fee is always exactly 0 whenever each accrual's yield is under 10 wei.

**Recommendation.** Keep the checkpoint where it is when nothing was charged, so small amounts of yield add up until a fee can be taken:

```diff
 (feeShares, newTotalAssets) = _accruedFeeShares();
+if (feeShares == 0 && performanceFee != 0 && newTotalAssets > lastTotalAssets) return newTotalAssets;
 if (feeShares != 0) _mint(feeRecipient, feeShares);
 lastTotalAssets = newTotalAssets;
```

*Verified:* with this change both F-03 PoCs fail (the fee is now charged), and the unit, a16z and other PoC suites pass. Loss handling is unchanged.

---

#### [I-04] `maxMint` and `mint()` overflow-revert with a very large finite deposit cap

**Severity:** Informational · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L652-L666`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L652-L666), [`#L520-L523`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L520-L523)

**Description.** Only `depositCap == type(uint256).max` counts as "uncapped". For any other cap, `_maxMint` converts the whole remaining cap into shares with `Math.mulDiv`, which reverts when the result exceeds `2²⁵⁶ − 1`. For USDC (about 10¹² shares per base unit), any cap above `type(uint256).max / 1e12`, roughly 1.16 × 10⁶⁵, makes `maxMint` revert. Values an owner might pick to mean "effectively uncapped", such as `type(uint256).max − 1` or `2**255`, trigger it. Because `mint()` calls the same `_maxMint`, **`mint` then reverts for every amount**, while `deposit` keeps working. This contradicts README line 67 ("views never overflow-revert") and the EIP's rule that `max*` "MUST NOT revert".

The same happens with 18-decimal assets once a loss has pushed the share/asset ratio above 1: `test_DM03_18decimals_overflowsAfterLoss`.

**Likelihood.** Only a cap chosen by the owner triggers this. Realistic caps, such as `type(uint128).max`, are far below the threshold, and the owner can fix it straight away with `setDepositCap`.

**Proof of Concept.** `test/DocumentationMismatch.t.sol`: `test_maxMint_overflowsWithHugeFiniteCap`, `test_maxMint_overflowThreshold` (the cap `type(uint256).max / 1e12` works, one wei more reverts) and `test_mintAction_revertsWithHugeFiniteCap_depositWorks`. Also `test/AdditionalFindings.t.sol::test_DM03_18decimals_overflowsAfterLoss`.

**Recommendation.** In the constructor and in `setDepositCap`, accept only `type(uint256).max` or a cap at or below `type(uint128).max`. Alternatively, make `_maxMint` return `type(uint256).max` instead of overflowing.

---

#### [I-05] README states that shares always have 18 decimals

**Severity:** Informational · **Status:** Open
**Location:** README lines 36-37; [`src/TidewaterVault.sol#L177`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L177), [`#L199`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L199)

**Description.** The README says `decimalsOffset = 18 − assetDecimals` and "Shares always have 18 decimals". For an asset with more than 18 decimals the offset is 0, so share decimals equal the asset's decimals: 24 for a 24-decimal token (`test/DocumentationMismatch.t.sol::test_shareDecimals_assetWith24Decimals`). The NatSpec at `#L24-L25` is correct; the README isn't. The README's broader statement that virtual shares make first-depositor attacks unprofitable also doesn't hold when the offset is 0 ([L-02](#l-02-assets-with-18-or-more-decimals-get-a-single-virtual-share-zero-share-deposits-are-accepted-and-can-be-captured)).

**Recommendation.** Change the README to "`decimalsOffset = max(0, 18 − assetDecimals)`; shares have 18 decimals for assets with ≤ 18 decimals". Or reject assets with more than 18 decimals in the constructor.

---

#### [I-06] Zero-amount actions on behalf of arbitrary owners emit misleading events

**Severity:** Informational · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L331-L413`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L331-L413), [`#L556-L573`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L556-L573)

**Description.** Any account can call `redeem(0, receiver, victim)` or `withdraw(0, receiver, victim)` without an allowance: `_spendAllowance(owner, caller, 0)` succeeds. Any account can also call `deposit(0, victim)`. Each of these succeeds and emits `Withdraw(caller, receiver, victim, 0, 0)` or `Deposit(caller, victim, 0, 0)`, plus a zero-value `Transfer`. No state changes beyond the permissionless fee accrual. OpenZeppelin's reference `ERC4626` behaves the same way.

**Impact.** Off-chain indexers, monitors and notification systems that key on these events can be spammed, or fooled into showing activity on accounts the caller doesn't control.

**Proof of Concept.** `test/AdditionalFindings.t.sol::test_zeroAmountActions_onBehalfOfStranger_succeedAndEmit`.

**Recommendation.** Revert on zero `assets` or `shares` in all four actions. This also covers the zero-share case in [L-02](#l-02-assets-with-18-or-more-decimals-get-a-single-virtual-share-zero-share-deposits-are-accepted-and-can-be-captured). Otherwise, document that off-chain consumers should ignore zero-amount events.

---

#### [I-07] Any depositor can fill the deposit cap and block other users

**Severity:** Informational · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L644-L650`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L644-L650)

**Description.** The deposit cap is global. Any account can deposit the remaining capacity, by front-running other depositors if needed. That sets `maxDeposit` and `maxMint` to 0 for everyone else. The attacker keeps their shares, earns yield, and can exit later at no loss beyond rounding. Donating to the vault reaches the cap too, but that costs the donation.

**Proof of Concept.** `test/AdditionalFindings.t.sol::test_capSquatting_blocksOthers_atNoCost`: the attacker fills the cap, Bob's `deposit` and `mint` revert, and the attacker later redeems within 1 wei of what they deposited.

**Recommendation.** Every vault with a global cap has this property. If fair access matters, consider per-account caps or allowlisted deposits during capped phases. Otherwise, acknowledge it.

---

#### [I-08] Asset assumptions are documented but not enforced

**Severity:** Informational · **Status:** Open
**Location:** [`src/TidewaterVault.sol#L158-L186`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L158-L186)

**Description.** The vault's accounting only holds for a narrow class of assets, and the constructor checks none of the assumptions:
- **Fee-on-transfer and rebasing tokens** break the 1:1 relation between `assets` and the balance actually received or held. The README says these are unsupported.
- **Assets with 18 or more decimals, or without `decimals()`,** get the weakened inflation defence ([L-02](#l-02-assets-with-18-or-more-decimals-get-a-single-virtual-share-zero-share-deposits-are-accepted-and-can-be-captured)) and the decimals mismatch ([I-05](#i-05-readme-states-that-shares-always-have-18-decimals)).
- **Tokens with transfer hooks** (ERC-777 style) put the vault's reentrancy reasoning into play. Every mutating entry point is `nonReentrant`, but views are not.
- **External risks of standard stablecoins.** USDT has a fee switch, currently set to 0; if it were turned on, USDT would behave as a fee-on-transfer token. USDC's issuer can pause transfers or blocklist the vault or strategy, which would freeze all funds. These are accepted external risks, but users should be told about them.

**Recommendation.** Document an explicit allowlist of supported assets: standard, non-rebasing, fee-free ERC-20s with fewer than 18 decimals. Enforce what can be enforced in the constructor, for example `require(success && assetDecimals < 18)`. Add the issuer and fee-switch risks to the user-facing risk disclosures.

---

### 8.3 Gas Optimizations

Measured with `test/GasBenchmark.t.sol`, run as `forge test --match-contract GasBenchmark --isolate`. `--isolate` runs every call as its own transaction, including the 21k intrinsic gas and refunds. The setup is a 100k USDC position, 90k of it allocated, with 30 days of yield. Each optimization was measured on its own against the unmodified baseline, and the four together were run against the full test suite with no new failures. All numbers below were reproduced independently.

**Combined effect of G-01 to G-04**

| Scenario | Before | After | Δ gas | Δ % |
|---|---:|---:|---:|---:|
| `deposit` (new user, yield pending) | 137,228 | 132,362 | −4,866 | −3.55% |
| `deposit` (existing user, no yield) | 91,388 | 87,178 | −4,210 | −4.61% |
| `mint` (new user, yield pending) | 138,466 | 133,272 | −5,194 | −3.75% |
| `withdraw` (from idle) | 127,155 | 121,961 | −5,194 | −4.08% |
| `withdraw` (pulls from strategy) | 143,925 | 138,731 | −5,194 | −3.61% |
| `redeem` (from idle) | 127,183 | 121,989 | −5,194 | −4.08% |
| `redeem` (pulls from strategy) | 143,953 | 138,759 | −5,194 | −3.61% |
| `redeem` (small holder, full exit) | 93,667 | 89,129 | −4,538 | −4.84% |
| `allocate` | 164,128 | 139,287 | −24,841 | −15.14% |
| `deallocate` | 123,504 | 118,966 | −4,538 | −3.67% |
| `accrueFee` (yield pending) | 89,961 | 85,423 | −4,538 | −5.04% |
| `previewDeposit` (view) | 34,146 | 31,185 | −2,961 | −8.67% |
| `maxWithdraw` (view) | 47,093 | 44,132 | −2,961 | −6.29% |

#### [G-01] Use `ReentrancyGuardTransient`

**Location:** [`src/TidewaterVault.sol#L12`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L12), [`#L33-L39`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L33-L39)

The storage-based guard costs a cold `SLOAD` plus two `SSTORE`s on every guarded call, and only part of that is refunded. OpenZeppelin 5.1 ships `ReentrancyGuardTransient`, which uses EIP-1153 `TLOAD`/`TSTORE`.

```diff
-import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
+import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
 ...
-    ReentrancyGuard
+    ReentrancyGuardTransient
```

**Saving:** −1,905 gas on every guarded call; −3,764 on `allocate`. **Requirement:** the target chain must support EIP-1153. The project already compiles for `cancun`.

#### [G-02] Pack `strategy` and `performanceFee` into one storage slot

**Location:** [`src/TidewaterVault.sol#L66`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L66), [`#L78`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L78), [`#L180`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L180), [`#L502`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L502)

Every fee accrual reads both `strategy` (in `totalAssets()`) and `performanceFee`. `performanceFee` can never exceed `MAX_PERFORMANCE_FEE = 2_000`, so it fits in a `uint16` next to the 20-byte address.

```diff
 IStrategy public strategy;
+uint16 public performanceFee;
 address public keeper;
 ...
-uint256 public performanceFee;
 ...
-performanceFee = performanceFee_;
+performanceFee = uint16(performanceFee_); // safe: <= MAX_PERFORMANCE_FEE checked above
 ...
-performanceFee = newFee;
+performanceFee = uint16(newFee);          // safe: <= MAX_PERFORMANCE_FEE checked above
```

**Saving:** −1,977 gas on every action and every fee-simulating view. The getter's ABI type changes to `uint16`. The encoding stays the same 32 bytes.

#### [G-03] Cache `10 ** _decimalsOffset` in an immutable

**Location:** [`src/TidewaterVault.sol#L59`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L59), [`#L177`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L177), [`#L629`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L629), [`#L721`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L721), [`#L736`](ERC-4626-vault-completely-AI-made/src/TidewaterVault.sol#L736)

The checked exponentiation runs on every share/asset conversion: two to four times per action.

```diff
 uint8 private immutable _decimalsOffset;
+uint256 private immutable _virtualShares;
 ...
 _decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;
+_virtualShares = 10 ** _decimalsOffset;
 ...
-newTotalSupply + 10 ** _decimalsOffset
+newTotalSupply + _virtualShares
```

**Saving:** −328 gas per conversion: −656 to −1,312 per action, and −984 on `previewDeposit`, `maxWithdraw` and `maxRedeem`.

#### [G-04] Approve the immutable pool once in the strategy constructor

**Location:** [`src/strategies/LendingPoolStrategy.sol#L32-L37`](ERC-4626-vault-completely-AI-made/src/strategies/LendingPoolStrategy.sol#L32-L37), [`#L52`](ERC-4626-vault-completely-AI-made/src/strategies/LendingPoolStrategy.sol#L52)

`deposit` calls `forceApprove(pool, assets)` on every allocation, so the allowance goes zero → nonzero → zero each time. `pool` is immutable, and the strategy never keeps idle underlying between calls, so a single max approval exposes nothing new.

```diff
 constructor(address asset_, address vault_, ILendingPool pool_) {
     ...
     pool = pool_;
+    IERC20(asset_).forceApprove(address(pool_), type(uint256).max);
 }
 function deposit(uint256 assets) external onlyVault {
     IERC20(asset).safeTransferFrom(vault, address(this), assets);
-    IERC20(asset).forceApprove(address(pool), assets);
     pool.supply(asset, assets, address(this));
 }
```

**Saving:**
- −18,971 gas on `allocate` with a token that never spends an unlimited allowance (the OpenZeppelin mock).
- −16,381 gas with a USDC-like token, which decrements the allowance on every `transferFrom`.

Tokens with 96-bit allowances, such as UNI and COMP, special-case `type(uint256).max`, so the approval works for them too.

**Considered and rejected**

| Change | Measured | Reason rejected |
|---|---|---|
| Skip the strategy liquidity query in `_maxWithdraw`/`_maxRedeem` when idle covers the position | −7,449 when idle covers the position; +29 (withdraw) or +1,093 (redeem) when it doesn't | Mathematically equivalent, so there's no security impact. But the benefit depends on how much idle buffer the keeper keeps, and redeems get more expensive when the shortcut misses. It would also have to be reconciled with the [L-03](#l-03-redeembalanceof-reverts-on-a-full-exit-after-a-loss) fix. |
| Unlimited approval from the vault to the strategy | −18,955 on `allocate` | Security regression: the strategy can be replaced, and a standing allowance would expose all idle user funds. |
| Emit `FeeAccrued` only when fees are minted | −1,325 when no fee accrues | Changes observable behaviour that indexers may rely on. |
| Remove the second `lastTotalAssets` write in `_deposit` | −117 | Negligible. |

---

## 9. Appendices

### Appendix A: Tooling

| Tool | Version / configuration | Use |
|---|---|---|
| Foundry (forge) | 1.5.1-stable | Build, unit, fuzz and invariant tests; gas benchmarks (`--isolate`) |
| Slither | 0.11.3 | Static analysis, entry-point printer |
| Mythril | v0.24.8 | Symbolic execution of both contracts |
| a16z erc4626-tests | `lib/erc4626-tests` | ERC-4626 property suite, run twice (all idle; half allocated) |
| erc4626-audit-kit | `lib/erc4626-audit-kit` | 47 stateless properties, plus stateful invariants E01 to E09 over random deposit, exit, yield and loss histories; fee and no-fee configurations |
| Claude (Opus 5.5) | AI-assisted review | Pattern review for unprivileged exploit paths, gas optimization candidates, and documentation-vs-code comparison. Every result was reproduced or rejected by hand. |

### Appendix B: Static Analysis Triage

**Slither** (`slither . --exclude-dependencies`)

| Detector | Location | Triage |
|---|---|---|
| `arbitrary-send-erc20` | `LendingPoolStrategy.deposit` (`#L51`) | False positive: `from` is the immutable `vault`, and only the vault can call the function (`onlyVault`). |
| `incorrect-equality` | `_maxMint` (`#L657`), `remaining == type(uint256).max` | False positive for this detector: it's a sentinel comparison, not a manipulable balance. The neighbouring overflow is reported as [I-04](#i-04-maxmint-and-mint-overflow-revert-with-a-very-large-finite-deposit-cap). |
| `reentrancy-no-eth` | `allocate`, `deallocate`: `lastTotalAssets` written after the strategy call | False positive: both are `nonReentrant` and privileged, the strategy is owner-set and trusted, and `totalAssets` doesn't change across the call except for rounding. |
| `missing-zero-check` | `setKeeper`, `setGuardian` | Intended: setting the zero address disables the role. |
| `pragma`, `low-level-calls` | Mixed OpenZeppelin pragmas; `_tryGetAssetDecimals` staticcall | Not an issue: dependency pragmas, and a deliberate, safely handled `staticcall`. |
| `incorrect-exp`, `divide-before-multiply` | OpenZeppelin `Math.mulDiv` / `invMod` (dependency) | False positive: intentional arithmetic in an audited library. |

**Mythril**

| Result | Location | Triage |
|---|---|---|
| `TidewaterVault` | | No issues detected. |
| SWC-107 External Call To User-Supplied Address (×4) | `LendingPoolStrategy.withdraw`/`deposit` → `pool`, `asset` | False positive: `pool` and `asset` are immutables set by the deployer, and the functions are `onlyVault`. Mythril treats constructor arguments as user-controlled. |
| SWC-113 Multiple Calls in a Single Transaction (×2) | `LendingPoolStrategy.maxWithdraw`, `deposit` | False positive: these are calls to trusted, immutable contracts. One of them failing is covered by [L-04](#l-04-max-functions-revert-when-strategytotalassets-reverts) and [I-02](#i-02-no-way-to-detach-a-strategy-whose-totalassets-reverts-which-freezes-all-funds-including-idle). |
| SWC-101 Integer Arithmetic Bugs (×3, count varies between runs) | `LendingPoolStrategy.maxWithdraw` (`pool.availableLiquidity` call, compiler-generated ABI decoding) | False positive: `maxWithdraw` only returns `Math.min` of two view calls and does no arithmetic of its own. Mythril flags the handling of the call's return data and the compiler's ABI decoder, and Solidity 0.8 arithmetic is checked anyway. |

### Appendix C: Test Suite Results

All results below are for the unmodified contracts.

| Suite | Result |
|---|---|
| `test/TidewaterVault.t.sol` (unit and fuzz) | 23 / 23 pass |
| `test/ERC4626Compliance.t.sol`: a16z suite, all idle | 26 / 26 pass |
| `test/ERC4626Compliance.t.sol`: a16z suite, half allocated | 26 / 26 pass |
| `test/Audit4626.t.sol`: audit kit, 10% fee | 93 pass, **1 fail (E09 → [L-03](#l-03-redeembalanceof-reverts-on-a-full-exit-after-a-loss))**, 2 skipped (E05, E08 don't apply when fees are charged) |
| `test/Audit4626.t.sol`: audit kit, no fee | 95 pass, **1 fail (E09 → [L-03](#l-03-redeembalanceof-reverts-on-a-full-exit-after-a-loss))** |
| `test/AuditFindings.t.sol`: PoCs for L-01, L-02, I-02, I-03 | 7 / 7 pass |
| `test/AuditFindingsVerify.t.sol`: fuzzed PoC conditions and counter-arguments | 7 / 7 pass |
| `test/DocumentationMismatch.t.sol`: PoCs for L-04, I-04, I-05 | 8 / 8 pass |
| `test/AdditionalFindings.t.sol`: PoCs for L-03, I-01, I-04, I-06, I-07 | 6 / 6 pass |

**Reproduce:**

```bash
cd ERC-4626-vault-completely-AI-made
forge test --match-path "test/{AuditFindings,AuditFindingsVerify,DocumentationMismatch,AdditionalFindings}.t.sol" -vv
python3 lib/erc4626-audit-kit/report/audit4626.py --match-contract Audit4626 --md erc4626-report.md
forge test --match-contract GasBenchmark --isolate && cat snapshots/TidewaterGas.json
```

### Appendix D: Areas Reviewed With No Findings

| Area | Conclusion |
|---|---|
| Inflation attack on 6- and 8-decimal assets (offset 12 / 10) | Infeasible: needs a donation about 10¹² (10¹⁰) times the victim's deposit. Confirmed by audit-kit C70 and C71. |
| Rounding drain through deposit/mint/withdraw/redeem loops | All four round in the vault's favour. `mint` charges at least 1 wei and `withdraw` burns at least 1 share. Audit-kit C30 to C33 pass. |
| Parity between previews/limits and actions | Views and actions use the same post-fee totals. `withdraw(maxWithdraw)` and `redeem(maxRedeem)` stay within balance and liquidity. |
| Fee sniping and JIT deposits around accrual | Accrual runs before the share math in every action, and yield is continuous (index-based), so there's no step change to sandwich. |
| Charging the fee on principal | `lastTotalAssets` moves exactly with deposits and withdrawals. Strategy rounding only pushes `totalAssets` below the checkpoint, which favours users. |
| Share transfers and per-user accounting | There's no per-user state beyond ERC-20 balances, so free transfers, approvals and `transferFrom` can't affect the accounting. |
| Allowance handling | Third-party `withdraw` and `redeem` spend exactly the burned shares from the allowance (C50 to C53). |
| Reentrancy and read-only reentrancy | All mutating vault entry points are `nonReentrant`. During external calls, only trusted contracts (strategy, pool, hook-free asset) get control. |
| Pause coverage | It blocks deposit, mint, withdraw, redeem and `allocate`. `deallocate` and `accrueFee` correctly stay available. |
| Access control | Every privileged function has the right modifier. Ownership transfer is two-step. |
| Fee recipient and fee configuration | `setPerformanceFee` and `setFeeRecipient` settle accrued fees under the old settings first. A zero recipient with a nonzero fee is rejected. |
| Donations to the vault or the strategy | They count as yield (documented). The donor always loses. They're only useful as a building block for L-01 and L-02. |
| Bank run on an illiquid pool | Inherent to any pooled vault built on a lending market. `max*` correctly reflect the available liquidity. |

### Appendix E: Acknowledged Design Decisions

The README documents the following behaviours as intentional, so they aren't reported as findings:

- **No high-water mark.** After a loss, the recovery back to the previous level is charged the performance fee (same as MetaMorpho). Any interaction during the loss sets a new, lower checkpoint.
- **Donations count as yield** and are charged the fee.
- **Fee-on-transfer and rebasing tokens are not supported** (see [I-08](#i-08-asset-assumptions-are-documented-but-not-enforced)).
- **Pause is global.** It also blocks withdrawals and redemptions (see [I-01](#i-01-the-owner-can-move-all-vault-assets-to-an-arbitrary-strategy-and-privileged-actions-have-no-delay)).
- **`totalAssets` trusts the strategy.** Accounting views revert when the strategy reverts (see [L-04](#l-04-max-functions-revert-when-strategytotalassets-reverts) and [I-02](#i-02-no-way-to-detach-a-strategy-whose-totalassets-reverts-which-freezes-all-funds-including-idle) for the consequences).
- **The fee recipient's balance changes during other users' actions,** because any interaction can mint fee shares to the treasury.

---

*End of report.*
