# Repository-level checks on changed file contents, evaluated before terragrunt parses anything.
package platform.rules

import rego.v1

import data.platform.lib.mk

change := object.get(input, "change", {})

changed_files := object.get(change, "files", [])

hcl_files contains f if {
	some f in changed_files
	endswith(f.path, ".hcl")
	is_string(object.get(f, "content", null))
}

# PF001: run_cmd executes on every parse, including on PR plans holding read credentials.
finding contains mk.at("PF001", "high", f.path, "", sprintf(
	"%s uses run_cmd(). It runs arbitrary commands with the pipeline's credentials on every parse. Move the logic into a module or a data source.",
	[f.path],
)) if {
	some f in hcl_files
	regex.match(`run_cmd\s*\(`, f.content)
}

# PF002: hooks run arbitrary commands around terraform.
finding contains mk.at("PF002", "high", f.path, "", sprintf(
	"%s declares a terragrunt hook. Hooks run arbitrary commands with deploy credentials; the platform pipeline does not allow them.",
	[f.path],
)) if {
	some f in hcl_files
	regex.match(`(before_hook|after_hook|error_hook)\s*"`, f.content)
}

# PF003: a local source cannot run in CI and bypasses module review.
finding contains mk.at("PF003", "high", f.path, "", sprintf(
	"%s points terraform.source at a local path. Use the git source of dso-inf-terraform-modules with a ref.",
	[f.path],
)) if {
	some f in hcl_files
	regex.match(`(?m)^\s*source\s*=\s*"(\.{1,2}/|/|[A-Za-z]:[/\\])`, f.content)
}

# PF005: a secrets file must be SOPS ciphertext.
finding contains mk.at("PF005", "critical", f.path, "", sprintf(
	"%s is not SOPS-encrypted (no sops metadata block with a MAC). Encrypt it with sops before committing, and rotate anything it exposed.",
	[f.path],
)) if {
	some f in changed_files
	regex.match(`(^|/)secrets[^/]*\.ya?ml$`, f.path)
	is_string(object.get(f, "content", null))
	not sops_encrypted(f.content)
}

sops_encrypted(content) if {
	regex.match(`(?m)^sops:\s*$`, content)
	regex.match(`(?m)^\s+mac:\s*ENC\[`, content)
}

# JSON-format SOPS file.
sops_encrypted(content) if {
	regex.match(`"sops"\s*:\s*\{`, content)
	regex.match(`"mac"\s*:\s*"ENC\[`, content)
}

# PF006: the state key is derived from the folder path, so a move orphans the old state.
finding contains mk.at("PF006", "high", r.to, "", sprintf(
	"unit moved from %s to %s. Its state key moves with it, so the next run would create everything again. Move the state first and add a platform exception for this move.",
	[r.from, r.to],
)) if {
	some r in object.get(change, "renamed_units", [])
}

# PF007: deleting the folder does not delete the resources.
finding contains mk.at("PF007", "high", d.unit, "", sprintf(
	"%s was deleted but its state (%s) still holds resources. Run the destroy dispatch for this unit first, then delete the folder.",
	[d.unit, d.state_key],
)) if {
	some d in object.get(change, "deleted_units", [])
	d.state_has_resources == true
	not object.get(object.get(input, "context", {}), "destroy", false)
}

# PF008: mocks during the deploy step would ship placeholder values.
finding contains mk.at("PF008", "high", f.path, "", sprintf(
	"%s allows mock outputs for apply. Restrict mock_outputs_allowed_terraform_commands to init/validate/plan/show.",
	[f.path],
)) if {
	some f in hcl_files
	regex.match(`mock_outputs_allowed_terraform_commands\s*=\s*\[[^\]]*"apply"`, f.content)
}

# PF009: informational; the run is escalated to the platform tier.
finding contains mk.at("PF009", "info", p, "", sprintf(
	"%s is a platform file; every unit in this run needs platform-tier approval.",
	[p],
)) if {
	some p in object.get(change, "platform_files", [])
}

# PF010: a literal that looks like a credential in HCL rather than in secrets.yaml.
finding contains mk.at("PF010", "high", f.path, "", sprintf(
	"%s assigns a literal value to a secret-like attribute. Put it in the unit's SOPS secrets.yaml.",
	[f.path],
)) if {
	some f in hcl_files
	regex.match(`(?mi)^\s*[a-z_]*(password|secret|token|api_key|private_key)[a-z_]*\s*=\s*"[^"$]{8,}"`, f.content)
}
