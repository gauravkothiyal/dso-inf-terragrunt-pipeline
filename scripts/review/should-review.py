#!/usr/bin/env python3
"""Decide whether a plan group is worth a Claude review, and compute the cache key for its result.

Prints JSON: {"review": bool, "reason": str, "cache_key": sha256}. Routine selfserve changes (additive,
no sensitive types, no policy findings) skip the agent; everything with real blast radius gets it.
The cache key covers exactly what the agent is shown, so the merge run reuses the PR's review when the plan
on main is the same plan.
"""
import argparse
import glob
import hashlib
import json
import os
import sys


def load(path, default):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, json.JSONDecodeError):
        return default


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("review_dir")
    ap.add_argument("--config", required=True)
    args = ap.parse_args()
    cfg = load(args.config, {})["assessment"]
    trig = cfg.get("triggers", {})
    group = load(os.path.join(args.review_dir, "group.json"), {})
    policy = load(os.path.join(args.review_dir, "policy.json"), {"deny": [], "warn": []})
    digests = [load(p, {}) for p in sorted(glob.glob(os.path.join(args.review_dir, "units", "**", "digest.json"), recursive=True))]

    h = hashlib.sha256()
    models = cfg.get("models", {}).get(cfg.get("provider", "bedrock"), {})
    h.update(models.get(group.get("tier"), models.get("protected", "")).encode())
    for name in ("system.md", "schema.json"):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), name), "rb") as fh:
            h.update(fh.read())
    for d in digests:
        h.update(json.dumps({k: d.get(k) for k in ("unit", "changes", "drift", "changed_outputs")}, sort_keys=True).encode())
    h.update(json.dumps({k: sorted(json.dumps(f, sort_keys=True) for f in policy.get(k, [])) for k in ("deny", "warn")},
                        sort_keys=True).encode())
    key = h.hexdigest()

    def out(review, reason):
        print(json.dumps({"review": review, "reason": reason, "cache_key": key}))
        return 0

    if group.get("tier") in trig.get("always_tiers", []):
        return out(True, f"{group.get('tier')} tier")
    changes = [c for d in digests for c in d.get("changes", [])]
    destructive = [c for c in changes if c.get("action") in ("delete", "replace")]
    if destructive:
        return out(True, f"{len(destructive)} delete/replace")
    prefixes = tuple(trig.get("sensitive_type_prefixes", []))
    sensitive = sorted({c.get("type", "") for c in changes if c.get("type", "").startswith(prefixes)})
    if sensitive:
        return out(True, "sensitive types: " + ", ".join(sensitive[:5]))
    findings = [f for f in policy.get("deny", []) + policy.get("warn", []) if f.get("severity") not in ("info", "low")]
    if findings:
        return out(True, f"{len(findings)} policy finding(s)")
    if any(d.get("changed_outputs") for d in digests):
        return out(True, "outputs consumed by dependents change")
    if len(changes) >= trig.get("min_changes", 25):
        return out(True, f"{len(changes)} resource changes")
    return out(False, f"routine: {len(changes)} additive/in-place change(s), no sensitive types or findings")


if __name__ == "__main__":
    sys.exit(main())
