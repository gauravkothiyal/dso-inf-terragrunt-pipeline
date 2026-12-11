"""Unit selection, tiering and grouping against a throwaway repo shaped like dso-inf-aws-terragrunt."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "scripts"))
sys.path.insert(0, os.path.join(HERE, "..", "scripts", "lib"))

import yaml  # noqa: E402

import config  # noqa: E402
import detect  # noqa: E402

DEP = 'dependency "{n}" {{\n  config_path = "${{dirname(find_in_parent_folders("environment.hcl"))}}/{p}"\n}}\n'

UNITS = {
    "aws/veritext/us-east-2/stg/partner-best-match/api": DEP.format(n="db", p="partner-best-match/db"),
    "aws/veritext/us-east-2/stg/partner-best-match/db": "",
    "aws/veritext/us-east-2/stg/partner-best-match/worker": "",
    "aws/veritext/us-east-1/prod/price-service/rds": "",
    "aws/veritext/us-east-1/prod/price-service/app": DEP.format(n="rds", p="price-service/rds"),
    "aws/veritext/_global/prod/iam-ci": "",
    "aws/veritext/us-east-1/devops/github-runners": "",
}


def sh(repo, *args):
    subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True)


class DetectTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = self.tmp.name
        sh(self.repo, "init", "-q", "-b", "main")
        sh(self.repo, "config", "user.email", "t@example.com")
        sh(self.repo, "config", "user.name", "t")
        self.write("aws/root.hcl", "# root\n")
        self.write("aws/veritext/common.hcl", "inputs = {}\n")
        for env in ("us-east-2/stg", "us-east-1/prod", "_global/prod", "us-east-1/devops"):
            self.write(f"aws/veritext/{env}/environment.hcl", "inputs = {}\n")
        self.write("aws/veritext/us-east-2/stg/partner-best-match/partner-best-match.hcl", "locals {}\n")
        for u, body in UNITS.items():
            self.write(f"{u}/terragrunt.hcl", 'include "root" {}\n' + body)
        self.write("mise.toml", '[tools]\nterraform = "1.15.8"\n')
        self.commit("base")
        self.base = self.rev()
        with open(os.path.join(HERE, "..", "config", "defaults.yml"), encoding="utf-8") as fh:
            self.cfg = config.merge(yaml.safe_load(fh), {})
        # Fixtures use the "veritext" folder; pin it so tests pass on copies whose defaults list other accounts.
        self.cfg["accounts"].setdefault("veritext", {"id": "885508228202"})

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel, text):
        path = os.path.join(self.repo, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)

    def commit(self, msg):
        sh(self.repo, "add", "-A")
        sh(self.repo, "commit", "-q", "-m", msg)

    def rev(self):
        return subprocess.run(["git", "-C", self.repo, "rev-parse", "HEAD"], check=True,
                              capture_output=True, text=True).stdout.strip()

    def run_detect(self, mode="deploy", action="apply", units="", dependents=True):
        args = SimpleNamespace(repo=self.repo, mode=mode, base=self.base, head=self.rev(), units=units)
        ch = detect.cmd_changes(args, self.cfg)
        path = os.path.join(self.repo, ".changes.json")
        with open(path, "w", encoding="utf-8") as fh:
            json.dump(ch, fh)
        pargs = SimpleNamespace(repo=self.repo, mode=mode, action=action, changes=path, graph="",
                                graph_root="aws", include_dependents=dependents)
        doc = detect.cmd_plan(pargs, self.cfg)
        os.remove(path)
        return ch, doc

    def units_by(self, doc):
        return {u["path"]: u for u in doc["units"]}

    # ── selection ────────────────────────────────────────────────────────────
    def test_two_services_one_change_split_by_tier(self):
        self.write("aws/veritext/us-east-2/stg/partner-best-match/worker/terragrunt.hcl", "# edit\n")
        self.write("aws/veritext/us-east-1/prod/price-service/app/terragrunt.hcl",
                   DEP.format(n="rds", p="price-service/rds") + "# edit\n")
        self.commit("two services")
        _, doc = self.run_detect()
        u = self.units_by(doc)
        self.assertEqual(u["aws/veritext/us-east-2/stg/partner-best-match/worker"]["tier"], "selfserve")
        self.assertEqual(u["aws/veritext/us-east-1/prod/price-service/app"]["tier"], "protected")
        groups = {g["id"] for g in doc["groups"]}
        self.assertEqual(groups, {"veritext-selfserve", "veritext-protected"})

    def test_changing_unit_and_its_dependency_is_rejected(self):
        self.write("aws/veritext/us-east-1/prod/price-service/rds/terragrunt.hcl", "# edit rds\n")
        self.write("aws/veritext/us-east-1/prod/price-service/app/terragrunt.hcl",
                   DEP.format(n="rds", p="price-service/rds") + "# edit app\n")
        self.commit("chain")
        _, doc = self.run_detect()
        self.assertTrue(any("Split into two PRs" in e and "price-service/rds" in e for e in doc["errors"]))
        _, pr = self.run_detect(mode="pr", action="plan")
        self.assertTrue(any("Split into two PRs" in e for e in pr["errors"]))

    def test_destroy_may_include_a_dependency_chain(self):
        self.write("aws/veritext/us-east-1/prod/price-service/app/terragrunt.hcl",
                   DEP.format(n="rds", p="price-service/rds") + "# edit app\n")
        self.commit("app")
        _, doc = self.run_detect(mode="dispatch", action="destroy",
                                 units="aws/veritext/us-east-1/prod/price-service/app aws/veritext/us-east-1/prod/price-service/rds")
        self.assertFalse(any("Split into two PRs" in e for e in doc["errors"]))

    def test_dependent_is_added_in_the_same_run(self):
        self.write("aws/veritext/us-east-2/stg/partner-best-match/db/terragrunt.hcl", "# edit db\n")
        self.commit("db only")
        _, doc = self.run_detect()
        api = self.units_by(doc)["aws/veritext/us-east-2/stg/partner-best-match/api"]
        self.assertIn("dependent", api["reasons"])
        self.assertEqual(doc["errors"], [])
        self.assertIn("aws/veritext/us-east-2/stg/partner-best-match/db", api["depends_on"])
        db = self.units_by(doc)["aws/veritext/us-east-2/stg/partner-best-match/db"]
        self.assertIn(api["path"], db["dependents"])
        group = [g for g in doc["groups"] if api["path"] in g["units"]][0]
        self.assertIn("aws/veritext/us-east-2/stg/partner-best-match/db", group["units"])

    def test_secrets_file_maps_to_its_unit(self):
        self.write("aws/veritext/us-east-2/stg/partner-best-match/worker/secrets.yaml", "x: ENC[...]\n")
        self.commit("secret")
        ch, _ = self.run_detect()
        self.assertEqual(list(ch["direct_units"]), ["aws/veritext/us-east-2/stg/partner-best-match/worker"])

    def test_service_hcl_selects_every_unit_below_it(self):
        self.write("aws/veritext/us-east-2/stg/partner-best-match/partner-best-match.hcl", "locals { v = 2 }\n")
        self.commit("service hcl")
        ch, _ = self.run_detect()
        self.assertEqual(len(ch["direct_units"]), 3)

    def test_environment_hcl_change_is_traced(self):
        self.write("aws/veritext/us-east-1/prod/environment.hcl", "inputs = { x = 1 }\n")
        self.commit("env hcl")
        ch, _ = self.run_detect()
        self.assertEqual(set(ch["direct_units"]), {"aws/veritext/us-east-1/prod/price-service/rds",
                                                   "aws/veritext/us-east-1/prod/price-service/app"})

    def test_root_hcl_escalates_and_hits_limit(self):
        self.write("aws/root.hcl", "# changed\n")
        self.commit("root")
        _, doc = self.run_detect()
        self.assertTrue(doc["platform_change"])
        self.assertTrue(all(u["tier"] == "platform" for u in doc["units"]))

    def test_global_and_devops_tiers(self):
        self.assertEqual(config.tier_for(self.cfg, "aws/veritext/_global/prod/iam-ci"), "protected")
        self.assertEqual(config.tier_for(self.cfg, "aws/veritext/us-east-1/devops/github-runners"), "platform")
        self.assertEqual(config.tier_for(self.cfg, "aws/veritext/us-east-1/sandbox/x"), "protected")

    def test_deleted_and_renamed_units(self):
        os.remove(os.path.join(self.repo, "aws/veritext/us-east-2/stg/partner-best-match/worker/terragrunt.hcl"))
        src = os.path.join(self.repo, "aws/veritext/_global/prod/iam-ci")
        os.rename(src, os.path.join(self.repo, "aws/veritext/_global/prod/iam-ci-renamed"))
        self.commit("delete and move")
        ch, _ = self.run_detect()
        self.assertEqual(ch["deleted_units"], ["aws/veritext/us-east-2/stg/partner-best-match/worker"])
        self.assertEqual(ch["renamed_units"][0]["to"], "aws/veritext/_global/prod/iam-ci-renamed")

    def test_destroy_escalates_selfserve_to_protected(self):
        _, doc = self.run_detect(mode="dispatch", action="destroy",
                                 units="aws/veritext/us-east-2/stg/partner-best-match/worker", dependents=False)
        self.assertEqual(doc["units"][0]["tier"], "protected")

    def test_dispatch_rejects_unknown_path(self):
        ch, _ = self.run_detect(mode="dispatch", units="aws/veritext/us-east-2/stg/nope ../../etc")
        self.assertEqual(len(ch["errors"]), 2)

    def test_managed_paths_leave_the_rest_to_atlantis(self):
        self.cfg["managed_paths"] = ["aws/veritext/us-east-2/stg/partner-best-match/**"]
        self.write("aws/veritext/us-east-2/stg/partner-best-match/worker/terragrunt.hcl", "# edit\n")
        self.write("aws/veritext/us-east-1/prod/price-service/rds/terragrunt.hcl", "# edit\n")
        self.commit("mixed")
        _, doc = self.run_detect()
        self.assertEqual([u["path"] for u in doc["units"]], ["aws/veritext/us-east-2/stg/partner-best-match/worker"])
        self.assertIn("aws/veritext/us-east-1/prod/price-service/rds", doc["unmanaged_units"])

    def test_first_commit_diffs_against_empty_tree(self):
        empty = subprocess.run(["git", "-C", self.repo, "hash-object", "-t", "tree", "/dev/null"], check=True,
                               capture_output=True, text=True).stdout.strip()
        self.base = empty
        _, doc = self.run_detect()
        self.assertEqual(len(doc["units"]), len(UNITS))

    def test_dot_graph_parsing(self):
        dot = 'digraph {\n "us-east-2/stg/a" ;\n "us-east-2/stg/a" -> "us-east-2/stg/b";\n}\n'
        deps = detect.parse_dot(dot, self.repo, "aws/veritext")
        self.assertEqual(deps["aws/veritext/us-east-2/stg/a"], {"aws/veritext/us-east-2/stg/b"})


class ConfigTest(unittest.TestCase):
    def setUp(self):
        with open(os.path.join(HERE, "..", "config", "defaults.yml"), encoding="utf-8") as fh:
            self.defaults = yaml.safe_load(fh)

    def test_consumer_can_raise(self):
        cfg = config.merge(self.defaults, {"policy": {"rules": {"UC001": "enforce"}}, "environment_tiers": {"qa": "protected"}})
        self.assertEqual(cfg["policy"]["rules"]["UC001"], "enforce")
        self.assertEqual(cfg["environment_tiers"]["qa"], "protected")

    def test_consumer_cannot_lower_rule(self):
        with self.assertRaises(config.ConfigError):
            config.merge(self.defaults, {"policy": {"rules": {"IAM001": "audit"}}})

    def test_consumer_cannot_lower_tier(self):
        with self.assertRaises(config.ConfigError):
            config.merge(self.defaults, {"environment_tiers": {"prod": "selfserve"}})

    def test_consumer_cannot_raise_limits(self):
        with self.assertRaises(config.ConfigError):
            config.merge(self.defaults, {"limits": {"max_units_per_run": 5000}})

    def test_consumer_cannot_touch_roles_or_assessment(self):
        for key in ("roles", "assessment", "accounts", "auth", "artifacts"):
            with self.assertRaises(config.ConfigError):
                config.merge(self.defaults, {key: {}})


if __name__ == "__main__":
    unittest.main()
