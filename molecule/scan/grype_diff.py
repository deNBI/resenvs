#!/usr/bin/env python3
"""Writes the grype report AFTER with only the matches whose package version was not already affected in BEFORE."""
import json
import sys

SEVERITY = ["Critical", "High", "Medium", "Low", "Negligible", "Unknown"]


def key(match):
    a = match["artifact"]
    return match["vulnerability"]["id"], a["name"], a["version"], a["type"]


def main(before, after, out):
    with open(before) as f:
        known = {key(m) for m in json.load(f).get("matches") or []}
    with open(after) as f:
        report = json.load(f)
    matches = report.get("matches") or []
    new = [m for m in matches if key(m) not in known]
    report["matches"] = new
    with open(out, "w") as f:
        json.dump(report, f)

    sev = lambda m: m["vulnerability"].get("severity", "Unknown")
    for m in sorted(new, key=lambda m: SEVERITY.index(sev(m)) if sev(m) in SEVERITY else len(SEVERITY)):
        a = m["artifact"]
        print(f"{sev(m):<10} {m['vulnerability']['id']:<22} {a['name']} {a['version']} ({a['type']})")
    print(f"{len(new)} new of {len(matches)} vulnerabilities after converge")


if __name__ == "__main__":
    main(*sys.argv[1:4])
