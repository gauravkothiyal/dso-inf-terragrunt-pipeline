#!/usr/bin/env python3
"""Work out which terragrunt units a change touches, their tier, and the waves they must apply in.

Two subcommands, because the policy preflight has to run between them:
  changes  git diff -> changed files, directly touched units, deletions/renames, file contents to scan
  plan     changes + dependency graph -> dependents, tiers, waves, GitHub matrices
Nothing here runs terragrunt: `plan` is fed a DOT graph produced by `terragrunt dag graph`.
"""
import argparse
import fnmatch
import json
import os
import re
import subprocess
import sys
from collections import defaultdict

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
from config import tier_for  # noqa: E402

SCAN_SUFFIXES = (".hcl", ".tf", ".yaml", ".yml", ".json", ".tfvars")
MAX_SCAN_BYTES = 256 * 1024


# ── git ───────────────────────────────────────────────────────────────────────

def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True,
                          capture_output=True, text=True).stdout


def diff_name_status(repo, base, head):
    """[(status, path, old_path)] with rename detection, so a moved unit is seen as a move."""
    try:
        out = git(repo, "diff", "--name-status", "-M", "--no-color", f"{base}...{head}")
    except subprocess.CalledProcessError:
        # No merge base (e.g. base is the empty tree on a repo's first commit): plain two-point diff.
        out = git(repo, "diff", "--name-status", "-M", "--no-color", base, head)
    rows = []
    for line in out.splitlines():
        cols = line.split("\t")
        status = cols[0][0]
        if status == "R":
            rows.append(("R", cols[2], cols[1]))
        else:
            rows.append((status, cols[1], None))
    return rows


def show_file(repo, rev, path):
    try:
        return subprocess.run(["git", "-C", repo, "show", f"{rev}:{path}"], check=True,
                              capture_output=True).stdout
    except subprocess.CalledProcessError:
        return None


# ── unit discovery ───────────────────────────────────────────────────────────

def all_units(repo, root="aws"):
    units = set()
    base = os.path.join(repo, root)
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = [d for d in dirnames if not d.startswith(".terragrunt-cache") and d != ".terraform"]
        if "terragrunt.hcl" in filenames:
            units.add(os.path.relpath(dirpath, repo).replace(os.sep, "/"))
    return units


def owning_unit(path, units):
    """Nearest ancestor folder that is a unit, so secrets.yaml and policy *.json map to their unit."""
    d = os.path.dirname(path)
    while d and d != ".":
        if d in units:
            return d
        d = os.path.dirname(d)
    return None


def units_below(folder, units):
    prefix = folder.rstrip("/") + "/"
    return {u for u in units if u.startswith(prefix)}


def matches_any(path, globs):
    return any(fnmatch.fnmatch(path, g) for g in globs)


# ── changes ──────────────────────────────────────────────────────────────────

def cmd_changes(args, cfg):
    repo = args.repo
    head_units = all_units(repo)
    files, direct, shared, platform = [], defaultdict(set), [], []
    deleted, renamed = [], []

    if args.mode == "dispatch":
        pattern = re.compile(cfg["unit_path_pattern"])
        errors = []
        for raw in re.split(r"[\s,]+", args.units.strip()):
            u = raw.strip().strip("/")
            if not u:
                continue
            if not pattern.match(u):
                errors.append(f"{u}: does not match the unit path pattern")
            elif u not in head_units:
                errors.append(f"{u}: no terragrunt.hcl at this path")
            else:
                direct[u].add("requested")
        return _changes_doc(args, files, direct, shared, platform, deleted, renamed, errors)

    for status, path, old in diff_name_status(repo, args.base, args.head):
        entry = {"status": status, "path": path}
        if old:
            entry["old_path"] = old
        content = None
        if status != "D" and path.endswith(SCAN_SUFFIXES):
            blob = show_file(repo, args.head, path)
            if blob is not None and len(blob) <= MAX_SCAN_BYTES:
                content = blob.decode("utf-8", errors="replace")
        if content is not None:
            entry["content"] = content
        files.append(entry)

        if matches_any(path, cfg["platform_files"]):
            platform.append(path)
            if path == "aws/root.hcl":
                for u in head_units:
                    direct[u].add("root.hcl")
            continue

        base = os.path.basename(path)
        if base == "terragrunt.hcl" and status == "D":
            deleted.append(os.path.dirname(path))
            continue
        if base == "terragrunt.hcl" and status == "R":
            renamed.append({"from": os.path.dirname(old), "to": os.path.dirname(path)})
            direct[os.path.dirname(path)].add("renamed")
            continue

        unit = owning_unit(path, head_units) if base != "terragrunt.hcl" else os.path.dirname(path)
        if unit and unit in head_units:
            direct[unit].add("changed")
            continue

        if path.startswith("aws/") and matches_any(base, cfg["shared_config_globs"]) and status != "D":
            readers = units_below(os.path.dirname(path), head_units)
            shared.append({"path": path, "units": len(readers)})
            for u in readers:
                direct[u].add(f"reads {base}")

    return _changes_doc(args, files, direct, shared, platform, deleted, renamed, [])


def _changes_doc(args, files, direct, shared, platform, deleted, renamed, errors):
    return {
        "mode": args.mode,
        "base": args.base,
        "head": args.head,
        "files": files,
        "direct_units": {u: sorted(r) for u, r in sorted(direct.items())},
        "shared_files": shared,
        "platform_files": platform,
        "deleted_units": sorted(deleted),
        "renamed_units": renamed,
        "errors": errors,
    }


# ── dependency graph ─────────────────────────────────────────────────────────

EDGE = re.compile(r'^\s*"([^"]+)"\s*->\s*"([^"]+)"')


def parse_dot(text, repo, graph_root):
    """`terragrunt dag graph` emits "unit" -> "dependency"; normalise both ends to repo-relative paths."""
    deps = defaultdict(set)
    for line in text.splitlines():
        m = EDGE.match(line)
        if not m:
            continue
        a, b = (_norm(p, repo, graph_root) for p in m.groups())
        if a and b and a != b:
            deps[a].add(b)
    return deps


def _norm(p, repo, graph_root):
    p = p.replace("\\", "/")
    if not os.path.isabs(p):
        p = os.path.normpath(os.path.join(repo, graph_root, p))
    rel = os.path.relpath(p, repo).replace(os.sep, "/")
    return None if rel.startswith("..") else rel


STD_DEP = re.compile(
    r'config_path\s*=\s*"\$\{dirname\(find_in_parent_folders\("([^"]+)"\)\)\}/([^"]+)"')
REL_DEP = re.compile(r'config_path\s*=\s*"(\.\.?/[^"$]+)"')


def fallback_graph(repo, units):
    """Regex reading of the standard dependency patterns, used only when `terragrunt dag graph` failed."""
    deps = defaultdict(set)
    for u in units:
        try:
            with open(os.path.join(repo, u, "terragrunt.hcl"), encoding="utf-8") as fh:
                text = fh.read()
        except OSError:
            continue
        for anchor, rest in STD_DEP.findall(text):
            d = u
            while d and not os.path.exists(os.path.join(repo, d, anchor)):
                d = os.path.dirname(d)
            if d:
                deps[u].add(os.path.normpath(os.path.join(d, rest)).replace(os.sep, "/"))
        for rel in REL_DEP.findall(text):
            deps[u].add(os.path.normpath(os.path.join(u, rel)).replace(os.sep, "/"))
    return deps


def reverse(deps):
    rev = defaultdict(set)
    for a, bs in deps.items():
        for b in bs:
            rev[b].add(a)
    return rev


def closure(start, edges):
    seen, stack = set(), list(start)
    while stack:
        n = stack.pop()
        for m in edges.get(n, ()):
            if m not in seen:
                seen.add(m)
                stack.append(m)
    return seen


def assign_waves(selected, deps):
    """wave(u) = 1 + max wave of any selected unit it (transitively) depends on; 0 if none."""
    ancestors = {u: closure([u], deps) & selected for u in selected}
    wave, remaining = {}, set(selected)
    level = 0
    while remaining:
        ready = {u for u in remaining if all(a in wave for a in ancestors[u] - {u})}
        if not ready:
            raise ValueError(f"dependency cycle among: {sorted(remaining)}")
        for u in ready:
            wave[u] = level
        remaining -= ready
        level += 1
    # Compress so a unit only waits on the deepest selected ancestor, not on unrelated levels.
    for u in sorted(selected, key=lambda x: len(ancestors[x])):
        anc = ancestors[u] - {u}
        wave[u] = 1 + max((wave[a] for a in anc), default=-1)
    return wave


# ── plan ─────────────────────────────────────────────────────────────────────

def cmd_plan(args, cfg):
    with open(args.changes, encoding="utf-8") as fh:
        ch = json.load(fh)
    repo = args.repo
    units = all_units(repo)
    errors = list(ch.get("errors", []))
    warnings = []

    if args.graph and os.path.exists(args.graph) and os.path.getsize(args.graph) > 0:
        with open(args.graph, encoding="utf-8") as fh:
            deps = parse_dot(fh.read(), repo, args.graph_root)
    else:
        warnings.append("terragrunt dag graph unavailable; dependents found by regex only")
        deps = fallback_graph(repo, units)

    reasons = {u: set(r) for u, r in ch["direct_units"].items()}
    if args.include_dependents:
        for d in closure(list(reasons), reverse(deps)):
            if d in units:
                reasons.setdefault(d, set()).add("dependent")

    managed = cfg.get("managed_paths") or ["aws/**"]
    unmanaged = sorted(u for u in reasons if not any(fnmatch.fnmatch(u, g) or fnmatch.fnmatch(u + "/", g) for g in managed))
    for u in unmanaged:
        del reasons[u]
    if unmanaged:
        warnings.append(f"{len(unmanaged)} affected unit(s) are outside managed_paths and left to Atlantis: "
                        + ", ".join(unmanaged[:10]) + (" ..." if len(unmanaged) > 10 else ""))

    selected = set(reasons)
    limit = cfg["limits"]["max_units_per_run"]
    if len(selected) > limit:
        errors.append(f"{len(selected)} units selected, limit is {limit}. Split the change, "
                      "or have the platform team run it by dispatch in batches.")

    platform_change = bool(ch.get("platform_files"))
    destroy = args.action == "destroy"

    try:
        # PRs and plan-only runs never deploy, so later waves could not be planned after their dependencies: preview in one wave.
        staged = args.mode != "pr" and args.action != "plan"
        wave = assign_waves(selected, deps) if staged else {u: 0 for u in selected}
    except ValueError as exc:
        errors.append(str(exc))
        wave = {u: 0 for u in selected}

    ranks = {n: t["rank"] for n, t in cfg["tiers"].items()}
    unit_docs = []
    for u in sorted(selected):
        parts = u.split("/")
        tier = tier_for(cfg, u)
        if platform_change and ranks[tier] < ranks["platform"]:
            tier = "platform"
        if destroy and ranks[tier] < ranks["protected"]:
            tier = "protected"
        account = parts[1]
        if account not in cfg["accounts"]:
            errors.append(f"{u}: account folder {account!r} is not registered in the platform config")
        unit_docs.append({
            "path": u, "account": account, "region": parts[2], "environment": parts[3],
            "module": "/".join(parts[4:]), "tier": tier, "wave": wave[u],
            "reasons": sorted(reasons[u]),
        })

    max_waves = cfg["limits"]["max_waves"]
    if unit_docs and max(d["wave"] for d in unit_docs) >= max_waves:
        errors.append(f"change needs {max(d['wave'] for d in unit_docs) + 1} waves, the pipeline runs "
                      f"{max_waves}. Split the dependency chain across PRs.")

    groups = defaultdict(list)
    for d in unit_docs:
        groups[(d["wave"], d["account"], d["tier"])].append(d["path"])

    waves = {str(w): [] for w in range(max_waves)}
    for (w, account, tier), paths in sorted(groups.items()):
        if w >= max_waves or account not in cfg["accounts"]:
            continue
        acct_id = cfg["accounts"][account]["id"]
        role_vars = {"account_id": acct_id, "tier": tier}
        waves[str(w)].append({
            "id": f"w{w}-{account}-{tier}",
            "idx": len(waves[str(w)]),
            "wave": w, "account": account, "account_id": acct_id, "tier": tier,
            "github_environment": cfg["tiers"][tier]["github_environment"],
            "plan_role": cfg["roles"]["pr" if args.mode == "pr" else "plan"].format(**role_vars),
            "apply_role": cfg["roles"]["apply"].format(**role_vars),
            "units": sorted(paths),
        })
    per_wave = cfg["limits"]["max_groups_per_wave"]
    for w, gs in waves.items():
        if len(gs) > per_wave:
            errors.append(f"wave {w} has {len(gs)} account/tier groups, limit is {per_wave}")

    return {
        "mode": args.mode, "action": args.action, "base": ch.get("base"), "head": ch.get("head"),
        "platform_change": platform_change, "units": unit_docs, "waves": waves,
        "deleted_units": ch.get("deleted_units", []), "renamed_units": ch.get("renamed_units", []),
        "shared_files": ch.get("shared_files", []), "unmanaged_units": unmanaged,
        "errors": errors, "warnings": warnings,
    }


def write_outputs(doc, path):
    """GitHub step outputs: one matrix per wave plus has_wN flags."""
    lines = []
    for w, groups in doc["waves"].items():
        lines.append(f"wave{w}={json.dumps({'include': groups}, separators=(',', ':'))}")
        lines.append(f"has_w{w}={'true' if groups else 'false'}")
    lines.append(f"unit_count={len(doc['units'])}")
    lines.append(f"ok={'false' if doc['errors'] else 'true'}")
    with open(path, "a", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("changes")
    c.add_argument("--mode", choices=["pr", "deploy", "dispatch"], required=True)
    c.add_argument("--base", default="")
    c.add_argument("--head", default="HEAD")
    c.add_argument("--units", default="")
    p = sub.add_parser("plan")
    p.add_argument("--mode", choices=["pr", "deploy", "dispatch"], required=True)
    p.add_argument("--action", default="apply", choices=["plan", "apply", "destroy"])
    p.add_argument("--changes", required=True)
    p.add_argument("--graph", default="")
    p.add_argument("--graph-root", default=".")
    p.add_argument("--include-dependents", action="store_true")
    p.add_argument("--github-output", default="")
    for s in (c, p):
        s.add_argument("--repo", default=".")
        s.add_argument("--config", required=True)
        s.add_argument("--out", required=True)
    args = ap.parse_args()
    args.repo = os.path.abspath(args.repo)
    with open(args.config, encoding="utf-8") as fh:
        cfg = json.load(fh)

    doc = cmd_changes(args, cfg) if args.cmd == "changes" else cmd_plan(args, cfg)
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2)
    if args.cmd == "plan" and args.github_output:
        write_outputs(doc, args.github_output)
    for e in doc.get("errors", []):
        print(f"::error::{e}")
    for w in doc.get("warnings", []):
        print(f"::warning::{w}")
    return 1 if doc.get("errors") else 0


if __name__ == "__main__":
    sys.exit(main())
