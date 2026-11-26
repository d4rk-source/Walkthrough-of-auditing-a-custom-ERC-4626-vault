For first time round im writing like i normally would so my thinking and style is clear, afterwards ill polish it up. so in this version its expected for me to go back on my words, make mistakes, a lot of gramatical errors, etc. this is as raw as it gets.

so before the audit i asked claude to make a vault with this prompt - "make a standart smart contract vault. implament erc-4626 standart. make sure it follows the standart completely, and just make a hypothetical but realistic protocol"

it did just that and here's what it told me it did -
"I built a Foundry project for a made-up protocol called Tidewater Finance: a USDC yield vault (twUSDC) that lends deposits out through a lending pool to earn interest. I wrote all the ERC-4626 logic myself instead of inheriting OpenZeppelin's ERC4626, so every rounding and limit rule is visible in the code. All 75 tests pass, including 10,000 fuzz runs per property and five different random seeds. It compiles with no warnings.

What it does

- src/TidewaterVault.sol: the vault. Users deposit and withdraw. A keeper moves idle funds into a strategy, a guardian can pause, and the owner (two-step ownership transfer) sets the configuration. There's a deposit cap and a 10% performance fee (max 20%), paid by minting shares to a treasury.
- src/strategies/LendingPoolStrategy.sol: puts the vault's funds into a lending pool. Only the vault can call it.
- Protection against the "first depositor" attack: the vault counts 1e12 virtual shares, so an attacker can't cheaply manipulate the share price before the first real deposit.

How it meets the standard

- Rounding: always favours the vault. Deposit and redeem round down; mint and withdraw round up.
- Fees in previews: the preview functions include fees that are owed but not yet charged. A preview matches the real result exactly in the same block, even after interest has built up.
- Deposit limits: maxDeposit/maxMint respect the deposit cap and return 0 while paused.
- Withdraw limits: maxWithdraw/maxRedeem respect the user's balance and the cash that can actually be pulled out right now. If borrowers have taken most of the pool's cash, the limits report that instead of letting a withdrawal fail.
- Events and allowances: a third party withdrawing for someone spends that person's share allowance, and every action emits the standard event with exact amounts.

Testing

- Compliance: I checked it against a16z's erc4626-tests, a published suite that tests every ERC-4626 rule. It runs twice: once with all funds sitting in the vault, and once with half moved into the strategy.
- Unit and fuzz tests in test/TidewaterVault.t.sol cover the deposit cap, pausing, a pool that's short on cash, fee math, swapping strategies, access control, and the first-depositor attack.

Three things you should know

1. I excluded the fee recipient's address from the a16z fuzz users. Any user action can mint fee shares to that address in the same transaction, which breaks the suite's "balance went up by exactly the shares returned" check. This happens to any vault that charges fees on yield; it isn't a standards violation. The reasoning is in a comment in test/ERC4626Compliance.t.sol.
2. The fuzzer found one real issue, which I fixed in the contract. At absurd amounts (around 1e77 shares), maxRedeem could overflow and revert, and the standard says it must never revert. Fees now get capped near the uint256 limit. Realistic amounts never reach that cap.
3. Some choices are deliberate. These are listed in the README, which may be handy for audit practice. Recovering from a loss is charged the fee as if it were new yield. Tokens sent straight to the vault also count as yield. Tokens that take a fee on transfer aren't supported. And totalAssets reverts if the strategy's reporting fails, rather than reporting 0 and mispricing shares."

all in all it thinks it created a secure and well created vault. great. we'll see about that.
