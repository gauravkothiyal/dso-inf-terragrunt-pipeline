#!/usr/bin/env python3
"""Render a Claude review JSON as the markdown block shown in the run summary and the PR comment."""
import json
import sys

ICON = {"low": "🟢", "medium": "🟡", "high": "🟠", "critical": "🔴"}


def cell(text):
    return str(text).replace("|", "\\|").replace("\n", " ")


def render(r):
    lines = ["### 7. Claude review", "",
             f"{ICON.get(r['risk'], '')} **Risk: {r['risk']}** · recommendation: `{r['recommendation']}`", "",
             r["summary"], ""]
    for title, key in (("Dependency impact", "dependency_impact"), ("Check before approving", "checks_before_apply"),
                       ("Plan vs. stated intent", "intent_mismatch"), ("Policy notes", "policy_commentary")):
        if r.get(key):
            lines += [f"**{title}**", ""] + [f"- {x}" for x in r[key]] + [""]
    if r.get("undeclared_dependencies"):
        lines += ["**Dependencies the graph doesn't know about**", ""] + [f"- {x}" for x in r["undeclared_dependencies"]] + [""]
    if r.get("rerun_after_deploy"):
        lines += ["**Re-plan after this deploy**", ""] + [f"- `{x['unit']}`: {x['why']}" for x in r["rerun_after_deploy"]]
        lines += [""]
    if r.get("units"):
        lines += ["<details><summary>Per unit</summary>", "", "| Unit | Risk | What changes | Concerns |", "|---|---|---|---|"]
        for u in r["units"]:
            concerns = "<br>".join(cell(c) for c in u["concerns"]) or "—"
            lines.append(f"| `{u['unit']}` | {u['risk']} | {cell(u['what_changes'])} | {concerns} |")
        lines += ["", "</details>", ""]
    if r.get("files_read"):
        lines += [f"<details><summary>Files Claude read ({len(r['files_read'])})</summary>", ""]
        lines += [f"- `{f}`" for f in r["files_read"][:100]] + ["", "</details>", ""]
    lines.append(f"_Advisory: Claude Code, read-only, {r.get('turns', '?')} turns. OPA is the enforced check._")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as fh:
        sys.stdout.write(render(json.load(fh)))
