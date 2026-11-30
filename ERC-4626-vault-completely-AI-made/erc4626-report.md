# ERC4626 compliance report: `Audit4626_Tidewater`

**93 passed, 1 failed, 2 skipped.**

| ID | Phase | Severity (hint) | Property | Reason |
|---|---|---|---|---|
| E09 | 2 | Low | redeem(balanceOf) works on a full exit | redeem(balanceOf) reverts on a full exit; only redeem(maxRedeem) works, leaving dust |

### E09 (phase 2, stateful): redeem(balanceOf) works on a full exit

- **Invariant:** On a full exit, redeem(balanceOf(owner)) reverts but redeem(maxRedeem(owner)) succeeds and leaves dust worth <= valueToleranceWei(). No value is lost beyond dust, but integrations that 'withdraw all' with redeem(balanceOf) revert. Typical cause: maxRedeem capped by liquidity converted with the virtual asset (+1), which lands just below the last holder's balance after a loss.
- **Reason:** `redeem(balanceOf) reverts on a full exit; only redeem(maxRedeem) works, leaving dust`
- **Trace** (1 handler calls, shrunk; probe inputs last):
  ```
  loss -240 assets
  exit #4 seeder redeems shares: 1000000000000000000000
  shares left after redeem(maxRedeem): 240001
  value of the shares left behind: 0
  ```

<details><summary>All results</summary>

| ID | Phase | Status | Property |
|---|---|---|---|
| C01 | 1 | PASS | totalAssets() must not revert |
| C02 | 1 | PASS | convertToShares() must not revert for reasonable input |
| C03 | 1 | PASS | convertToAssets() must not revert for reasonable input |
| C04 | 1 | PASS | maxDeposit() must not revert |
| C05 | 1 | PASS | maxMint() must not revert |
| C06 | 1 | PASS | maxWithdraw() must not revert |
| C07 | 1 | PASS | maxRedeem() must not revert |
| C10 | 1 | PASS | previewDeposit() must not exceed shares minted by deposit() |
| C11 | 1 | PASS | deposit() pulls exactly `assets` and returns the shares credited |
| C12 | 1 | PASS | previewMint() must not be less than assets pulled by mint() |
| C13 | 1 | PASS | mint() credits exactly `shares` and returns the assets pulled |
| C14 | 1 | PASS | previewWithdraw() must not be less than shares burned by withdraw() |
| C15 | 1 | PASS | withdraw() sends exactly `assets` and returns the shares burned |
| C16 | 1 | PASS | previewRedeem() must not exceed assets returned by redeem() |
| C17 | 1 | PASS | redeem() burns exactly `shares` and returns the assets sent |
| C20 | 1 | PASS | deposit() within maxDeposit() must not revert |
| C21 | 1 | PASS | mint() within maxMint() must not revert |
| C22 | 1 | PASS | withdraw() within maxWithdraw() must not revert |
| C23 | 1 | PASS | redeem() within maxRedeem() must not revert |
| C24 | 1 | PASS | maxWithdraw()/maxRedeem() are 0 for an owner with no shares |
| C25 | 1 | PASS | maxDeposit()/maxMint() ignore the owner's asset balance |
| C30 | 1 | PASS | deposit -> redeem round trip yields no profit |
| C31 | 1 | PASS | mint -> redeem round trip yields no profit |
| C32 | 1 | PASS | withdraw -> deposit round trip yields no extra shares |
| C33 | 1 | PASS | redeem -> mint round trip costs at least what was received |
| C34 | 1 | PASS | previewDeposit() <= convertToShares() |
| C35 | 1 | PASS | previewMint() >= convertToAssets() |
| C36 | 1 | PASS | previewWithdraw() >= convertToShares() |
| C37 | 1 | PASS | previewRedeem() <= convertToAssets() |
| C38 | 1 | PASS | Assets held by an empty vault (totalSupply == 0) are not captured by the next depositor |
| C40 | 1 | PASS | convertToShares()/convertToAssets() do not vary by caller |
| C41 | 1 | PASS | preview*() do not vary by caller |
| C50 | 1 | PASS | withdraw() by a third party without share allowance must revert |
| C51 | 1 | PASS | redeem() by a third party without share allowance must revert |
| C52 | 1 | PASS | withdraw() by an approved spender spends exactly the shares burned |
| C53 | 1 | PASS | redeem() by an approved spender spends exactly `shares` of allowance |
| C60 | 1 | PASS | deposit() emits Deposit(sender, owner, assets, shares) |
| C61 | 1 | PASS | mint() emits Deposit(sender, owner, assets, shares) |
| C62 | 1 | PASS | withdraw() emits Withdraw(sender, receiver, owner, assets, shares) |
| C63 | 1 | PASS | redeem() emits Withdraw(sender, receiver, owner, assets, shares) |
| C70 | 1 | PASS | First-depositor donation (inflation) attack is not profitable |
| C71 | 1 | PASS | First-depositor donation attack cannot grief the victim beyond tolerance |
| C72 | 1 | PASS | Vault decimals >= asset decimals |
| S00 | 1 | PASS | fundUser() can credit the asset |
| S01 | 1 | PASS | Vault accepts a basic deposit |
| S02 | 1 | PASS | simulateYield() moves the share price |
| S10 | 1 | PASS | test_S10_statefulHandlerSmoke |
| C01 | 2 | PASS | totalAssets() must not revert |
| C02 | 2 | PASS | convertToShares() must not revert for reasonable input |
| C03 | 2 | PASS | convertToAssets() must not revert for reasonable input |
| C04 | 2 | PASS | maxDeposit() must not revert |
| C05 | 2 | PASS | maxMint() must not revert |
| C06 | 2 | PASS | maxWithdraw() must not revert |
| C07 | 2 | PASS | maxRedeem() must not revert |
| C10 | 2 | PASS | previewDeposit() must not exceed shares minted by deposit() |
| C11 | 2 | PASS | deposit() pulls exactly `assets` and returns the shares credited |
| C12 | 2 | PASS | previewMint() must not be less than assets pulled by mint() |
| C13 | 2 | PASS | mint() credits exactly `shares` and returns the assets pulled |
| C14 | 2 | PASS | previewWithdraw() must not be less than shares burned by withdraw() |
| C15 | 2 | PASS | withdraw() sends exactly `assets` and returns the shares burned |
| C16 | 2 | PASS | previewRedeem() must not exceed assets returned by redeem() |
| C17 | 2 | PASS | redeem() burns exactly `shares` and returns the assets sent |
| C20 | 2 | PASS | deposit() within maxDeposit() must not revert |
| C21 | 2 | PASS | mint() within maxMint() must not revert |
| C22 | 2 | PASS | withdraw() within maxWithdraw() must not revert |
| C23 | 2 | PASS | redeem() within maxRedeem() must not revert |
| C24 | 2 | PASS | maxWithdraw()/maxRedeem() are 0 for an owner with no shares |
| C25 | 2 | PASS | maxDeposit()/maxMint() ignore the owner's asset balance |
| C30 | 2 | PASS | deposit -> redeem round trip yields no profit |
| C31 | 2 | PASS | mint -> redeem round trip yields no profit |
| C32 | 2 | PASS | withdraw -> deposit round trip yields no extra shares |
| C33 | 2 | PASS | redeem -> mint round trip costs at least what was received |
| C34 | 2 | PASS | previewDeposit() <= convertToShares() |
| C35 | 2 | PASS | previewMint() >= convertToAssets() |
| C36 | 2 | PASS | previewWithdraw() >= convertToShares() |
| C37 | 2 | PASS | previewRedeem() <= convertToAssets() |
| C38 | 2 | PASS | Assets held by an empty vault (totalSupply == 0) are not captured by the next depositor |
| C40 | 2 | PASS | convertToShares()/convertToAssets() do not vary by caller |
| C41 | 2 | PASS | preview*() do not vary by caller |
| C50 | 2 | PASS | withdraw() by a third party without share allowance must revert |
| C51 | 2 | PASS | redeem() by a third party without share allowance must revert |
| C52 | 2 | PASS | withdraw() by an approved spender spends exactly the shares burned |
| C53 | 2 | PASS | redeem() by an approved spender spends exactly `shares` of allowance |
| C60 | 2 | PASS | deposit() emits Deposit(sender, owner, assets, shares) |
| C61 | 2 | PASS | mint() emits Deposit(sender, owner, assets, shares) |
| C62 | 2 | PASS | withdraw() emits Withdraw(sender, receiver, owner, assets, shares) |
| C63 | 2 | PASS | redeem() emits Withdraw(sender, receiver, owner, assets, shares) |
| E01 | 2 | PASS | Actor balances change only through actions they take part in |
| E02 | 2 | PASS | No value created: assets out + remaining claims <= assets in + exogenous yield |
| E03 | 2 | PASS | Every actor can fully exit |
| E04 | 2 | PASS | Exit order does not matter (no bank-run disadvantage) |
| E05 | 2 | SKIP | Share price only drops on a loss |
| E06 | 2 | PASS | deposit/mint never decrease totalAssets; withdraw/redeem never increase it |
| E07 | 2 | PASS | No free shares or assets |
| E08 | 2 | SKIP | totalSupply moves exactly by the shares an action reports |
| E09 | 2 | FAIL | redeem(balanceOf) works on a full exit |

</details>

# ERC4626 compliance report: `Audit4626_TidewaterNoFee`

**95 passed, 1 failed, 0 skipped.**

| ID | Phase | Severity (hint) | Property | Reason |
|---|---|---|---|---|
| E09 | 2 | Low | redeem(balanceOf) works on a full exit | redeem(balanceOf) reverts on a full exit; only redeem(maxRedeem) works, leaving dust |

### E09 (phase 2, stateful): redeem(balanceOf) works on a full exit

- **Invariant:** On a full exit, redeem(balanceOf(owner)) reverts but redeem(maxRedeem(owner)) succeeds and leaves dust worth <= valueToleranceWei(). No value is lost beyond dust, but integrations that 'withdraw all' with redeem(balanceOf) revert. Typical cause: maxRedeem capped by liquidity converted with the virtual asset (+1), which lands just below the last holder's balance after a loss.
- **Reason:** `redeem(balanceOf) reverts on a full exit; only redeem(maxRedeem) works, leaving dust`
- **Trace** (1 handler calls, shrunk; probe inputs last):
  ```
  loss -221208911 assets
  exit #3 seeder redeems shares: 1000000000000000000000
  shares left after redeem(maxRedeem): 284041399344
  value of the shares left behind: 0
  ```

<details><summary>All results</summary>

| ID | Phase | Status | Property |
|---|---|---|---|
| C01 | 1 | PASS | totalAssets() must not revert |
| C02 | 1 | PASS | convertToShares() must not revert for reasonable input |
| C03 | 1 | PASS | convertToAssets() must not revert for reasonable input |
| C04 | 1 | PASS | maxDeposit() must not revert |
| C05 | 1 | PASS | maxMint() must not revert |
| C06 | 1 | PASS | maxWithdraw() must not revert |
| C07 | 1 | PASS | maxRedeem() must not revert |
| C10 | 1 | PASS | previewDeposit() must not exceed shares minted by deposit() |
| C11 | 1 | PASS | deposit() pulls exactly `assets` and returns the shares credited |
| C12 | 1 | PASS | previewMint() must not be less than assets pulled by mint() |
| C13 | 1 | PASS | mint() credits exactly `shares` and returns the assets pulled |
| C14 | 1 | PASS | previewWithdraw() must not be less than shares burned by withdraw() |
| C15 | 1 | PASS | withdraw() sends exactly `assets` and returns the shares burned |
| C16 | 1 | PASS | previewRedeem() must not exceed assets returned by redeem() |
| C17 | 1 | PASS | redeem() burns exactly `shares` and returns the assets sent |
| C20 | 1 | PASS | deposit() within maxDeposit() must not revert |
| C21 | 1 | PASS | mint() within maxMint() must not revert |
| C22 | 1 | PASS | withdraw() within maxWithdraw() must not revert |
| C23 | 1 | PASS | redeem() within maxRedeem() must not revert |
| C24 | 1 | PASS | maxWithdraw()/maxRedeem() are 0 for an owner with no shares |
| C25 | 1 | PASS | maxDeposit()/maxMint() ignore the owner's asset balance |
| C30 | 1 | PASS | deposit -> redeem round trip yields no profit |
| C31 | 1 | PASS | mint -> redeem round trip yields no profit |
| C32 | 1 | PASS | withdraw -> deposit round trip yields no extra shares |
| C33 | 1 | PASS | redeem -> mint round trip costs at least what was received |
| C34 | 1 | PASS | previewDeposit() <= convertToShares() |
| C35 | 1 | PASS | previewMint() >= convertToAssets() |
| C36 | 1 | PASS | previewWithdraw() >= convertToShares() |
| C37 | 1 | PASS | previewRedeem() <= convertToAssets() |
| C38 | 1 | PASS | Assets held by an empty vault (totalSupply == 0) are not captured by the next depositor |
| C40 | 1 | PASS | convertToShares()/convertToAssets() do not vary by caller |
| C41 | 1 | PASS | preview*() do not vary by caller |
| C50 | 1 | PASS | withdraw() by a third party without share allowance must revert |
| C51 | 1 | PASS | redeem() by a third party without share allowance must revert |
| C52 | 1 | PASS | withdraw() by an approved spender spends exactly the shares burned |
| C53 | 1 | PASS | redeem() by an approved spender spends exactly `shares` of allowance |
| C60 | 1 | PASS | deposit() emits Deposit(sender, owner, assets, shares) |
| C61 | 1 | PASS | mint() emits Deposit(sender, owner, assets, shares) |
| C62 | 1 | PASS | withdraw() emits Withdraw(sender, receiver, owner, assets, shares) |
| C63 | 1 | PASS | redeem() emits Withdraw(sender, receiver, owner, assets, shares) |
| C70 | 1 | PASS | First-depositor donation (inflation) attack is not profitable |
| C71 | 1 | PASS | First-depositor donation attack cannot grief the victim beyond tolerance |
| C72 | 1 | PASS | Vault decimals >= asset decimals |
| S00 | 1 | PASS | fundUser() can credit the asset |
| S01 | 1 | PASS | Vault accepts a basic deposit |
| S02 | 1 | PASS | simulateYield() moves the share price |
| S10 | 1 | PASS | test_S10_statefulHandlerSmoke |
| C01 | 2 | PASS | totalAssets() must not revert |
| C02 | 2 | PASS | convertToShares() must not revert for reasonable input |
| C03 | 2 | PASS | convertToAssets() must not revert for reasonable input |
| C04 | 2 | PASS | maxDeposit() must not revert |
| C05 | 2 | PASS | maxMint() must not revert |
| C06 | 2 | PASS | maxWithdraw() must not revert |
| C07 | 2 | PASS | maxRedeem() must not revert |
| C10 | 2 | PASS | previewDeposit() must not exceed shares minted by deposit() |
| C11 | 2 | PASS | deposit() pulls exactly `assets` and returns the shares credited |
| C12 | 2 | PASS | previewMint() must not be less than assets pulled by mint() |
| C13 | 2 | PASS | mint() credits exactly `shares` and returns the assets pulled |
| C14 | 2 | PASS | previewWithdraw() must not be less than shares burned by withdraw() |
| C15 | 2 | PASS | withdraw() sends exactly `assets` and returns the shares burned |
| C16 | 2 | PASS | previewRedeem() must not exceed assets returned by redeem() |
| C17 | 2 | PASS | redeem() burns exactly `shares` and returns the assets sent |
| C20 | 2 | PASS | deposit() within maxDeposit() must not revert |
| C21 | 2 | PASS | mint() within maxMint() must not revert |
| C22 | 2 | PASS | withdraw() within maxWithdraw() must not revert |
| C23 | 2 | PASS | redeem() within maxRedeem() must not revert |
| C24 | 2 | PASS | maxWithdraw()/maxRedeem() are 0 for an owner with no shares |
| C25 | 2 | PASS | maxDeposit()/maxMint() ignore the owner's asset balance |
| C30 | 2 | PASS | deposit -> redeem round trip yields no profit |
| C31 | 2 | PASS | mint -> redeem round trip yields no profit |
| C32 | 2 | PASS | withdraw -> deposit round trip yields no extra shares |
| C33 | 2 | PASS | redeem -> mint round trip costs at least what was received |
| C34 | 2 | PASS | previewDeposit() <= convertToShares() |
| C35 | 2 | PASS | previewMint() >= convertToAssets() |
| C36 | 2 | PASS | previewWithdraw() >= convertToShares() |
| C37 | 2 | PASS | previewRedeem() <= convertToAssets() |
| C38 | 2 | PASS | Assets held by an empty vault (totalSupply == 0) are not captured by the next depositor |
| C40 | 2 | PASS | convertToShares()/convertToAssets() do not vary by caller |
| C41 | 2 | PASS | preview*() do not vary by caller |
| C50 | 2 | PASS | withdraw() by a third party without share allowance must revert |
| C51 | 2 | PASS | redeem() by a third party without share allowance must revert |
| C52 | 2 | PASS | withdraw() by an approved spender spends exactly the shares burned |
| C53 | 2 | PASS | redeem() by an approved spender spends exactly `shares` of allowance |
| C60 | 2 | PASS | deposit() emits Deposit(sender, owner, assets, shares) |
| C61 | 2 | PASS | mint() emits Deposit(sender, owner, assets, shares) |
| C62 | 2 | PASS | withdraw() emits Withdraw(sender, receiver, owner, assets, shares) |
| C63 | 2 | PASS | redeem() emits Withdraw(sender, receiver, owner, assets, shares) |
| E01 | 2 | PASS | Actor balances change only through actions they take part in |
| E02 | 2 | PASS | No value created: assets out + remaining claims <= assets in + exogenous yield |
| E03 | 2 | PASS | Every actor can fully exit |
| E04 | 2 | PASS | Exit order does not matter (no bank-run disadvantage) |
| E05 | 2 | PASS | Share price only drops on a loss |
| E06 | 2 | PASS | deposit/mint never decrease totalAssets; withdraw/redeem never increase it |
| E07 | 2 | PASS | No free shares or assets |
| E08 | 2 | PASS | totalSupply moves exactly by the shares an action reports |
| E09 | 2 | FAIL | redeem(balanceOf) works on a full exit |

</details>
