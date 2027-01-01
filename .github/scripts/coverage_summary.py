#!/usr/bin/env python3
"""Turn `forge coverage --report summary` output into a GitHub job summary table."""

from __future__ import annotations

import argparse
import os
import re
from pathlib import Path

ROW = re.compile(
    r"^\|\s*(?P<file>[^|]+?)\s*\|\s*(?P<lines>[^|]+?)\s*\|\s*(?P<statements>[^|]+?)\s*\|"
    r"\s*(?P<branches>[^|]+?)\s*\|\s*(?P<funcs>[^|]+?)\s*\|$"
)


def parse_rows(text: str) -> list[dict[str, str]]:
    rows: list[dict[str, str]] = []
    for line in text.splitlines():
        match = ROW.match(line.strip())
        if not match:
            continue
        file_name = match.group("file").strip()
        if file_name in {"File", ""} or set(file_name) <= {"-"}:
            continue
        rows.append(
            {
                "file": file_name,
                "lines": match.group("lines").strip(),
                "statements": match.group("statements").strip(),
                "branches": match.group("branches").strip(),
                "funcs": match.group("funcs").strip(),
            }
        )
    return rows


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()

    text = Path(args.input).read_text(errors="replace")
    rows = parse_rows(text)
    src_rows = [row for row in rows if row["file"].startswith("src/") or row["file"].startswith("script/")]
    total = next((row for row in rows if row["file"] == "Total"), None)

    lines = [
        "## Coverage",
        "",
        "Generated with `forge coverage --keep-optimizer`. Optimizer/viaIR builds can merge or miss items.",
        "This job is non-blocking.",
        "",
    ]
    if total:
        lines.extend(
            [
                f"- Total lines: **{total['lines']}**",
                f"- Total statements: **{total['statements']}**",
                f"- Total branches: **{total['branches']}**",
                f"- Total functions: **{total['funcs']}**",
                "",
            ]
        )
    lines.extend(
        [
            "| File | Lines | Statements | Branches | Functions |",
            "|---|---|---|---|---|",
        ]
    )
    for row in src_rows:
        lines.append(
            f"| `{row['file']}` | {row['lines']} | {row['statements']} | {row['branches']} | {row['funcs']} |"
        )
    if total:
        lines.append(
            f"| **Total** | {total['lines']} | {total['statements']} | {total['branches']} | {total['funcs']} |"
        )
    if not rows:
        lines.append("| _coverage table unavailable_ | | | | |")
        lines.append("")
        lines.append("```")
        lines.append(text[-4000:])
        lines.append("```")

    output = "\n".join(lines) + "\n"
    Path(args.output).write_text(output)
    step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if step_summary:
        with open(step_summary, "a", encoding="utf-8") as handle:
            handle.write(output)
    print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
