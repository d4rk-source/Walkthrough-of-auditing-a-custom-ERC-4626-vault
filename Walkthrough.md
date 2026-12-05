# Auditing Tidewater Finance: a walkthrough

> [!NOTE]
> This walkthrough was polished with AI for grammar and readability. The process, findings, opinions and tone are mine.
> The prompts I gave Claude and the answers it gave are quoted exactly as they were, typos included.
> If you want my raw writing, with all its mistakes and second thoughts, read the
> [original version](https://github.com/d4rk-source/Walkthrough-of-auditing-a-custom-ERC-4626-vault/blob/raw-walkthrough/Walkthrough.md).

This is my thought process while auditing an ERC-4626 vault, from first contact with the code to the final report.
The finished report is [Tidewater-Finance-Audit-Report.pdf](Tidewater-Finance-Audit-Report.pdf).

- [Before the audit: getting a vault to audit](#before-the-audit-getting-a-vault-to-audit)
- [Step 1: Understanding the protocol](#step-1-understanding-the-protocol)
- [Step 2: Automated analysis](#step-2-automated-analysis)
- [Step 3: Manual analysis](#step-3-manual-analysis)
- [Step 4: Verification and the report](#step-4-verification-and-the-report)

## Before the audit: getting a vault to audit

Before the audit, I asked Claude to build a vault with this prompt:

> make a standart smart contract vault. implament erc-4626 standart. make sure it follows the standart completely, and just make a hypothetical but realistic protocol

It did just that, and here's what it told me it built:

> I built a Foundry project for a made-up protocol called Tidewater Finance: a USDC yield vault (twUSDC) that lends deposits out through a lending pool to earn interest. I wrote all the ERC-4626 logic myself instead of inheriting OpenZeppelin's ERC4626, so every rounding and limit rule is visible in the code. All 75 tests pass, including 10,000 fuzz runs per property and five different random seeds. It compiles with no warnings.
>
> What it does
>
> - src/TidewaterVault.sol: the vault. Users deposit and withdraw. A keeper moves idle funds into a strategy, a guardian can pause, and the owner (two-step ownership transfer) sets the configuration. There's a deposit cap and a 10% performance fee (max 20%), paid by minting shares to a treasury.
> - src/strategies/LendingPoolStrategy.sol: puts the vault's funds into a lending pool. Only the vault can call it.
> - Protection against the "first depositor" attack: the vault counts 1e12 virtual shares, so an attacker can't cheaply manipulate the share price before the first real deposit.
>
> How it meets the standard
>
> - Rounding: always favours the vault. Deposit and redeem round down; mint and withdraw round up.
> - Fees in previews: the preview functions include fees that are owed but not yet charged. A preview matches the real result exactly in the same block, even after interest has built up.
> - Deposit limits: maxDeposit/maxMint respect the deposit cap and return 0 while paused.
> - Withdraw limits: maxWithdraw/maxRedeem respect the user's balance and the cash that can actually be pulled out right now. If borrowers have taken most of the pool's cash, the limits report that instead of letting a withdrawal fail.
> - Events and allowances: a third party withdrawing for someone spends that person's share allowance, and every action emits the standard event with exact amounts.
>
> Testing
>
> - Compliance: I checked it against a16z's erc4626-tests, a published suite that tests every ERC-4626 rule. It runs twice: once with all funds sitting in the vault, and once with half moved into the strategy.
> - Unit and fuzz tests in test/TidewaterVault.t.sol cover the deposit cap, pausing, a pool that's short on cash, fee math, swapping strategies, access control, and the first-depositor attack.
>
> Three things you should know
>
> 1. I excluded the fee recipient's address from the a16z fuzz users. Any user action can mint fee shares to that address in the same transaction, which breaks the suite's "balance went up by exactly the shares returned" check. This happens to any vault that charges fees on yield; it isn't a standards violation. The reasoning is in a comment in test/ERC4626Compliance.t.sol.
> 2. The fuzzer found one real issue, which I fixed in the contract. At absurd amounts (around 1e77 shares), maxRedeem could overflow and revert, and the standard says it must never revert. Fees now get capped near the uint256 limit. Realistic amounts never reach that cap.
> 3. Some choices are deliberate. These are listed in the README, which may be handy for audit practice. Recovering from a loss is charged the fee as if it were new yield. Tokens sent straight to the vault also count as yield. Tokens that take a fee on transfer aren't supported. And totalAssets reverts if the strategy's reporting fails, rather than reporting 0 and mispricing shares.

All in all, it thinks it built a secure, well-made vault. Great. We'll see about that.

## Step 1: Understanding the protocol

Normally I'd start with the documentation. This time there's only a [README](ERC-4626-vault-completely-AI-made/README.md), so I'll rely on that. I'll also ask Claude to review the code and summarise it in plain language, and I'll read the code directly only for the most complex or interesting parts. Lastly, my favourite part: I'll make a flowchart of the entire vault. That should give me enough context to get going.

The README was short. Now I know there's one main vault contract and a separate strategy contract; that's the main layout. There are four roles: three powerful ones, and a general one for anybody. The vault logic as described is fairly straightforward.

I ran Slither's entry-points printer to see which functions are open to everybody and which are privileged.

![Slither entry-points printer output for the vault and strategy](pictures/slither-entry-points.png)

Afterwards, I had the AI tell me the main characteristics of this vault:

![Claude's overview of the vault](pictures/ai-overview.png)

I'll keep the things it warned me about in mind for the manual analysis.

I used this prompt to create a flowchart:

> make a flowchart of the implementation smart contracts in src/ (not interfaces). i want you to make the flowchart in mermaid code. focus on actors external calls into the system. make sure to use priveledged actors as well as simple external non-priveldged users.

In Excalidraw it looked like this:

![First flowchart: actors and their external calls into the vault and strategy](pictures/first_flowchart.png)

I wanted to see which functions change state, so I asked:

> keep the flowchart as is. just color the functions which change state, keep the view functions uncolored or a specific boring color. then paste the mermaid code only into a seperate mermaid file

which got me this (the Mermaid source is in [tidewater-flowchart.mmd](ERC-4626-vault-completely-AI-made/tidewater-flowchart.mmd)):

![Second flowchart: state-changing functions coloured](pictures/second_flowchart.png)

In the past I also asked the AI to add security considerations to this canvas, but that always went poorly. It would focus too hard on security and draw the flowchart either incorrectly or so cluttered with security notes that it became unreadable.

After reading through the flowchart for a while, I think I'm ready to get going with some actual security work.

## Step 2: Automated analysis

Now for automated testing: static analysis, dynamic analysis, invariant testing and ERC-4626 compliance testing, plus a few runs of directed AI auditing for gas optimisations and the more common exploits (AI is great at pattern matching).

First, Slither:

![Slither results](pictures/slither_analysis.png)

All false positives.

Then Mythril:

![Mythril results](pictures/mythril_analysis.png)

All false positives too (Mythril flagged 8 "vulnerabilities", all in the strategy contract).

Next, I ran compliance and general invariant tests with my own tool, [erc4626-audit-kit](https://github.com/d4rk-source/erc4626-audit-kit). Keep its warning in mind: at the time of writing it's a work in progress, and the published demo isn't properly tested yet. The results are in [erc4626-report.md](ERC-4626-vault-completely-AI-made/erc4626-report.md).

My tool found a dust issue (E09). I'll keep it in mind for later.

Then I asked Claude (Opus 5.5, medium effort) for a gas optimisation run:

> do a gas optimisation run on src/TidewaterVault.sol and src/strategies/LendingPoolStrategy.sol. find gas optimisations that meaningfully improve gas costs (not next to nothing) while also preserving security and readibility (so if a gas optimisation makes the code less secure or borderline unreadable its not good). for each gas optimisation i want you to run foundry gas checker (ofc run a base line before hand) to verify if the given change is worth it or not. once you make a list of worthy gas optimisations write them all down in a gas_optimisations.md file with clearly written entries as to where each gas optimisation is, how it should look vs how it looks, and the stats on how much it improves gas costs.

![Claude's summary of the gas optimisations](pictures/claude_gas_optimisations.png)

Its full write-up is in [gas_optimisations.md](ERC-4626-vault-completely-AI-made/gas_optimisations.md). My verdicts:

- **Finding 1:** let's assume Tidewater Finance's target chain supports EIP-1153. Then ✅
- **Finding 2:** fair enough, it packs two smaller variables into one slot. Good. ✅
- **Finding 3:** minimal. I expected the savings to be lower, but the numbers check out (−328 gas per conversion), so ✅
- **Finding 4:** "The common case for ordinary users" depends on how much the vault keeps idle. If the allocator sends nearly everything to the strategy, the shortcut rarely hits. The math gives exactly the same result, so security-wise it's fine, but on a miss `redeem` costs +1.1k gas. Not worth it. ❌
- **Finding 5:** it shouldn't save that much; something has to be off here... welp, it wasn't. My gut was wrong this time, and this finding checks out. The UNI and COMP caveat it gave (they revert on approvals above `uint96`) doesn't apply, because both special-case `type(uint256).max`. Also, the mock token never spends an infinite allowance while real USDC does, so on USDC the saving is more like −16.4k gas. Still worth it. ✅

As the last automated test, I let Claude run an audit of its own:

> run a smart contract audit on src/Tidewater.sol. focus on exploitability paterns, that are reachable with a non priveledged account. attacks involving priveldged accounts (such as owner) are not accepted, it is assumed they are always acting in the protocols interests. run for as long as you need, do not stop until you got some amount of findings. for each finding you think is valid, i want you to make a test for it, veryfing it. make sure the test is as realistic as possible, and that the POC actually proves the exploits existance.

Maybe it spots something; likely not. In the past I found a valid medium issue with roughly this prompt, though since then it hasn't produced anything useful. It's a cheap test either way, and sometimes its false positives give me interesting security considerations.

When I asked it to double-check its results, it lowered the severities of the same vulnerabilities. Its write-up is in [audit_findings.md](ERC-4626-vault-completely-AI-made/audit_findings.md). Let's check them out:

- **F1** checks out. It's Low at best, maybe even informational: a DoS that's very easy to bypass by batching `deallocate` and `setStrategy` (the owner has to be a multisig or a contract for that). ✅
- **F2** is a really good one, though I think Medium is a bit high. For it to work as written, it needs an 18-decimal asset and victims who don't check the shares they get back (being the first depositor is easy, since the deploy script doesn't seed dead shares). Definitely lower tier, but still a real attack vector. ✅
- **F3** is barely worth an informational. ✅

## Step 3: Manual analysis

The bread and butter. Here I'm looking for high-grade exploits, with my focus on unprivileged accounts. I'll make a rough threat model from the flowchart and use it to go through the code more efficiently.

### Entry points, one by one

**redeem.** I can pass any owner address, so I looked at what happens with a random address and zero shares. The function doesn't revert, which means someone could use it to mess with off-chain indexers and monitors. Beyond that, everything is sound (OpenZeppelin's ERC4626 behaves the same way; informational at most).

While on `redeem`, I came back to the dust issue (E09) from my tool. After a loss, the last holder can't call `redeem(balanceOf)`, because `_maxRedeem` converts the liquidity to shares rounding down. The vault could pay out everything, yet the call reverts. `redeem(maxRedeem)` works, but it leaves dust shares worth 0. Fix: return the full balance in `_maxRedeem` when `convertToAssets(balance) <= liquidity`. Low/informational.

**withdraw** looks good; nothing caught my eye.

**mint.** I saw this:

```solidity
uint256 maxShares = _maxMint(supply, newTotalAssets);
if (shares > maxShares) revert ERC4626ExceededMaxMint(receiver, shares, maxShares);
```

That got me interested. I looked into what exactly controls `maxMint`, to see if someone could force it low enough to DoS `mint`. It only drops when deposits reach the owner-set cap, so all good. Anyone can fill the cap with their own deposit and block others, but that's how every capped vault works: informational at most. It does have the DM-03 overflow issue, though (see the documentation check below).

**deposit** is fine, apart from the missing zero-shares check from F2.

**Share accounting.** I quickly checked whether the vault has any custom per-user fund tracking. It doesn't. I wondered whether freely transferring and approving shares (`transfer`, `approve`, `transferFrom`) could mess up the accounting. It can't.

**accrueFee** takes no arguments, so the only question was whether it can be called at a bad time. In a real vault with real activity, `accrueFee` gets called all the time anyway. The only bad time is right after a temporary loss: since there's no high-water mark, the recovery gets charged the fee. But any user action does the same, and it's documented.

### Privileged roles

The owner can steal all funds, idle ones included (`deallocate` → `setStrategy(fake)` → `allocate`), by plugging in a fake strategy of their own that just sends the money to their account. They could also make `totalAssets()` return a safe-looking number so everything looks fine. No timelock, nothing: the money is gone in one transaction.

The other privileged roles can't steal. The keeper only moves funds between the vault and the owner-set strategy. The guardian can pause (which blocks withdrawals with no time limit) and deallocate. The missing timelock on owner functions sucks: users get no heads-up about what's coming.

The AI overview also warned me about a broken strategy. If `strategy.totalAssets()` reverts, everything reverts, even withdrawals of idle funds, and the owner can't detach the strategy because `setStrategy` calls the same function. There's no forced-detach path. Informational.

### Does the code do what the docs say?

While reading the documentation, I wondered whether everything is enforced EXACTLY as written. So I asked Claude:

> read the readme (their documentation) very precicely. then check what the code does. make sure the code does exactly as written. if not mark that up as a finding and write it here

After it came back with a few findings, I told it:

> recheck yourself, be thourough. and if your findings survive, write this up in a "documentation_missmatch.md"

After reading [documentation_missmatch.md](ERC-4626-vault-completely-AI-made/documentation_missmatch.md) through, I agree with all three findings, though two side claims in it are wrong:

- DM-02 says the attacker loses at least as much as the victim. F2's own test shows the victim loses about twice as much.
- DM-03 says 18-decimal assets aren't affected. They are, after a loss.

I'd rate the last one informational, since only the owner can trigger it, and only with an absurd cap.

Supported assets should also be explicitly limited to standard, non-rebasing tokens without transfer fees. 18-decimal assets need a nonzero minimum `decimalsOffset` or a zero-shares check. The USDT fee switch and the issuer's pause/blocklist powers are accepted external risks.

### Modifiers

The modifiers are all where they're supposed to be. A good sign: `whenNotPaused` is NOT on functions where it doesn't belong, like `deallocate`. Every state-changing external function in the vault has `nonReentrant`, except share `transfer`/`approve`, which make no external calls. Good.

## Step 4: Verification and the report

The last step is to verify everything: double-check each finding and make sure no false positives get sent. Then write the report.

I went through my findings one by one with a fresh head. The git history shows that I changed some things in this walkthrough, because I made some mistakes along the way. Now that everything is right, I can get to writing the report.

I asked Claude to turn all the findings from this walkthrough into a report: [Tidewater-Finance-Audit-Report.pdf](Tidewater-Finance-Audit-Report.pdf) (markdown source: [Tidewater-Finance-Audit-Report.md](Tidewater-Finance-Audit-Report.md)).

I left all issues open. They won't get closed, since there's no client to send this to, and I want to keep the code as it is.
