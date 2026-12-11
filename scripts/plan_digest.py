#!/usr/bin/env python3
"""Turn `terraform show -json` into a digest safe to show humans and Claude: no secret values.

Plans here carry SOPS-decrypted inputs, so values are dropped unless all of these hold:
not marked sensitive, attribute name not secret-like, short scalar, and not high-entropy.
"""
import argparse
import json
import math
import re
import sys

SECRET_NAME = re.compile(r"(pass(word)?|secret|token|key|credential|private|cert|auth|session|"
                         r"connection_string|dsn|user_data|policy_document)", re.I)
KEEP_LISTS = re.compile(r"^(cidr_blocks|ipv6_cidr_blocks|security_groups|subnet_ids|"
                        r"availability_zones|actions|ports)$")
MAX_VALUE_LEN = 120


def entropy(s):
    if not s:
        return 0.0
    counts = {c: s.count(c) for c in set(s)}
    return -sum(n / len(s) * math.log2(n / len(s)) for n in counts.values())


def looks_secret(value):
    if not isinstance(value, str):
        return False
    if re.search(r"(AKIA|ASIA)[A-Z0-9]{16}|-----BEGIN|ghp_|xox[bp]-|eyJ[A-Za-z0-9_-]{10,}\.", value):
        return True
    return len(value) >= 20 and " " not in value and entropy(value) > 4.0


def is_sensitive(mark, key):
    if mark is True:
        return True
    if isinstance(mark, dict):
        return bool(mark.get(key))
    return False


def safe_value(key, value, sens_before, sens_after):
    if is_sensitive(sens_before, key) or is_sensitive(sens_after, key) or SECRET_NAME.search(key):
        return "<redacted>"
    if isinstance(value, (bool, int, float)) or value is None:
        return value
    if isinstance(value, str):
        if len(value) > MAX_VALUE_LEN or looks_secret(value):
            return "<redacted>"
        return value
    if isinstance(value, list) and KEEP_LISTS.match(key) and all(isinstance(v, (str, int)) for v in value):
        return value[:20]
    # Security group rules matter most to a reviewer and carry no secrets once reduced to these fields.
    if key in ("ingress", "egress") and isinstance(value, list) and all(isinstance(v, dict) for v in value):
        keep = ("from_port", "to_port", "protocol", "cidr_blocks", "ipv6_cidr_blocks", "security_groups")
        return [{k: r.get(k) for k in keep if k in r} for r in value[:20]]
    return "<complex>"


def changed_attributes(change):
    before = change.get("before") or {}
    after = change.get("after") or {}
    unknown = change.get("after_unknown") or {}
    sens_b = change.get("before_sensitive") or {}
    sens_a = change.get("after_sensitive") or {}
    out = []
    if not isinstance(before, dict) or not isinstance(after, dict):
        return out
    for key in sorted(set(before) | set(after) | set(unknown)):
        if key in ("tags_all",):
            continue
        b, a = before.get(key), after.get(key)
        if unknown.get(key) is True:
            out.append({"attr": key, "before": safe_value(key, b, sens_b, sens_a), "after": "(known after apply)"})
        elif b != a:
            out.append({"attr": key, "before": safe_value(key, b, sens_b, sens_a),
                        "after": safe_value(key, a, sens_b, sens_a)})
    return out[:40]


def action_label(actions):
    if actions == ["create", "delete"] or actions == ["delete", "create"]:
        return "replace"
    return "+".join(actions)


def digest(plan, unit=None):
    changes, counts = [], {"create": 0, "update": 0, "delete": 0, "replace": 0, "read": 0}
    for rc in plan.get("resource_changes") or []:
        actions = rc.get("change", {}).get("actions", ["no-op"])
        if actions == ["no-op"]:
            continue
        label = action_label(actions)
        counts[label] = counts.get(label, 0) + 1
        entry = {
            "address": rc.get("address"), "type": rc.get("type"), "action": label,
            "mode": rc.get("mode", "managed"),
        }
        if rc.get("action_reason"):
            entry["reason"] = rc["action_reason"]
        rp = rc.get("change", {}).get("replace_paths")
        if rp:
            entry["replace_paths"] = rp
        if label in ("update", "replace"):
            entry["attributes"] = changed_attributes(rc.get("change", {}))
        changes.append(entry)
    drift = [{"address": d.get("address"), "type": d.get("type"),
              "action": action_label(d.get("change", {}).get("actions", []))}
             for d in plan.get("resource_drift") or []]
    outputs = sorted(k for k, v in (plan.get("output_changes") or {}).items()
                     if v.get("actions") != ["no-op"])
    return {
        "unit": unit,
        "terraform_version": plan.get("terraform_version"),
        "no_changes": not changes,
        "counts": counts,
        "changes": changes,
        "drift": drift[:50],
        "changed_outputs": outputs,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("plan_json")
    ap.add_argument("--unit", default=None)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    with open(args.plan_json, encoding="utf-8") as fh:
        plan = json.load(fh)
    doc = digest(plan, args.unit)
    blob = json.dumps(doc, indent=2)
    if '"before_sensitive"' in blob or '"after_sensitive"' in blob:
        print("::error::digest still carries sensitivity maps; refusing to write it", file=sys.stderr)
        return 1
    with open(args.out, "w", encoding="utf-8") as fh:
        fh.write(blob)
    return 0


if __name__ == "__main__":
    sys.exit(main())
