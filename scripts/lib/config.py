#!/usr/bin/env python3
"""Merge platform defaults with a consumer's .github/terragrunt-pipeline.yml; consumers can only tighten."""
import argparse
import copy
import fnmatch
import json
import sys

import yaml

LEVELS = {"off": 0, "audit": 1, "enforce": 2}

# The only consumer keys accepted; anything else fails the run instead of being silently ignored.
CONSUMER_KEYS = {"project", "policy", "environment_tiers", "path_tiers", "limits",
                 "required_tags", "required_unit_tags", "custom_policy_dir", "managed_paths"}
LOWER_ONLY_LIMITS = {"max_units_per_run", "max_waves", "max_groups_per_wave",
                     "max_plan_age_hours", "max_deletes_per_unit"}


class ConfigError(Exception):
    pass


def _raise_level(current, wanted, where):
    if wanted not in LEVELS:
        raise ConfigError(f"{where}: unknown level {wanted!r} (off|audit|enforce)")
    if LEVELS[wanted] < LEVELS.get(current, 1):
        raise ConfigError(f"{where}: cannot lower {current!r} to {wanted!r}; exceptions go in the platform repo")
    return wanted


def merge(defaults, consumer):
    cfg = copy.deepcopy(defaults)
    consumer = consumer or {}
    unknown = set(consumer) - CONSUMER_KEYS
    if unknown:
        raise ConfigError(f"unsupported consumer keys: {sorted(unknown)}")

    cfg["project"] = consumer.get("project", "")
    ranks = {name: t["rank"] for name, t in cfg["tiers"].items()}

    for env, tier in (consumer.get("environment_tiers") or {}).items():
        if tier not in ranks:
            raise ConfigError(f"environment_tiers.{env}: unknown tier {tier!r}")
        current = cfg["environment_tiers"].get(env, "protected")
        if ranks[tier] < ranks[current]:
            raise ConfigError(f"environment_tiers.{env}: cannot lower {current!r} to {tier!r}")
        cfg["environment_tiers"][env] = tier

    for entry in consumer.get("path_tiers") or []:
        if entry.get("tier") not in ranks or not entry.get("glob"):
            raise ConfigError(f"path_tiers entry invalid: {entry!r}")
        # Additive only: a path_tier can raise a tier because strictest match wins.
        cfg["path_tiers"].append({"glob": entry["glob"], "tier": entry["tier"]})

    for key, value in (consumer.get("limits") or {}).items():
        if key not in LOWER_ONLY_LIMITS:
            raise ConfigError(f"limits.{key}: not overridable")
        if not isinstance(value, int) or value > cfg["limits"][key]:
            raise ConfigError(f"limits.{key}: may only be lowered (platform value {cfg['limits'][key]})")
        cfg["limits"][key] = value

    for key in ("required_tags", "required_unit_tags"):
        extra = consumer.get(key) or []
        cfg[key] = sorted(set(cfg[key]) | set(extra))

    pol = consumer.get("policy") or {}
    if set(pol) - {"rules", "by_tier"}:
        raise ConfigError(f"policy: unsupported keys {sorted(set(pol) - {'rules', 'by_tier'})}")
    for rule, level in (pol.get("rules") or {}).items():
        current = cfg["policy"]["rules"].get(rule, cfg["policy"]["default"])
        cfg["policy"]["rules"][rule] = _raise_level(current, level, f"policy.rules.{rule}")
    for tier, rules in (pol.get("by_tier") or {}).items():
        if tier not in ranks:
            raise ConfigError(f"policy.by_tier.{tier}: unknown tier")
        target = cfg["policy"]["by_tier"].setdefault(tier, {})
        for rule, level in rules.items():
            current = target.get(rule, cfg["policy"]["rules"].get(rule, cfg["policy"]["default"]))
            target[rule] = _raise_level(current, level, f"policy.by_tier.{tier}.{rule}")

    cfg["custom_policy_dir"] = consumer.get("custom_policy_dir", "")
    # Migration scope: units outside these globs are left to the old tool (Atlantis) and never planned here.
    paths = consumer.get("managed_paths")
    if paths is not None:
        if not isinstance(paths, list) or not all(isinstance(p, str) and p.startswith("aws/") for p in paths):
            raise ConfigError("managed_paths must be a list of globs under aws/")
        cfg["managed_paths"] = paths
    return cfg


def tier_for(cfg, unit_path):
    """Strictest of the environment tier and any matching path_tiers; unknown env is protected."""
    parts = unit_path.split("/")
    env = parts[3] if len(parts) > 3 else ""
    ranks = {name: t["rank"] for name, t in cfg["tiers"].items()}
    tier = cfg["environment_tiers"].get(env, "protected")
    for entry in cfg["path_tiers"]:
        if fnmatch.fnmatch(unit_path + "/", entry["glob"]) or fnmatch.fnmatch(unit_path, entry["glob"]):
            if ranks[entry["tier"]] > ranks[tier]:
                tier = entry["tier"]
    return tier


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--defaults", required=True)
    ap.add_argument("--consumer", default="")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    with open(args.defaults, encoding="utf-8") as fh:
        defaults = yaml.safe_load(fh)
    consumer = {}
    if args.consumer:
        try:
            with open(args.consumer, encoding="utf-8") as fh:
                consumer = yaml.safe_load(fh) or {}
        except FileNotFoundError:
            consumer = {}
    try:
        cfg = merge(defaults, consumer)
    except ConfigError as exc:
        print(f"::error::pipeline config: {exc}", file=sys.stderr)
        return 1
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(cfg, fh, indent=2, sort_keys=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
