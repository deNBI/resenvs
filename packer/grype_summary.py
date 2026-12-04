#!/usr/bin/env python3
"""Render grype JSON reports as Markdown for the GitHub job summary.

Same triage tiers and table as portal-github-actions/scan-image.
"""
import argparse
import json
from pathlib import Path

TIER_NAMES = {1: "1 — Emergency", 2: "2 — Urgent", 3: "3 — Scheduled", 4: "4 — Backlog"}


def _first(value, key):
    if isinstance(value, list):
        value = value[0] if value else {}
    return (value or {}).get(key)


def epss(v) -> float:
    return _first(v.get("epss"), "epss") or 0


def is_kev(v) -> bool:
    return len(v.get("knownExploited") or []) > 0


def is_network_vector(v) -> bool:
    vector = _first(v.get("cvss"), "vector") or ""
    return all(p in vector for p in ("AV:N", "PR:N", "UI:N"))


def reason(v) -> str:
    if is_kev(v):
        return "KEV"
    if epss(v) >= 0.5:
        return "EPSS"
    if is_network_vector(v):
        return "Vector"
    return ""


def tier(v) -> int:
    if is_kev(v):
        return 1
    if epss(v) >= 0.5 or is_network_vector(v):
        return 2
    if v.get("severity") in ("Critical", "High"):
        return 3
    return 4


def num(x: float) -> str:
    return str(int(x)) if x == int(x) else str(x)


def render(report: Path, max_rows: int) -> str:
    matches = json.loads(report.read_text()).get("matches") or []
    name = report.name.removesuffix("-grype.json")
    if not matches:
        return f"### ✅ Scan Summary for `{name}`\nNo vulnerabilities found.\n"

    rows = sorted(matches, key=lambda m: tier(m["vulnerability"]))
    overall = tier(rows[0]["vulnerability"])

    lines = [
        f"<!-- scan-summary: {name} -->",
        f"### 🚨 Scan Summary for `{name}`",
        f"**Overall Triage Tier: {TIER_NAMES[overall]}**",
        "",
        "| CVE | Tier | Component | Severity | Risk | EPSS | KEV | Patch | Reason |",
        "| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |",
    ]
    for m in rows[:max_rows]:
        v = m["vulnerability"]
        e = epss(v)
        lines.append(
            f"| {v['id']} | {tier(v)} | {m['artifact']['name']} | {v.get('severity', 'Unknown')} "
            f"| {num(round(v.get('risk') or 0, 1))}% | {num(round(e, 2)) if e else '-'} "
            f"| {'✅' if is_kev(v) else '❌'} "
            f"| {'✅' if (v.get('fix') or {}).get('state') == 'fixed' else '❌'} | {reason(v)} |"
        )
    if len(rows) > max_rows:
        lines.append(f"\n_{len(rows) - max_rows} more findings, see the grype JSON in the artifact._")
    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("report_dir", type=Path)
    parser.add_argument("--max-rows", type=int, default=500)
    args = parser.parse_args()

    reports = sorted(args.report_dir.glob("*-grype.json"))
    if not reports:
        print("_No grype report found (image not rebuilt or scan skipped)._")
        return
    for report in reports:
        print(render(report, args.max_rows))


if __name__ == "__main__":
    main()
