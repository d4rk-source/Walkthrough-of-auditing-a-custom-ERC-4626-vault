#!/usr/bin/env python3
"""
ERC4626 audit kit — run the compliance suite and print a readable report.

Adapter mode (from your audit repo, which has a harness inheriting ERC4626ComplianceSuite):
    python3 lib/erc4626-audit-kit/report/audit4626.py --match-contract Audit4626

Fork mode (no code at all; runs inside the kit repo):
    python3 report/audit4626.py --fork --vault 0xVAULT --rpc $RPC_URL [--block 21000000]

Exit code: 0 = no failures, 1 = failures found, 2 = forge/compile error.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

KIT_ROOT = Path(__file__).resolve().parent.parent
REGISTRY = json.loads((Path(__file__).resolve().parent / "properties.json").read_text())

TEST_RE = re.compile(r"^(test|invariant)_([SCE]\d{2})_(\w+)\(")
SEVERITY_ORDER = ["Critical", "High", "Medium", "Low-Medium", "Low", "Info", "Setup"]
NOISE_LOGS = ("Bound result",)


@dataclass
class Result:
    pid: str
    test: str
    status: str  # PASS | FAIL | SKIP
    mode: str = "phase1"  # phase1 (fuzz test) | stateful (invariant)
    reason: str = ""
    args: str = ""
    logs: list[str] = field(default_factory=list)
    sequence: list[str] = field(default_factory=list)  # handler calls of the shrunk failing sequence
    stateful_only: bool = False  # failed statefully while the same ID passed in phase 1

    @property
    def meta(self) -> dict:
        return REGISTRY.get(self.pid, {"title": self.test, "severity": "?", "level": "?", "clause": "", "group": "?"})


# ----------------------------------------------------------------------------
# forge
# ----------------------------------------------------------------------------


def run_forge(cwd: Path, env: dict, extra: list[str]) -> dict:
    cmd = ["forge", "test", "--json", "-vv", *extra]
    print(f"$ {' '.join(cmd)}  (cwd={cwd})", file=sys.stderr)
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    out = proc.stdout.strip()
    start = out.find("{")
    if start == -1:
        sys.stderr.write(proc.stderr or out)
        sys.stderr.write("\nforge produced no JSON (compile error or no matching tests).\n")
        sys.exit(2)
    try:
        return json.loads(out[start:])
    except json.JSONDecodeError:
        sys.stderr.write(out[:4000] + "\n" + proc.stderr)
        sys.stderr.write("\ncould not parse forge JSON output.\n")
        sys.exit(2)


def parse(raw: dict) -> dict[str, list[Result]]:
    suites: dict[str, list[Result]] = {}
    for suite_id, suite in raw.items():
        results = []
        for test, r in suite.get("test_results", {}).items():
            m = TEST_RE.match(test)
            if not m:
                continue  # not a kit property
            status = {"Success": "PASS", "Failure": "FAIL", "Skipped": "SKIP"}.get(r.get("status"), r.get("status"))
            mode = "stateful" if m.group(1) == "invariant" else "phase1"
            args, seq = "", []
            ce = r.get("counterexample") or {}
            if isinstance(ce, dict) and "Single" in ce:
                args = ce["Single"].get("raw_args") or ce["Single"].get("args") or ""
            if isinstance(ce, dict) and "Sequence" in ce:
                calls = ce["Sequence"][1] if isinstance(ce["Sequence"], list) and len(ce["Sequence"]) == 2 else []
                seq = [c.get("func_name") or "?" for c in calls]
            logs = [l for l in (r.get("decoded_logs") or []) if not l.startswith(NOISE_LOGS)]
            results.append(Result(m.group(2), test.split("(")[0], status, mode,
                                  (r.get("reason") or "").strip(), args, logs, seq))
        if results:
            p1_failed = {r.pid for r in results if r.mode == "phase1" and r.status == "FAIL"}
            p1_ran = {r.pid for r in results if r.mode == "phase1"}
            for r in results:
                r.stateful_only = r.mode == "stateful" and r.status == "FAIL" and r.pid in p1_ran and r.pid not in p1_failed
            results.sort(key=lambda x: (x.mode != "phase1", x.pid))
            suites[suite_id.split(":")[-1]] = results
    return suites


# ----------------------------------------------------------------------------
# rendering
# ----------------------------------------------------------------------------

USE_COLOR = sys.stdout.isatty() and not os.environ.get("NO_COLOR")


def c(code: str, s: str) -> str:
    return f"\033[{code}m{s}\033[0m" if USE_COLOR else s


SEV_COLOR = {"Critical": "1;31", "High": "31", "Medium": "33", "Low-Medium": "33", "Low": "36", "Info": "37", "Setup": "35"}


def sev_key(r: Result) -> int:
    s = r.meta.get("severity", "?")
    return SEVERITY_ORDER.index(s) if s in SEVERITY_ORDER else len(SEVERITY_ORDER)


def short_reason(reason: str) -> str:
    # forge appends "; counterexample: ..." to fuzz failure reasons in some versions
    reason = reason.split("; counterexample")[0]
    if reason.endswith("replay failure"):
        # forge re-ran a sequence saved in cache/invariant/failures and lost the original message
        return ("replayed a previously saved failing sequence (original message not kept by forge); "
                "delete cache/invariant to re-explore from scratch")
    return reason


def render_terminal(name: str, results: list[Result]) -> None:
    for mode, title in (("phase1", "phase 1: fuzz from seeded state"), ("stateful", "phases 2-3: stateful, after random histories")):
        rs = [r for r in results if r.mode == mode]
        if rs:
            _render_section(f"{name} [{title}]", rs)


def _render_section(name: str, results: list[Result]) -> None:
    fails = sorted([r for r in results if r.status == "FAIL"], key=sev_key)
    setup = [r for r in fails if r.pid.startswith("S")]
    fails = [r for r in fails if not r.pid.startswith("S")]
    skips = [r for r in results if r.status == "SKIP"]
    passes = [r for r in results if r.status == "PASS"]

    print()
    print(c("1", f"ERC4626 compliance report — {name}"))
    print("─" * 78)
    if setup:
        print(c("35;1", "SETUP WARNINGS (results below may be incomplete)"))
        for r in setup:
            print(f"  {c('35', 'WARN')} [{r.pid}] {r.meta['title']}")
            print(f"        {r.meta['clause']}")
            if r.reason:
                print(f"        reason: {short_reason(r.reason)}")
        print()
    for r in fails:
        sev = r.meta["severity"]
        tag = c("35;1", " STATEFUL-ONLY") if r.stateful_only else ""
        print(f"{c('31;1', 'FAIL')}  {c(SEV_COLOR.get(sev, '0'), f'[{sev}?]'):<14} [{r.pid}] {r.meta['title']}{tag}")
        label = "Invariant" if r.meta.get("level") == "INVARIANT" else f"EIP ({r.meta['level']})"
        print(f"      {label}: {r.meta['clause']}")
        if r.reason:
            print(f"      reason : {short_reason(r.reason)}")
        if r.mode == "stateful":
            print(f"      trace  : ({len(r.sequence)} handler calls, shrunk; probe inputs last)")
            for l in r.logs:
                print(f"               {l}")
        else:
            for l in r.logs:
                print(f"      log    : {l}")
        if r.args:
            print(f"      fuzz   : ({r.args})  [raw inputs, before bound()]")
        print()
    for r in skips:
        print(f"{c('2', 'SKIP')}  [{r.pid}] {r.meta['title']}" + (f" — {r.reason}" if r.reason else ""))
    total = len(passes) + len(fails)
    print("─" * 78)
    print(
        f"{c('32', 'PASS')} {len(passes)}/{total}   "
        f"{c('31', 'FAIL')} {len(fails)}   {c('2', 'SKIP')} {len(skips)}   "
        f"{c('35', 'SETUP')} {len(setup)}"
    )
    print("Severities are hints. Confirm impact against how this vault is integrated.")


def render_markdown(suites: dict[str, list[Result]]) -> str:
    out = []
    for name, results in suites.items():
        fails = sorted([r for r in results if r.status == "FAIL"], key=lambda r: (r.mode != "phase1", sev_key(r)))
        out.append(f"# ERC4626 compliance report: `{name}`\n")
        n_pass = sum(r.status == "PASS" for r in results)
        out.append(f"**{n_pass} passed, {sum(not r.pid.startswith('S') for r in fails)} failed, "
                   f"{sum(r.status == 'SKIP' for r in results)} skipped.**\n")
        if fails:
            out.append("| ID | Phase | Severity (hint) | Property | Reason |")
            out.append("|---|---|---|---|---|")
            for r in fails:
                reason = short_reason(r.reason).replace("|", "\\|")
                phase = "stateful-only" if r.stateful_only else ("1" if r.mode == "phase1" else "2")
                out.append(f"| {r.pid} | {phase} | {r.meta['severity']} | {r.meta['title']} | {reason} |")
            out.append("")
            for r in fails:
                out.append(f"### {r.pid} ({'phase 1' if r.mode == 'phase1' else 'phase 2, stateful'}): {r.meta['title']}\n")
                label = "Invariant" if r.meta.get("level") == "INVARIANT" else f"EIP ({r.meta['level']})"
                out.append(f"- **{label}:** {r.meta['clause']}")
                out.append(f"- **Reason:** `{short_reason(r.reason)}`")
                if r.mode == "stateful" and r.logs:
                    out.append(f"- **Trace** ({len(r.sequence)} handler calls, shrunk; probe inputs last):")
                    out.append("  ```")
                    out.extend(f"  {l}" for l in r.logs)
                    out.append("  ```")
                else:
                    for l in r.logs:
                        out.append(f"- **Log:** `{l}`")
                if r.args:
                    out.append(f"- **Fuzz inputs (raw):** `{r.args}`")
                out.append("")
        out.append("<details><summary>All results</summary>\n")
        out.append("| ID | Phase | Status | Property |")
        out.append("|---|---|---|---|")
        for r in results:
            out.append(f"| {r.pid} | {'1' if r.mode == 'phase1' else '2'} | {r.status} | {r.meta['title']} |")
        out.append("\n</details>\n")
    return "\n".join(out)


# ----------------------------------------------------------------------------
# main
# ----------------------------------------------------------------------------


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--match-contract", help="harness contract name (regex), e.g. Audit4626")
    ap.add_argument("--root", default=".", help="Foundry project root to run in (adapter mode). Default: cwd")
    ap.add_argument("--fork", action="store_true", help="fork mode: test a deployed vault, no harness needed")
    ap.add_argument("--vault", help="[fork] vault address")
    ap.add_argument("--rpc", default=os.environ.get("RPC_URL"), help="[fork] RPC URL (default: $RPC_URL)")
    ap.add_argument("--block", type=int, help="[fork] fork block number (default: latest)")
    ap.add_argument("--runs", type=int, help="fuzz runs per property")
    ap.add_argument("--phase", choices=["all", "1", "2"], default="all", help="run only phase 1 (fuzz) or phase 2 (stateful)")
    ap.add_argument("--depth", type=int, help="[phase 2] calls per invariant run")
    ap.add_argument("--md", help="also write a Markdown report to this file")
    ap.add_argument("--json-out", help="also write the parsed results as JSON")
    ap.add_argument("forge_args", nargs="*", help="extra args passed to forge after `--`")
    a = ap.parse_args()

    env = dict(os.environ)
    extra = list(a.forge_args)
    # Kit defaults for phase 2, so a consumer repo's foundry.toml (or forge's 256x500 default)
    # doesn't make 40 invariant campaigns take forever. --runs/--depth override.
    env["FOUNDRY_INVARIANT_RUNS"] = str(a.runs or 32)
    env["FOUNDRY_INVARIANT_DEPTH"] = str(a.depth or 32)
    env["FOUNDRY_INVARIANT_FAIL_ON_REVERT"] = "false"
    if a.runs:
        extra += ["--fuzz-runs", str(a.runs)]
    if a.phase == "1":
        extra += ["--match-test", "^test_"]
    elif a.phase == "2":
        extra += ["--match-test", "^(invariant_|test_S)"]

    if a.fork:
        if not a.vault or not a.rpc:
            ap.error("--fork needs --vault and --rpc (or $RPC_URL)")
        cwd = KIT_ROOT
        env.update(FOUNDRY_PROFILE="fork", VAULT=a.vault, RPC_URL=a.rpc)
        if a.block:
            env["FORK_BLOCK"] = str(a.block)
        extra += ["--match-contract", "ForkAudit"]
    else:
        cwd = Path(a.root).resolve()
        if a.match_contract:
            extra += ["--match-contract", a.match_contract]

    suites = parse(run_forge(cwd, env, extra))
    if not suites:
        sys.stderr.write("no ERC4626 kit properties found in the run (does your harness inherit ERC4626ComplianceSuite?)\n")
        sys.exit(2)

    for name, results in suites.items():
        render_terminal(f"{name} @ {a.vault}" if a.fork else name, results)

    if a.md:
        Path(a.md).write_text(render_markdown(suites))
        print(f"\nMarkdown report written to {a.md}")
    if a.json_out:
        Path(a.json_out).write_text(json.dumps(
            {n: [r.__dict__ | {"meta": r.meta} for r in rs] for n, rs in suites.items()}, indent=2))

    any_fail = any(r.status == "FAIL" and not r.pid.startswith("S") for rs in suites.values() for r in rs)
    sys.exit(1 if any_fail else 0)


if __name__ == "__main__":
    main()
