# Tidewater Vault — unprivileged-attacker audit

**Scope:** `src/TidewaterVault.sol`, plus the parts of `src/strategies/LendingPoolStrategy.sol` and
`src/interfaces/ILendingPool.sol` it relies on.
**Threat model:** the attacker has no role (not owner, keeper, guardian or fee recipient). Privileged roles are trusted.
**PoCs:** `test/AuditFindings.t.sol`. Run them with `forge test --match-contract AuditFindingsTest -vv` (7/7 pass).
**Second-pass verification:** `test/AuditFindingsVerify.t.sol` (7/7 pass) plus mutation testing (see the end of this file).

| ID | Title | Severity | Applies to the USDC deployment? |
|---|---|---|---|
| F-01 | Dust supplied on behalf of the old strategy blocks `setStrategy` (migration and detach) | **Low** (re-rated from Medium after verification, see below) | Yes |
| F-02 | 18-decimal assets get `decimalsOffset = 0`: deposits that round to 0 shares are accepted and an attacker collects them | Medium, conditional | No, only for 18-decimal (or `decimals()`-less) assets |
| F-03 | Fee truncation: calling `accrueFee()` often zeroes the performance fee on small vaults | Informational | Yes, negligible value |

Already known from the earlier erc4626-audit-kit run (not repeated here): **E09**, where `redeem(balanceOf)` reverts on a
full exit after a loss.

---

## F-01: Anyone can block strategy migration and detachment with a few wei

**Location:** `TidewaterVault.sol:476`

```solidity
if (address(oldStrategy) != address(0) && oldStrategy.totalAssets() != 0) revert StrategyNotEmpty();
```

`setStrategy` requires the old strategy to hold exactly 0. `LendingPoolStrategy.totalAssets()` is
`pool.balanceOf(asset, strategy)`. The pool interface the protocol integrates with lets anyone credit any address
(`ILendingPool.supply(asset, amount, onBehalfOf)`, `ILendingPool.sol:10`, same as Aave v3). Aave aTokens can also simply be
transferred to the strategy.

**Attack.** The migration flow (README, `test_setStrategy_requiresEmptyStrategy`) takes two transactions, usually from two
roles: keeper or guardian calls `deallocate(type(uint256).max)`, then the owner (a multisig) calls `setStrategy`. In
between, the attacker calls `pool.supply(asset, 2, oldStrategy)`. The old strategy now reports 1 wei and `setStrategy`
reverts with `StrategyNotEmpty`. That includes `setStrategy(address(0))`, which is the only way to detach. The attacker
repeats this for each retry. Each round costs 2 wei plus gas.

**Impact.**
- The protocol can't move to a new strategy or detach the current one, for as long as the attacker keeps going.
- Escalation (`test_F01_escalation_brokenOldPool_freezesAllIdleFunds`): the detach is most needed when the pool looks
  unsafe. The guardian pulls all funds back to idle, and the attacker keeps the old strategy attached with dust. If the old
  pool's `balanceOf` then starts reverting (paused, upgraded or exploited), `totalAssets()` reverts. Every `deposit`,
  `withdraw` and `redeem` reverts with it, and so does the owner's `setStrategy`, because it calls the same
  `oldStrategy.totalAssets()`. All user funds sit idle in the vault and can't be reached. The external failure isn't
  attacker-controlled; what the attacker controls is removing the escape hatch beforehand.

**PoC:** `test_F01_dustDonationToStrategy_blocksSetStrategy` blocks 11 migration attempts for 22 wei in total.
`test_F01_control_migrationWorksWithoutAttacker` is the control.

**Mitigation.** Don't require `totalAssets() == 0`. Either:
- let `setStrategy` sweep the old strategy itself (`s.withdraw(s.maxWithdraw(), address(this))`) and accept a dust
  threshold; or
- add a forced-detach path that doesn't call into the old strategy and writes off whatever it still reports.

An owner multisig that batches `deallocate(max)` and `setStrategy` in one transaction avoids the front-run, because the
batch sweeps the attacker's dust. Nothing in the code or docs requires that, though, and it fails anyway when pool
liquidity is below the strategy's balance.

---

## F-02: With an 18-decimal asset, the inflation attack works again and zero-share deposits are accepted

**Location:** `TidewaterVault.sol:177` (offset), `:331-348` (`deposit` has no `shares != 0` check)

```solidity
_decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;
```

The protection is `10**decimalsOffset` virtual shares. For USDC that's 1e12. For WETH, DAI or any 18-decimal asset, and for
tokens without `decimals()` (treated as 18), it's **1 virtual share**. The NatSpec says the virtual offset makes inflation
attacks unprofitable "for any asset with <= 18 decimals". `deposit` also mints whatever `floor(...)` gives, including 0.

**Attack** (`test_F02_offsetZero_zeroShareDeposits_attackerProfits`, 18-decimal asset, 10% fee):
1. The attacker deposits 1 wei (1 share) and transfers 10 ETH directly to the vault. The performance fee on this
   "yield" rounds to 0 shares because supply = 1, so no fee is taken.
2. Any later deposit below `totalAssets/2` mints **0 shares** without reverting. Four users deposit 4, 6, 9 and 12 ETH and
   all receive 0 shares.
3. The attacker's 1 share is half of the effective supply (1 real + 1 virtual). Redeeming it returns 20.5 ETH:
   **+10.5 ETH profit, and the victims lose 31 ETH.**

With a single victim (`test_F02_offsetZero_singleVictim_griefing`) the attack isn't profitable, but it's cheap griefing:
the victim loses about 2 wei for every 1 wei the attacker burns. The multi-victim version needs depositors that don't check
the share amount: direct contract calls, routers without slippage checks, or other vaults allocating into this one.
ERC-4626 itself has no slippage parameter.

`test_F02_control_usdcDeploymentIsSafe` shows that the same attack against the 6-decimal deployment is infeasible.

**Mitigation.** Enforce a minimum offset (for example, always at least 1e6 virtual shares, as OZ recommends for exposed
deployments), and/or revert in `deposit` when `shares == 0` (and in `redeem` when `assets == 0`). A dead-shares seed
deposit at deployment also works.

---

## F-03 (informational): `accrueFee()` poking truncates the performance fee to 0

**Location:** `TidewaterVault.sol:619` and `:599`

`feeAssets = (newTotalAssets - last) * fee / BPS` rounds down, but `lastTotalAssets` advances anyway. At a 10% fee, any
accrual with less than 10 wei of yield charges nothing, and that yield is never charged later. `accrueFee()` is
permissionless.

**PoC** (`test_F03_feeTruncation_pokingEveryBlockZeroesFee`): a 1,000 USDC vault at 10% APR on a 2-second-block L2.
Over one hour, the treasury gets 1,140 wei of fee when nobody pokes, and **0** when `accrueFee()` is called every block.

**Impact.** The protocol loses fees on small or low-yield vaults. The value is tiny (fractions of a cent per hour here) and
gas costs more than the attacker saves, so this is informational. Every user interaction also truncates up to
`BPS/fee - 1` wei. **Fix:** carry the remainder forward. Only advance `lastTotalAssets` by
`feeAssets * BPS / fee` worth of yield, or skip the checkpoint update when `feeShares == 0`.

---

## Reviewed and ruled out

| Area | Why it isn't exploitable by an unprivileged account |
|---|---|
| Inflation attack on USDC/WBTC (offset 12/10) | Needs a donation about 1e12 (1e10) times the victim's deposit. |
| Rounding drain via deposit/mint/withdraw/redeem loops | All four round in the vault's favor; `mint` charges at least 1 wei, `withdraw` burns at least 1 share. |
| Preview/max ↔ action mismatch | Views and actions use the same post-fee totals; `withdraw(maxWithdraw)` and `redeem(maxRedeem)` can't exceed the balance or liquidity. |
| Fee sniping / JIT around fee accrual | Accrual runs before share math in every action. Yield is continuous (index-based), so there's no step to sandwich. |
| Making the vault charge fees on principal | `lastTotalAssets` moves exactly with deposits and withdrawals. Strategy rounding only pushes `totalAssets` *below* the checkpoint, which favors users. |
| Strategy-withdraw rounding socialized | About 1 to 2 wei per withdrawal that pulls from the strategy; uneconomic. |
| Reentrancy / read-only reentrancy | All mutating entry points are `nonReentrant`. The asset is assumed hook-free (fee-on-transfer and rebasing tokens aren't supported). |
| Donations (to the vault or the strategy) | Count as yield (documented). The donor always loses. They're only usable for the F-01 / F-02 vectors above. |
| Loss front-running / bank run on illiquid pool | Inherent to any pooled vault on a lending market, not specific to this code. |
| Cap griefing via donation | Possible, but it costs the attacker the donation, which mostly goes to existing holders. |

---

## Second-pass verification

Goal: try to disprove each finding.

**1. Fuzzing the PoC conditions** (`test/AuditFindingsVerify.t.sol`):

| Test | Runs | Result |
|---|---|---|
| `testFuzz_F01_dustAlwaysBlocks`: APR 0-100%, 0-5 years elapsed, 1 to 1e9 USDC positions | 2000 | `deallocate(max)` always empties the strategy without an attacker, and `ceil(index) + 1` wei of dust always blocks `setStrategy` |
| `testFuzz_F02_singleVictim_closedForm`: donation 1e-6 to 1e9 ETH, any victim deposit ≤ D/2 | 2000 | The victim always gets 0 shares and `maxWithdraw` 0; the attacker recovers exactly `floor((D+V+2)/2)` |
| `testFuzz_F02_multiVictim_profitable...`: random victim sizes (1-99% of the zero-share limit) | 1000 | The attacker always profits once zero-share deposits exceed the donation |
| `testFuzz_F03_truncation`: TVL 100-5,000 USDC, block time 1-12 s | 200 | Whenever every accrual's yield is < 10 wei, the fee is exactly 0 |

**2. Counter-arguments tested:**

| Counter-argument | Result |
|---|---|
| F-01: "The owner can batch `deallocate(max)` + `setStrategy` atomically (Safe MultiSend)" | **Holds.** `test_F01_counter_atomicBatchDefeatsAttack` passes: dust sent before the batch is swept. F-01 only works against the two-transaction flow the README and tests use. That's why it's re-rated **Medium → Low**. |
| F-01: "The guardian can pause first" | Doesn't help: `test_F01_counter_pauseDoesNotHelp`. |
| F-01 escalation: "the old pool's `balanceOf` starts reverting" | Valid as a consequence, but it needs an external pool failure. Aave's `balanceOf` doesn't revert when the reserve is paused, so it's weak supporting evidence, not part of the severity. |
| F-02: "Zero-share rounding is generic ERC-4626 behavior and also hits USDC" | No: `test_F02_counter_usdcOneWeiStillGetsShares`. A 1 wei deposit still gets shares after a 1M USDC donation. The finding is specific to offset 0 (18-decimal or `decimals()`-less assets). |

**3. Mutation testing.** I applied each proposed fix to a scratch copy of the vault and re-ran both PoC suites:

| Fix applied | PoCs that fail (expected) | Other PoCs |
|---|---|---|
| F-01: `setStrategy` sweeps the old strategy itself | all 4 F-01 attack tests | all still pass |
| F-02a: `deposit` reverts on `shares == 0` | all 4 F-02 attack tests (`ZERO_SHARES`) | all still pass |
| F-02b: minimum offset of 6 | all 4 F-02 attack tests (victims now get shares) | all still pass |
| F-03: don't advance the checkpoint when `feeShares == 0` | both F-03 tests (fee now charged) | all still pass |

Each PoC fails only when its own root cause is fixed, so it exercises that bug and not a side effect of the setup.

**Verdict after verification:** all three findings stand. F-01 is re-rated to **Low**, because a no-code-change operational
mitigation exists (atomic batching), but the code and docs don't require it. F-02 stays **Medium, conditional on an
18-decimal asset**. F-03 stays **Informational**.
