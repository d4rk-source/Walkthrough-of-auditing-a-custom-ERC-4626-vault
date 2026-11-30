# erc4626-audit-kit

> [!WARNING]
> **Work in progress.** This is a prototype, built mostly with AI as an experiment. It is not a verified
> tool, and the accuracy of its reports is not guaranteed: expect false positives, missed bugs and
> wrong severity hints. Confirm every finding by hand, and don't treat a clean report as proof that a
> vault is compliant or safe.

Drop-in ERC4626 compliance checks for vault audits. Foundry-native fuzz and invariant tests that check
every EIP-4626 MUST/SHOULD clause, plus a report generator that tells you what failed, which clause it
breaks, a severity hint, and the state and inputs that triggered it.

There are three phases, and all of them run from the same one-function harness:
- **Phase 1:** each check runs from a seeded vault, with the share price pushed away from 1:1. It takes
  seconds.
- **Phase 2 (stateful):** the same checks run as invariants. They probe the vault after random
  multi-actor histories: deposits, mints, full and partial exits, approved third-party exits, share
  transfers, yield, losses, and time passing. A failure comes with a shrunk, readable action trace:

```
FAIL  [Medium?]  [C14] previewWithdraw() must not be less than shares burned by withdraw()  STATEFUL-ONLY
      reason : previewWithdraw < shares returned by withdraw: 19169 < 19483
      trace  : (1 handler calls, shrunk; probe inputs last)
               time +717h
               input assets: 318570718229578045337
```

- **Phase 3 (economic invariants):** over the same histories, it checks things the EIP doesn't cover
  but that drain vaults: value conservation, solvency, exit fairness, dilution, hidden mints, free
  shares. E-violations appear inline in the trace, at the step that caused them:

```
               loss -2 assets
               carol mint 64 shares <- 0 assets
                 !! E07: mint gave 64 shares for 0 assets
```

`STATEFUL-ONLY` means phase 1 passed this check. The bug needs a particular history (here, unaccrued
fees after time passes), so phase 1 couldn't reach it.

Phase 1 output looks like this:

```
FAIL  [High?]  [C32] withdraw -> deposit round trip yields no extra shares
      EIP (MUST): withdraw MUST round up the shares burned; deposit MUST round down the shares minted.
      reason : withdraw -> deposit of same assets yielded more shares than burned: …227 > …201
      log    : state: alice deposited: 999999999999999999999999999998
      log    : state: yield donated: 1337585225339502719851078
      log    : input assets: 979174892227117431016606610122
```


## Usage

### Fork mode: deployed vault, no code

```bash
python3 report/audit4626.py --fork --vault 0xVAULT --rpc $RPC_URL [--block 21000000] [--md report.md]
```

Run this from the kit repo. Fork mode skips the first-depositor checks (C70/C71), because a live vault
can't be redeployed empty.

### Adapter mode: a codebase under audit

```bash
forge install d4rk-source/erc4626-audit-kit
echo 'erc4626-audit-kit/=lib/erc4626-audit-kit/src/' >> remappings.txt
cp lib/erc4626-audit-kit/templates/Audit4626.t.sol test/
# fill in deployVault() (usually 3–10 lines)
python3 lib/erc4626-audit-kit/report/audit4626.py --match-contract Audit4626 --md erc4626-report.md
```

The template inherits `ERC4626StatefulSuite`, which runs both phases (about 20 seconds on a simple
vault). Inherit `ERC4626ComplianceSuite` instead for phase 1 only.

`deployVault()` is the only required override. Optional hooks, with generic defaults:

| Hook | Default | Override when |
|---|---|---|
| `fundUser(user, amt)` | forge-std `deal` | rebasing/non-standard token (S00 fails) |
| `simulateYield(amt)` | donate assets to the vault | vault ignores donations (S02 fails) |
| `simulateLoss(amt)` | disabled (`return false`) | to enable the stateful `loss` action: strategy loss, slashing, bad debt |
| `hasFees()` | `false` | fees dilute holders or mint treasury shares (disables E05, E08) |
| `hasWithdrawalLimits()` | `false` | queues, cooldowns, liquidity limits (disables E03, E04, E09) |
| `valueToleranceWei()` | 10 | rounding slack for E02/E04 |
| `maxFuzzAssets()` | 1e12 tokens | vault math has tighter realistic bounds |
| `seedAmount()` | 1000 tokens | you want to test from an empty vault (`0`) |
| `canDeployFreshVault()` | `true` | vault seeds itself on deploy |
| `inflationMaxVictimLossBps()` | 100 (1%) | different griefing tolerance |

Options:
- `--phase 1|2|all`
- `--runs N`: fuzz runs, and invariant runs (default 32)
- `--depth N`: calls per invariant run (default 32)
- `--md FILE`, `--json-out FILE`
- anything after `--` goes to `forge test`

The script sets the invariant runs, depth and `fail_on_revert=false` itself, so your repo's
`foundry.toml` doesn't matter. Exit code `1` if anything failed, so it works in CI.

forge saves failing invariant sequences in `cache/invariant/` and replays them first on the next run.
The report flags these as "replayed". Delete that folder to explore from scratch after a fix.

## What is checked

| IDs | Group | Examples |
|---|---|---|
| S00–S02 | Setup sanity | asset funding works, vault accepts deposits, yield simulation moves the price |
| C01–C07 | Views must not revert | `totalAssets`, `convertTo*`, `max*` |
| C10–C17 | Preview vs action, exactness | `previewDeposit <= deposit`, `withdraw` sends exactly `assets` |
| C20–C25 | `max*` accuracy | actions within `max*` don't revert, `max*` ignores the asset balance, 0 without shares |
| C30–C37 | Rounding | 4 round trips with no profit; `preview*` vs `convertTo*` direction |
| C38 | Empty vault | assets held while `totalSupply == 0` aren't captured by the next depositor |
| C40–C41 | Caller independence | `convertTo*`, `preview*` |
| C50–C53 | Allowances | third-party withdraw/redeem needs and spends share allowance |
| C60–C63 | Events | `Deposit` / `Withdraw` with the correct arguments |
| C70–C72 | Security | first-depositor inflation (profit and griefing), decimals (phase 1 only) |
| S10 | Setup sanity | the stateful handler can deposit into and exit this vault |
| E01 | Isolation | an actor's shares and assets change only through actions they're part of |
| E02 | Value conservation | assets out + remaining claims ≤ seed + deposits + exogenous yield |
| E03–E04 | Solvency and exit fairness | everyone can get their value out (falling back to `redeem(maxRedeem)`), in any order, and nobody gets less than their pre-run `previewRedeem` |
| E05 | Dilution | share price only drops on a loss (gated by `hasFees`) |
| E06 | Accounting direction | entries never decrease `totalAssets`; exits never increase it |
| E07 | Free value | `mint(s>0)` pulls assets; `withdraw(a>0)` burns shares |
| E08 | Hidden mints | `totalSupply` moves exactly by the shares the action reports (gated by `hasFees`) |
| E09 | Full-balance exit (Low) | `redeem(balanceOf)` works on a full exit; fails when only `redeem(maxRedeem)` works and leaves dust (typically a liquidity-capped `maxRedeem` after a loss) |

Full clause text and severity hints are in `report/properties.json`.

How it keeps false positives down:
- **Inputs stay inside the vault's own `max*` limits.** Actions that revert are skipped by the preview
  and accounting checks; reverts within limits are reported only by C20–C23.
- **A check fails only on what it tests.** If a view it merely depends on reverts (`max*`, `convertTo*`,
  `totalAssets`), the check skips. That revert is reported by its own check (C01–C07).
- **Round trips (C30–C33) ignore probes that pass through `totalSupply == 0`.** Share counts across that
  reset aren't comparable, so the issue goes to C38 under its real name instead of looking like a
  rounding bug.
- **Phase 2 probes leave no trace.** They run inside a state snapshot that's reverted afterwards, so they
  never change the history being explored.
- **Zero-preview amounts are skipped.** Amounts where the preview is 0 are skipped, because many vaults
  revert on zero shares.
- **The share price is perturbed.** In about 75% of runs it's pushed away from 1:1 through
  `simulateYield`, which makes wei-level rounding bugs visible.

## How phase 2 works

The handler (`src/ERC4626Handler.sol`) has four actors: `seeder`, `alice`, `bob` and `carol`. It calls
the vault with amounts biased toward where vault bugs hide:
- dust (1–1000 wei)
- exact `max*` values, which gives full exits and vaults emptied back to `totalSupply == 0`
- large positions

Between steps it injects yield (including dust donations), losses (when `simulateLoss` is enabled), and
time jumps of 1 hour to 30 days. Each invariant picks a share-holding actor and amounts from the history's
entropy, runs one compliance check in a snapshot, and reverts it. Every action is bracketed by a system snapshot (supply,
`totalAssets`, share price, every actor's balances, actor claims), and the per-action economic invariants
(E01, E05–E08) are checked against the before/after pair. The handler also keeps ghost totals for value
conservation (E02): assets actually pulled and paid, and the increase in `totalAssets` during yield and
time steps.

## Known limits

- **Skipped cases aren't counted.** A check that skips most runs (for example, a paused vault) still
  shows PASS. The S0x checks catch the common causes.
- **Fee-on-transfer assets fail the exactness checks (C11/C13).** That's correct per the spec, but
  expected for those tokens.
- **Async vaults (ERC-7540) aren't covered.**
- **Economic invariants are generic.** They don't know your strategy accounting, fee math, oracle
  pricing or access control; write those on top of the same handler. Vault-specific yield that only
  shows up on interaction (not in views) will look like value creation in E02; that also means the
  previews are stale, which C10–C17 report.
- **E02 measures value at system level.** It catches leaks and insolvency, but not unfair distribution
  between users. Distribution problems show up in E04/E05 instead.

## Using it inside a large protocol

The kit needs one address that behaves like an ERC4626 vault and is its own share token. How large the
system around it is doesn't change the checks, only the setup:
- **Fork mode** against a testnet or mainnet deployment needs no setup code. Use `--phase 1` or lower
  `--runs`/`--depth` over a remote RPC.
- **Adapter mode:** call the protocol's own deploy script or fixtures from inside `deployVault()`. Don't
  inherit their base test contract, because both define `setUp`.
- **Permissioned vaults:** `alice`, `bob`, `carol`, `seeder` and `spender` already exist when
  `deployVault()` runs, so whitelist them there.
- **Drive real yield and losses.** Point `simulateYield`/`simulateLoss` at harvest, interest accrual or
  bad debt, or S02 warns and the share price never moves.
- **Diamond or proxy vaults, and pools that are also 4626 vaults,** work as long as the 4626 functions
  are exposed on that address.

Limits:
- The handler only calls 4626 functions and share transfers. Other entry points (borrow, liquidate,
  rebalance, keeper jobs) are reached only through the yield, loss and time hooks.
- These don't fit without a 4626-shaped wrapper, which you'd then partly be testing:
  - shares as a separate token
  - non-standard signatures
  - async vaults (ERC-7540)
  - multi-asset vaults
  - router-only entry

## Validating the kit

```bash
python3 report/selftest.py
```

This runs both phases against reference vaults in `test/selftest/Vaults.sol`:
- **two that should pass:** OpenZeppelin with a decimals offset, and vanilla solmate (which fails only
  on inflation)
- **six with one deliberate bug each:** withdraw rounding, overstated `maxDeposit`, missing allowance
  check, fee left out of the preview, `maxDeposit` depending on balance, swapped event arguments
- **one bug that only phase 2 can find:** fee accrual that the previews ignore
- **two bugs that only phase 3 can find:** insolvency (withdrawals not subtracted from `totalAssets`), and
  share transfers that mint hidden "rewards"
- **one Low-only pattern:** a liquidity-capped `maxRedeem` that falls just short of the last holder's
  balance after a loss. It must fail E09 and not E03.

Phase 1 must fail exactly the expected IDs. Phases 2 and 3 must fail every required ID, and nothing
outside the required and allowed sets. Feature-flag skips must match exactly. The allowed sets hold true positives that only some random histories reach.
By default it uses a fixed seed. Run `--random` to hunt for flaky expectations or false positives. Add a
vault here whenever you meet a new bug class in the wild.
