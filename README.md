# Auditing an ERC-4626 vault: Tidewater Finance

A complete smart contract security review of an ERC-4626 yield vault, documented from the first read of the code to
the final report. Every finding has a working proof of concept, every number is reproducible, and the whole process
is written down step by step.

**[Read the audit report (PDF)](Tidewater-Finance-Audit-Report.pdf)** ·
**[Read the walkthrough](Walkthrough.md)** ·
**[See the proofs of concept](ERC-4626-vault-completely-AI-made/test)**

## What this is

This is a portfolio piece. It shows how I audit a codebase I have never seen before, and the kind of report a client
gets at the end.

The target is **Tidewater Finance**, a hypothetical USDC yield vault (`twUSDC`). Users deposit USDC, and a keeper
lends the idle funds out through a lending pool strategy. The vault has a performance fee, a deposit cap, pausing,
and four roles. Its ERC-4626 logic is written by hand rather than inherited from OpenZeppelin, so every rounding and
limit rule is custom code, which is exactly where vault bugs live.

I didn't write the vault. I asked Claude to build a realistic, fully ERC-4626-compliant protocol, and then audited
what it produced as if it were a client engagement. That gave me a fresh codebase with no known answers to look up.
It came with confident claims: 75 passing tests, 10,000 fuzz runs per property, a published compliance suite passing,
"protection against the first depositor attack". The audit tests those claims.

## Results

**0 Critical · 0 High · 0 Medium · 4 Low · 8 Informational · 4 Gas optimizations**

The vault's core accounting is sound, and the review says so. The findings are in the places that tests written by the
code's own author tend to miss: edge cases, liveness, and configurations the author didn't consider.

| ID | Finding |
|---|---|
| L-01 | Anyone can block strategy migration and detachment by supplying dust on behalf of the current strategy |
| L-02 | Assets with 18 or more decimals get a single virtual share; zero-share deposits are accepted and can be captured |
| L-03 | `redeem(balanceOf)` reverts on a full exit after a loss |
| L-04 | `max*` functions revert when `strategy.totalAssets()` reverts, which the EIP forbids |
| I-01 | The owner can move all vault assets to an arbitrary strategy, and privileged actions have no delay |
| G-01 to G-04 | Measured gas savings of 4.2k to 5.2k gas on every user action, and 24.8k on `allocate` |

The full list, with impact, likelihood, proofs of concept and verified fixes, is in the
[report](Tidewater-Finance-Audit-Report.pdf).

## What this shows

- **A structured process.** I build context first (README, role map, flowcharts, Slither's entry points), then run
  automated analysis, then do a manual review driven by a threat model, then verify everything before writing.
- **Proofs, not opinions.** Every finding has a Foundry test that demonstrates it. Recommended fixes were applied
  to a scratch copy to confirm that the PoC fails afterwards while the existing suites still pass.
- **Triage of tool and AI output.** Every Slither and Mythril result was triaged by hand, and none of them was a real
  issue. Claude's own audit pass overrated its findings, and I re-rated them (for example, F2 from Medium to Low).
  Its documentation check contained two wrong side claims, and I corrected them.
- **Honest severity.** Nothing is inflated to make the report look better. A vault with no High or Medium issues is
  reported as one.
- **Gas work that is measured.** Each optimization was benchmarked in isolation against a baseline. One that looked
  good on paper was rejected, because it costs more gas whenever the vault keeps little idle.
- **Own tooling.** The stateful invariant check that caught L-03 (E09) comes from
  [erc4626-audit-kit](https://github.com/d4rk-source/erc4626-audit-kit), an ERC-4626 compliance and invariant testing
  kit I wrote.
- **A client-ready report.** Severity matrix, scope with file hashes, methodology, findings with locations linked to
  the exact lines, static analysis triage, and test results.

## What's in this repository

| Path | What it is |
|---|---|
| [`Tidewater-Finance-Audit-Report.pdf`](Tidewater-Finance-Audit-Report.pdf) | The final audit report ([markdown source](Tidewater-Finance-Audit-Report.md)) |
| [`Walkthrough.md`](Walkthrough.md) | My step-by-step thought process during the audit |
| [`ERC-4626-vault-completely-AI-made/`](ERC-4626-vault-completely-AI-made) | The audited Foundry project: the vault, its own tests, and my audit tests |
| [`ERC-4626-vault-completely-AI-made/README.md`](ERC-4626-vault-completely-AI-made/README.md) | The protocol's documentation, as written by its author (audited as-is) |
| [`ERC-4626-vault-completely-AI-made/test/`](ERC-4626-vault-completely-AI-made/test) | PoCs: `AuditFindings`, `AuditFindingsVerify`, `AdditionalFindings`, `DocumentationMismatch`, `Audit4626`, `GasBenchmark` |
| `ERC-4626-vault-completely-AI-made/*.md` | Working notes from the AI-assisted passes, which I triaged in the walkthrough: [`audit_findings.md`](ERC-4626-vault-completely-AI-made/audit_findings.md), [`gas_optimisations.md`](ERC-4626-vault-completely-AI-made/gas_optimisations.md), [`documentation_missmatch.md`](ERC-4626-vault-completely-AI-made/documentation_missmatch.md), and the audit kit's [`erc4626-report.md`](ERC-4626-vault-completely-AI-made/erc4626-report.md) |
| [`pictures/`](pictures) | Screenshots and flowcharts used in the walkthrough |
| [`report/`](report) | The script that renders the report's markdown into the PDF |

### The commit history is the audit timeline

| Commit | Date | What happened |
|---|---|---|
| `cbc69b6` Initial commit | Nov 26, 2026 | The vault exactly as Claude produced it. This is the reviewed commit. |
| `6946d7b` pre-audit notes | Nov 26, 2026 | Getting the vault built, and its author's claims |
| `a4a0b11` step 1 | Nov 27, 2026 | Understanding the protocol: README, roles, flowcharts |
| `e629f0d` step 2 | Nov 30, 2026 | Automated analysis: Slither, Mythril, audit kit, gas run, AI audit pass, PoCs |
| `99ee91c` step 3 | Dec 5, 2026 | Manual review and the documentation check. `TidewaterVault.sol` was only reformatted here (whitespace, no logic change); the report's line references point to this commit. |
| `2cf4fee` step 4 | Dec 5, 2026 | Verification of every finding, extra PoCs, and the report. Tagged [`raw-walkthrough`](https://github.com/d4rk-source/Walkthrough-of-auditing-a-custom-ERC-4626-vault/blob/raw-walkthrough/Walkthrough.md): the last version of the walkthrough before AI polishing. |

## Reproduce it

You need [Foundry](https://book.getfoundry.sh/getting-started/installation). All dependencies are vendored in `lib/`,
so there's nothing else to install.

```bash
cd ERC-4626-vault-completely-AI-made
forge build

# Proofs of concept for every finding (about 10 seconds)
forge test --match-path "test/{AuditFindings,AuditFindingsVerify,AdditionalFindings,DocumentationMismatch}.t.sol" -vv

# Gas benchmarks
forge test --match-contract GasBenchmark --isolate

# Everything, including the a16z suite and the audit kit's invariants (several minutes)
forge test
```

The full `forge test` run ends with 2 failing tests out of 295. That's expected: both are the audit kit's E09
invariant, which is finding L-03. They fail because the bug is real.

To rebuild the PDF after editing the report's markdown, run `python3 report/build.py` (needs pandoc and XeLaTeX).

## How AI was used

AI is part of my toolkit, and I'm open about where:

- The audited vault was generated by Claude on purpose, to get an unseen codebase (see [What this is](#what-this-is)).
- During the audit, Claude summarised the code, drew the flowcharts, and ran a gas optimization pass, a
  pattern-matching audit pass and a documentation-versus-code check. Every one of those results was checked by hand,
  and the walkthrough shows what I kept and what I threw out.
- Claude helped format the final report and polished the grammar of the walkthrough. My unedited writing is in the
  [original walkthrough](https://github.com/d4rk-source/Walkthrough-of-auditing-a-custom-ERC-4626-vault/blob/raw-walkthrough/Walkthrough.md).

The threat model, the manual review, the severity calls and the decision on what counts as a finding are mine.

## About me

I'm Alex Cipher ([d4rk-source](https://github.com/d4rk-source) on GitHub), an independent smart contract security
researcher. If you'd like your code reviewed, reach out through my GitHub profile.
