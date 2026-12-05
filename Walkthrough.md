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

Starting the audit:

1. I review what the protocol is about. id read the documentation usually, this time there's only a readme. so i'll be relying on the readme, I will also ask for claude AI to review and give a sumary in a clear language, also look directly at the code only for the most complex/interesting parts. lastly, my favorite, ill make a flowchart showing the entire vault, that should suffice for giving me enough context to get going.

so the readme was short. now i know there's one main vault contract, and another that is strategy. that's the main layout. there are 4 roles. 3 powerful ones and a general one for anybody. the given vault logic is fairly straight forward.

ran slither to see the entry points. wanted to see what fundtions are for everybody and for priveledged.

![slither-entry-points.png didn't load](pictures/slither-entry-points.png)

afterwards ran the ai to tell me the main qualities of this vault

![alt text](pictures/ai-overview.png)
ill keep in mind for manual analysis part of the things it warned me about

i used this prompt to create a flowchart - "make a flowchart of the implementation smart contracts in src/ (not interfaces). i want you to make the flowchart in mermaid code. focus on actors external calls into the system. make sure to use priveledged actors as well as simple external non-priveldged users."
in excalidraw it looked like ![alt text](pictures/first_flowchart.png)

I wanted the see which functions change state so i asked it - "keep the flowchart as is. just color the functions which change state, keep the view functions uncolored or a specific boring color. then paste the mermaid code only into a seperate mermaid file"
which got me![alt text](pictures/second_flowchart.png)

back in the day i used to also ask for the ai to make security considerations on this canvas, but that always went poorly. it would focus too hard on the security and make the flowchart either incorectly or extremly unreadable with all the security considerations.

after reading through the flowchart for a bit, i think im ready to get going with some actuall security work.

2. now i do automated testing. that would be: static analysis, dynamic analysis, invariant testing, erc-4626 compliance testing. a few runs of directed AI auditing at gas optimisations & more common exploits (AI is great at pattern matching).

firstly, slither ![alt text](pictures/slither_analysis.png)
false positives

mythril ![alt text](pictures/mythril_analysis.png)
all false positives too (there were 8 caught "vulns" by mythril in the strategy contract)

I did a complience and general invariant test with my erc4626-audit-kit tool you can find on my github (just keep in mind the warning, at time of writing the published demo is not even tested properly, its a work in progress). you can check the results in this file - ERC-4626-vault-completely-AI-made/erc4626-report.md

my tool found a dust issue, ill keep it in mind for later.

I asked claude (Opus 5.5 with medium effort) to "do a gas optimisation run on src/TidewaterVault.sol and src/strategies/LendingPoolStrategy.sol. find gas optimisations that meaningfully improve gas costs (not next to nothing) while also preserving security and readibility (so if a gas optimisation makes the code less secure or borderline unreadable its not good). for each gas optimisation i want you to run foundry gas checker (ofc run a base line before hand) to verify if the given change is worth it or not. once you make a list of worthy gas optimisations write them all down in a gas_optimisations.md file with clearly written entries as to where each gas optimisation is, how it should look vs how it looks, and the stats on how much it improves gas costs."

![alt text](pictures/claude_gas_optimisations.png)

lets assume Tidewater finance target chain supports EIP-1153, so then finding 1✅
finding 2 - fair enough, packing two smaller size variables into one, good, good.✅
finding 3 - minimal, i thought the numbers for saved gas would be lower, but they check out (-328 per conversion), so ✅
finding 4 - "The common case for ordinary users" depends on how much the vault keeps idle. If the allocator sends nearly everything to the strategy, the shortcut rarely hits. the math gives the exact same result so security wise its fine, but on a miss redeem costs +1.1k gas. not worth it.❌
finding 5 - it shouldn't save that much, there has to be something a bit off here... welp it wasn't. my gut was wrong this time and this finding checks out. the UNI and COMP caveat it gave (revert on approvals above `uint96`) doesn't apply here, they special case `type(uint256).max`. also the mock token never spends an infinite allowance while real USDC does, so on USDC its more like -16.4k, still worth it✅

as a last automated test im letting claude just do an audit with - "run a smart contract audit on src/Tidewater.sol. focus on exploitability paterns, that are reachable with a non priveledged account. attacks involving priveldged accounts (such as owner) are not accepted, it is assumed they are always acting in the protocols interests. run for as long as you need, do not stop until you got some amount of findings. for each finding you think is valid, i want you to make a test for it, veryfing it. make sure the test is as realistic as possible, and that the POC actually proves the exploits existance.". maybe it spots something, likely not. in the past i have found a valid medium issue with just this prompt (roughly). though since then it doesn't provide any useful results, its a cheap test either way, sometimes i get some interesting security considerations from the false positives.

after asking it to double check its results, it gave lower severities for the same vulns, lets check them out.

F1 - checks out. its certantly low at best. maybe even an informational. very easily bypassable DOS attack by batching deallocate and setStrategy (owner has to be a multisig/contract for that). ✅

F2 - real good, I think medium is a bit high. for this to work as written it needs an 18 decimal asset and victims that don't check the shares they get back (being the first depositor is easy, the deploy script doesn't seed dead shares). definetly lower tier, but still, real vector ✅

F3 - barely informational worthy✅

3. the bread and butter - manual analysis. i will be looking for high grade exploits with manual analysis. My focus will be on unpriviledged accounts. i will make a rough threat model from the flowchart from before, and using it i will be able to manually check out the code in a more efficient route.

so going one by one on the entry functions, starting with redeem, i saw i can put any owner address, so i started looking what if i put a random address and shares as zeros. the function does not revert, which means one could use it for messing with ofchain indexors/monitors but besides that everything is sound. (same as OZ's ERC4626, informational at most)

while on redeem i came back to the dust issue (E09) from my tool. after a loss the last holder can't redeem(balanceOf), because \_maxRedeem converts liquidity to shares rounding down, so the vault could pay it all but it reverts. redeem(maxRedeem) works but leaves dust shares worth 0. fix - return the full balance in \_maxRedeem when convertToAssets(balance) <= liquidity. low/informational.

withdraw looks good, nothing caught my eye

mint i saw 'uint256 maxShares = maxMint(supply, newTotalAssets); if (shares > maxShares) revert ERC4626ExceededMaxMint(receiver, shares, maxShares);' which got me interested, i went on looking for what exactly controls maxMint to see if one could force the return to be so low it would DOS this mint function. - it reverts when the balance amount hits the owner set cap, all good. anyone can fill the cap with their own deposit and block others, but thats how every capped vault works, informational at most. though it has the DM-03 overflow issue

deposit is good (besides the missing zero shares check from F2).

i quickly checked out if this vault has any custom per user fund tracking system. it doesn't. i wondered if the ability to freely send/approve/sendFrom the shares could mess anything up in the accounting. it cannot.

lastly about accrueFee, it has no args. the only considerration was can it be called at a bad time, but in a read vault with real activity, accrueFee would be getting called all the time. the only bad time is right after a temporary loss, since there's no high water mark the recovery gets charged the fee, but any user action does the same and its documented.

while looking through the priveledged roles, i see that the owner can steal all funds (idle too, deallocate -> setStrategy(fake) -> allocate) by plugging in a fake strategy he wrote which just sends the money to his account. also he could make a totalAssets() return a safe number so everything looks OK. No timelock, no nothing, just take the money in one transaction.

the other priveldged roles can't steal, keeper only moves funds between the vault and the owner set strategy, guardian can pause (which blocks withdrawals with no time limit) and deallocate. the no timelock on owner functions sucks. users don't get any heads up on whats happening.

also the AI overview warned me about a broken strategy. if strategy.totalAssets() reverts, everything reverts, even withdrawing idle funds, and the owner can't detach it since setStrategy calls the same function. no forced detach path, informational.

while reading the documentation i thought about if this is enforced EXACTLY as written. so i asked claude to "read the readme (their documentation) very precicely. then check what the code does. make sure the code does exactly as written. if not mark that up as a finding and write it here" after it came back to me with a few findings, i told it "recheck yourself, be thourough. and if your findings survive, write this up in a "documentation_missmatch.md"".

after reading it through, i aggree with all three findings here, though two side claims in there are wrong. DM-02 says the attacker loses at least what the victim loses, F2's own test shows the victim loses ~2x. DM-03 says 18 decimal assets aren't affected, they are after a loss. for the last one i would consider it informational, only the owner can trigger it with an absurd cap.

also Supported assets should be explicitly limited to standard non-rebasing, non-fee tokens. 18-decimal assets need a nonzero minimum decimalsOffset or a zero-share check. The USDT fee switch and issuer pause/blocklist are accepted external risks.

modifiers are all present where they are supposed to be. a good thing is that whenNotPaused is NOT placed on functions its not supposed to be on like deallocate and such. no user external function doesn't have nonReentrant modifier in the whole vault (besides share transfer/approve, which make no external calls), good.

4. the last step is to verify everything, double check each finding, make sure no false postives are being sent. and making the report out of it.

went through my findings one by one with a fresh head. you can see in the git history that i changed some things in this walkthrough, because i made some mistakes along the way. now that everything is right i can get to writing the report.

I asked claude to make a report with all findings from this walkthrough. you can find it Tidewater-Finance-Audit-Report.pdf

I left all issues open, and they won't get closed since there isn't any person to send this to, and i want to keep the code as is.
