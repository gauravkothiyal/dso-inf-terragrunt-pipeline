# Preflight (file content) and rendered unit-config rules.
package platform.rules_test

import rego.v1

change(files) := {"kind": "change", "change": {"files": files, "deleted_units": [], "renamed_units": [], "platform_files": []}, "context": {"destroy": false}}

hcl(path, content) := {"status": "M", "path": path, "content": content}

test_pf001_run_cmd if fires(change([hcl("aws/a/terragrunt.hcl", `locals { x = run_cmd("curl", "evil") }`)]), "PF001")

test_pf002_hook if fires(change([hcl("aws/a/terragrunt.hcl", "terraform {\n  before_hook \"x\" {\n    commands = [\"plan\"]\n  }\n}")]), "PF002")

test_pf003_local_source if fires(change([hcl("aws/a/terragrunt.hcl", "terraform {\n  source = \"D:/projects/modules//AWS/acm\"\n}")]), "PF003")

test_pf003_quiet_git_source if quiet(change([hcl("aws/a/terragrunt.hcl", "terraform {\n  source = \"git@github.veritextcorp.com:Veritext/dso-inf-terraform-modules.git//AWS/acm?ref=v2026.10.19\"\n}")]), "PF003")

test_pf005_plaintext_secrets if fires(change([{"status": "A", "path": "aws/a/secrets.yaml", "content": "db_password: hunter2\n"}]), "PF005")

test_pf005_quiet_sops if quiet(change([{"status": "M", "path": "aws/a/secrets.yaml", "content": "db_password: ENC[AES256_GCM,data:abc]\nsops:\n    kms: []\n    mac: ENC[AES256_GCM,data:xyz]\n"}]), "PF005")

test_pf006_rename if fires({"kind": "change", "change": {"files": [], "renamed_units": [{"from": "aws/a/old", "to": "aws/a/new"}]}}, "PF006")

test_pf007_delete_with_state if fires({"kind": "change", "change": {"files": [], "deleted_units": [{"unit": "aws/a/x", "state_key": "k", "state_has_resources": true}]}, "context": {"destroy": false}}, "PF007")

test_pf007_quiet_empty_state if quiet({"kind": "change", "change": {"files": [], "deleted_units": [{"unit": "aws/a/x", "state_key": "k", "state_has_resources": false}]}}, "PF007")

test_pf008_mock_apply if fires(change([hcl("aws/a/terragrunt.hcl", `mock_outputs_allowed_terraform_commands = ["plan", "apply"]`)]), "PF008")

test_pf008_quiet_plan_only if quiet(change([hcl("aws/a/terragrunt.hcl", `mock_outputs_allowed_terraform_commands = ["init", "validate", "plan", "show"]`)]), "PF008")

test_pf010_literal_password if fires(change([hcl("aws/a/terragrunt.hcl", "inputs = {\n  db_password = \"SuperSecret123\"\n}")]), "PF010")

test_pf010_quiet_reference if quiet(change([hcl("aws/a/terragrunt.hcl", "inputs = {\n  db_password = local.secrets.db_password\n}")]), "PF010")

unit_cfg(tier, config) := {"unit": object.union(unit(tier), {"config": config})}

test_uc001_main_ref if fires(unit_cfg("protected", {"source": "git@github.veritextcorp.com:Veritext/dso-inf-terraform-modules.git//AWS/rds?ref=main"}), "UC001")

test_uc001_quiet_tag if quiet(unit_cfg("protected", {"source": "git@github.veritextcorp.com:Veritext/dso-inf-terraform-modules.git//AWS/rds?ref=v2026.08.12.4"}), "UC001")

test_uc002_foreign_source if fires(unit_cfg("selfserve", {"source": "git::https://github.com/random/module.git?ref=v1.0.0"}), "UC002")

test_uc003_rendered_mock_apply if fires(unit_cfg("selfserve", {"dependencies": [{"name": "vpc", "mock_allowed": ["plan", "apply"]}]}), "UC003")

test_uc004_missing_unit_tag if fires(unit_cfg("selfserve", {"tags": {"JiraTask": "DEV-1"}}), "UC004")
