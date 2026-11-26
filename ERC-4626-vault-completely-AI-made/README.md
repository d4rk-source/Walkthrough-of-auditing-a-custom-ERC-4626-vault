# Tidewater Finance — ERC-4626 Yield Vault

Tidewater is a hypothetical single-asset yield vault (e.g. USDC → `twUSDC`). Users deposit the underlying
token and get ERC-4626 shares. A keeper moves idle funds into a pluggable strategy that supplies them to
a lending pool. The protocol charges a performance fee on yield, paid by minting shares to a treasury.

```
 user ──deposit/mint──▶ TidewaterVault (ERC-4626, twUSDC) ──allocate──▶ LendingPoolStrategy ──supply──▶ LendingPool
      ◀─withdraw/redeem─        │  idle buffer           ◀─deallocate / pulled on withdraw──  ◀─withdraw──
                                └─ fee shares ─▶ feeRecipient
```

## Contracts

| File | Purpose |
| --- | --- |
| `src/TidewaterVault.sol` | The ERC-4626 vault. Full ERC-4626 logic written here (not inherited from OZ `ERC4626`); uses OZ `ERC20`, `Ownable2Step`, `Pausable`, `ReentrancyGuard`. |
| `src/strategies/LendingPoolStrategy.sol` | Supplies vault assets to an index-based lending pool. Only the vault can call `deposit`/`withdraw`. |
| `src/interfaces/IStrategy.sol` | Interface a strategy must implement. |
| `src/interfaces/ILendingPool.sol` | Interface of the (hypothetical) money market. |
| `test/mocks/` | `MockERC20`, `MockLendingPool` (linear APR index, simulated borrows). |
| `script/Deploy.s.sol` | Deployment script. |

## Roles

| Role | Can |
| --- | --- |
| Owner (`Ownable2Step`) | set strategy, fee, fee recipient, deposit cap, keeper, guardian; unpause; everything keeper/guardian can |
| Keeper | `allocate` idle → strategy, `deallocate` strategy → idle |
| Guardian | `pause`, `deallocate` (emergency exit from strategy) |
| Anyone | `accrueFee` |

## Accounting

- `totalAssets = idle balance + strategy.totalAssets()`, so unrealized interest is included.
- Share price: `(totalAssets + 1) / (totalSupply + 10**decimalsOffset)`, where `decimalsOffset = 18 - assetDecimals`.
  Shares always have 18 decimals. The virtual shares/assets make first-depositor (inflation) attacks unprofitable.
- **Performance fee** (default 10%, max 20%): on every user action, the yield since the last checkpoint
  (`totalAssets - lastTotalAssets`) is computed, and `fee × yield` worth of shares is minted to `feeRecipient`.
  All view functions simulate this accrual, so previews are exact.

## ERC-4626 compliance

| Requirement | How it's met |
| --- | --- |
| `convertToShares/Assets` ignore limits and fees, round down, never revert for sane inputs | Use the same post-fee totals as the actions; no entry/exit fee exists. |
| `previewDeposit`/`previewRedeem` round down; `previewMint`/`previewWithdraw` round up | `Math.Rounding.Floor` / `Ceil` respectively; always in the vault's favor. |
| Previews are exact for the same block, including fees | Previews simulate pending fee shares (`_accruedFeeShares`). |
| `maxDeposit`/`maxMint` include global and user limits | Deposit cap and pause. Returns `type(uint256).max` when uncapped. `previewMint(maxMint) ≤ remaining cap` by rounding. |
| `maxWithdraw`/`maxRedeem` include balance and liquidity | `min(owner balance, idle + strategy.maxWithdraw())`; the strategy call is in `try/catch` so these never revert. |
| `max*` return 0 when disabled | All four return 0 while paused. |
| Actions revert if the full amount can't be processed | Each action checks against the same max it reports (custom `ERC4626ExceededMax*` errors). |
| `withdraw`/`redeem` by a third party spend share allowance | `_spendAllowance(owner, caller, shares)`. |
| `Deposit`/`Withdraw` events with exact args | Emitted in `_deposit` / `_withdraw`. |
| `decimals` ≥ asset decimals | `assetDecimals + offset`. |

Verified with the [a16z ERC-4626 property suite](https://github.com/a16z/erc4626-tests)
(`test/ERC4626Compliance.t.sol`), run twice: with all assets idle, and with half allocated to the strategy.

## Design decisions & known limitations

- **No high-water mark.** After a loss, the recovery back to the old level is charged the performance fee (same as MetaMorpho).
- **Donations count as yield.** Tokens sent directly to the vault raise `totalAssets` and are charged the fee.
- **Fee-on-transfer and rebasing tokens are not supported.**
- **Pause is global.** It blocks deposits, mints, withdrawals, redemptions and `allocate`. `deallocate` still works so the guardian can pull funds out of a failing strategy.
- **`totalAssets` trusts the strategy.** If `strategy.totalAssets()` reverts, the vault's accounting views revert too. This is deliberate: reporting 0 would let someone mint shares at a fake low price.
- **Astronomical amounts.** Share supply is assets × 1e12 for a 6-decimal asset. Pending fee shares are capped so supply + virtual shares always fit in a uint256, so views never overflow-revert. Deposits big enough to push supply past 2^256 (over ~1e65 base units) still revert, which no real token can reach.
- **Fee recipient balances move during other users' actions.** Any interaction can mint fee shares to the treasury.

## Usage

```bash
forge build
forge test                 # 75 tests: unit, fuzz, and a16z ERC-4626 properties (x2)
forge test --match-path test/ERC4626Compliance.t.sol

ASSET=0x... LENDING_POOL=0x... OWNER=0x... FEE_RECIPIENT=0x... \
  forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --account deployer
```
