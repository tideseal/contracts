#!/usr/bin/env python3
"""Compare a Slither JSON report against the committed baseline.

CI fails only when a new High or Medium impact finding appears.
Known, already-triaged findings stay visible in the job summary and artifacts.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from collections import Counter
from pathlib import Path


BLOCKING_IMPACTS = {"High", "Medium"}


def fingerprint(detector: dict) -> str:
    files: list[str] = []
    names: list[str] = []
    for element in detector.get("elements") or []:
        mapping = element.get("source_mapping") or {}
        filename = mapping.get("filename_relative") or ""
        if filename and filename not in files:
            files.append(filename)
        if element.get("name"):
            names.append(f"{element.get('type')}:{element.get('name')}")
    description = " ".join((detector.get("description") or "").split())
    raw = "|".join(
        [
            detector.get("check") or "",
            detector.get("impact") or "",
            detector.get("confidence") or "",
            files[0] if files else "",
            names[0] if names else "",
            description,
        ]
    )
    digest = hashlib.sha256(raw.encode()).hexdigest()
    extra = "|".join(
        sorted(
            f"{(element.get('source_mapping') or {}).get('filename_relative', '')}:"
            f"{element.get('type')}:{element.get('name')}"
            for element in (detector.get("elements") or [])
        )
    )
    # Duplicate descriptions are disambiguated with the full element list.
    return digest, extra


def load_detectors(path: Path) -> list[dict]:
    data = json.loads(path.read_text())
    return list((data.get("results") or {}).get("detectors") or [])


def finding_record(detector: dict, digest: str) -> dict:
    files: list[str] = []
    names: list[str] = []
    for element in detector.get("elements") or []:
        mapping = element.get("source_mapping") or {}
        filename = mapping.get("filename_relative") or ""
        if filename and filename not in files:
            files.append(filename)
        if element.get("name"):
            names.append(f"{element.get('type')}:{element.get('name')}")
    description = " ".join((detector.get("description") or "").split())
    return {
        "fingerprint": digest,
        "check": detector.get("check"),
        "impact": detector.get("impact"),
        "confidence": detector.get("confidence"),
        "file": files[0] if files else "",
        "element": names[0] if names else "",
        "summary": description[:300],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", required=True)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--summary", default="")
    args = parser.parse_args()

    detectors = load_detectors(Path(args.report))
    baseline = json.loads(Path(args.baseline).read_text())
    known = {item["fingerprint"] for item in baseline.get("findings") or []}

    records = []
    seen: set[str] = set()
    for detector in detectors:
        digest, extra = fingerprint(detector)
        if digest in seen:
            digest = hashlib.sha256((digest + "|" + extra).encode()).hexdigest()
        seen.add(digest)
        records.append(finding_record(detector, digest))

    new_findings = [item for item in records if item["fingerprint"] not in known]
    new_blocking = [item for item in new_findings if item["impact"] in BLOCKING_IMPACTS]
    counts = Counter(item["impact"] for item in records)
    classes = len({item["check"] for item in records})

    lines = [
        "## Slither",
        "",
        f"- Results: **{len(records)}**",
        f"- Detector classes: **{classes}**",
        f"- High: **{counts.get('High', 0)}** · Medium: **{counts.get('Medium', 0)}** · "
        f"Low: **{counts.get('Low', 0)}** · Informational: **{counts.get('Informational', 0)}**",
        f"- Known baseline findings: **{len(known)}**",
        f"- New findings: **{len(new_findings)}** (blocking High/Medium: **{len(new_blocking)}**)",
        "",
        "Known findings are already triaged. CI fails only on new High or Medium impact results.",
        "",
    ]
    if new_blocking:
        lines.append("### New High/Medium findings")
        lines.append("")
        lines.append("| Impact | Confidence | Check | File | Summary |")
        lines.append("|---|---|---|---|---|")
        for item in new_blocking:
            summary = (item["summary"] or "").replace("|", "\\|")
            lines.append(
                f"| {item['impact']} | {item['confidence']} | `{item['check']}` | "
                f"`{item['file']}` | {summary} |"
            )
        lines.append("")
    elif new_findings:
        lines.append("New Low/Informational findings were reported and did not fail CI.")
        lines.append("")

    summary_text = "\n".join(lines) + "\n"
    if args.summary:
        Path(args.summary).write_text(summary_text)
    step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if step_summary:
        with open(step_summary, "a", encoding="utf-8") as handle:
            handle.write(summary_text)

    print(summary_text)
    if new_blocking:
        print("New High/Medium Slither findings are not in the baseline.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
