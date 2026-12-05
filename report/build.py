#!/usr/bin/env python3
"""Render Tidewater-Finance-Audit-Report.md into a styled PDF.

Usage:  python3 report/build.py
Needs:  pandoc (3.x) and XeLaTeX (TeX Live with tcolorbox, tabularray, fvextra, tocloft, titlesec),
        plus the Liberation Sans, JetBrains Mono and DejaVu fonts.

The markdown file stays the single source of truth: this script only adds the cover, the table of
contents, the page layout and the styling (template.tex, filter.lua, solidity.xml).
"""
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
MD = ROOT / "Tidewater-Finance-Audit-Report.md"
PDF = ROOT / "Tidewater-Finance-Audit-Report.pdf"
BUILD = HERE / ".build"


def split_markdown(text):
    """Return (title, front-matter table as dict, body starting at section 1)."""
    lines = text.splitlines()
    title = lines[0].lstrip("# ").strip()
    meta = {}
    for line in lines[1:]:
        if line.strip() == "---":
            break
        m = re.match(r"\|\s*\*\*(.+?)\*\*\s*\|\s*(.+?)\s*\|\s*$", line)
        if m:
            meta[m.group(1)] = m.group(2)
    return title, meta, text[text.index("## 1. "):]


def metadata(title, meta):
    name, _, kind = title.partition(":")
    subtitle = meta.get("Protocol", "").partition(":")[2].strip() or kind.strip()
    rows = ["Prepared by", "Report date", "Report version", "Review period"]
    return {
        "header-left": title.replace(":", " ·"),
        "header-right": f'Version {meta.get("Report version", "")} · {meta.get("Report date", "")}',
        "prepared-by": meta.get("Prepared by", ""),
        "report-date": meta.get("Report date", ""),
        "cover-name": name.strip(),
        "cover-subtitle": subtitle,
        "cover-meta": [{"k": r, "v": meta[r]} for r in rows if r in meta],
    }


def run(cmd, **kw):
    result = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if result.returncode != 0:
        sys.stdout.write(result.stdout[-4000:])
        sys.stderr.write(result.stderr[-4000:])
        sys.exit(f"command failed: {' '.join(map(str, cmd[:2]))}")
    return result


def main():
    for tool in ("pandoc", "xelatex"):
        if not shutil.which(tool):
            sys.exit(f"{tool} not found on PATH")
    BUILD.mkdir(exist_ok=True)

    title, meta, body = split_markdown(MD.read_text())
    (BUILD / "body.md").write_text(body)
    (BUILD / "meta.json").write_text(json.dumps(metadata(title, meta), ensure_ascii=False))

    run([
        "pandoc", str(BUILD / "body.md"), "-f", "gfm", "-t", "latex", "-s",
        "--shift-heading-level-by=-1",
        "--template", str(HERE / "template.tex"),
        "--lua-filter", str(HERE / "filter.lua"),
        "--syntax-definition", str(HERE / "solidity.xml"),
        "--metadata-file", str(BUILD / "meta.json"),
        "-o", str(BUILD / "report.tex"),
    ])
    # Three passes: table of contents, then page references (LastPage), then a stable layout.
    for _ in range(3):
        run(["xelatex", "-interaction=nonstopmode", "-halt-on-error", "report.tex"], cwd=BUILD)

    shutil.copyfile(BUILD / "report.pdf", PDF)
    shutil.rmtree(BUILD, ignore_errors=True)
    print(f"wrote {PDF.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
