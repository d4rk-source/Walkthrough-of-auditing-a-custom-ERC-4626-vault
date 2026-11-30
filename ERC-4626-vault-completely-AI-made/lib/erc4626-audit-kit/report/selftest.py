#!/usr/bin/env python3
"""
Validate the kit itself against the reference vaults in test/selftest.

  phase 1   (test_C*, test_S*):    must fail EXACTLY the expected IDs (results are stable).
  phase 2   (invariant_C*):        must fail every REQUIRED ID, nothing outside REQUIRED ∪ ALLOWED.
  phase 3   (invariant_E*):        same rule, plus the expected SKIPs (feature flags).
  ALLOWED holds true positives that random histories reach only sometimes.

Run from anywhere:  python3 report/selftest.py [--random]
  default: fixed fuzz seed + cleared failure cache, so runs are reproducible.
  --random: fresh seed; use it to hunt for flaky expectations or false positives.
"""

import os
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from audit4626 import KIT_ROOT, parse, run_forge  # noqa: E402

# Known, real properties of solmate's ERC4626 (shared by every Bad* vault built on it)
INFLATION = {"C70", "C71"}  # no first-depositor protection
EMPTY_VAULT = {"C38"}  # assets held at totalSupply == 0 go to the next depositor
# After a 100% loss: convertTo* divide by totalAssets == 0 (C02/C03); free mints (E07) then inflate
# supply until conversions inside max* overflow (C04-C07).
TOTAL_LOSS = {"C02", "C03", "C04", "C05", "C06", "C07"}
FREE_MINT = {"E07"}  # after a 100% loss, previewMint == 0: shares minted for free
SOL_P2 = EMPTY_VAULT | TOTAL_LOSS
SOL_P3 = FREE_MINT


def exp(p1=(), p2_req=(), p2_allow=(), p3_req=(), p3_allow=(), skips=(), solmate=True):
    p1 = set(p1) | ((INFLATION | EMPTY_VAULT) if solmate else set())
    return dict(
        p1=p1,
        p2_req=set(p2_req),
        p2_allow=set(p2_allow) | (SOL_P2 if solmate else set()),
        p3_req=set(p3_req),
        p3_allow=set(p3_allow) | (SOL_P3 if solmate else set()),
        skips=set(skips),
    )


EXPECTED = {
    "Selftest_Good": exp(solmate=False),
    "Selftest_Solmate": exp(p2_req=EMPTY_VAULT),
    # 0-share withdraw also bypasses the allowance check (C50), pays assets for no shares (E07),
    # and lowers the share price (E05)
    "Selftest_BadWithdrawRounding": exp({"C32", "C50"}, {"C32", "C50"}, p3_req={"E07"}, p3_allow={"E05", "E02"}),
    "Selftest_BadMaxDeposit": exp({"C20", "C21"}, {"C20", "C21"}),
    "Selftest_BadAllowance": exp({"C50", "C51", "C52", "C53"}, {"C50", "C51", "C52", "C53"}),
    # fee rounds tiny deposits to 0 shares -> revert within maxDeposit (C20)
    "Selftest_BadFeePreview": exp({"C10", "C20"}, {"C10"}, {"C20"}),
    "Selftest_BadMaxDependsOnBalance": exp({"C25"}, {"C25"}),
    "Selftest_BadEvent": exp({"C60"}, {"C60"}),
    # stateful-only: stale previews after time passes; seen from the exit side as E04.
    # hasFees() = true, so E05/E08 are skipped.
    "Selftest_BadFeeAccrual": exp(
        p2_req={"C14", "C16", "C22"}, p2_allow={"C23"}, p3_req={"E04"}, p3_allow={"E03"}, skips={"E05", "E08"}
    ),
    # phase 3 only: overstated totalAssets. Compliance sees max* overstated statefully (C22/C23).
    # Internal accounting ignores donations, hence S02, and no C38/C70/C71 (no donation path).
    "Selftest_BadInsolvent": dict(
        p1={"S02"},
        p2_req=set(),
        p2_allow={"C22", "C23", "C16", "C14"} | TOTAL_LOSS,
        p3_req={"E02", "E03"},
        p3_allow={"E04", "E07"},
        skips=set(),
    ),
    # phase 3 only: transfers mint hidden shares -> dilution (E05), supply moves on transfer (E08)
    "Selftest_BadTransferMint": exp(p3_req={"E05", "E08"}),
    # Low only: redeem(balanceOf) reverts after a loss, the maxRedeem path exits with dust. Not stuck value (E03).
    "Selftest_LiquidityCappedMaxRedeem": exp(p3_req={"E09"}, solmate=False),
}


def main() -> None:
    random = "--random" in sys.argv
    args = ["--match-path", "test/selftest/*"]
    shutil.rmtree(KIT_ROOT / "cache" / "invariant", ignore_errors=True)  # no stale failure replays
    if not random:
        args += ["--fuzz-seed", "1"]
    suites = parse(run_forge(KIT_ROOT, dict(os.environ), args))

    ok = True
    for name, e in EXPECTED.items():
        if name not in suites:
            print(f"MISSING  {name}")
            ok = False
            continue
        rs = suites[name]
        p1 = {r.pid for r in rs if r.mode == "phase1" and r.status == "FAIL"}
        p2 = {r.pid for r in rs if r.mode == "stateful" and r.pid[0] == "C" and r.status == "FAIL"}
        p3 = {r.pid for r in rs if r.pid[0] == "E" and r.status == "FAIL"}
        sk = {r.pid for r in rs if r.pid[0] == "E" and r.status == "SKIP"}
        problems = []
        if p1 != e["p1"]:
            problems.append(f"p1 unexpected {sorted(p1 - e['p1'])} missed {sorted(e['p1'] - p1)}")
        for tag, got, req, allow in (("p2", p2, e["p2_req"], e["p2_allow"]), ("p3", p3, e["p3_req"], e["p3_allow"])):
            if req - got:
                problems.append(f"{tag} missed {sorted(req - got)}")
            if got - req - allow:
                problems.append(f"{tag} unexpected {sorted(got - req - allow)}")
        if sk != e["skips"]:
            problems.append(f"skips {sorted(sk)} != expected {sorted(e['skips'])}")
        ok &= not problems
        print(f"{'OK ' if not problems else 'BAD'} {name:<30} p1={sorted(p1)} p2={sorted(p2)} p3={sorted(p3)}")
        for prob in problems:
            print(f"      ^ {prob}")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
