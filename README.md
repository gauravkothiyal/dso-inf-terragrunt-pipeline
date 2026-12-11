# Terragrunt pipeline

A reusable GitHub Actions workflow for a Terragrunt repo with units under `aws/<account>/<region>/<env>/...`.

## What a run does

A PR shows two checks. Neither is required to merge.

| Check | Steps |
|---|---|
| **plan** | What changed (git diff → units) → secret scan (gitleaks, trufflehog) → Claude dependency check → `terragrunt plan` → OPA → checkov |
| **claude review** | Claude reads the plan, the OPA results and the code, then posts one PR comment with every step's report |

A merge to main runs both again, then apply.yml (a separate workflow, so PRs never show it). It waits for approval in the GitHub Environment `tg-protected`, then runs the exact plans the plan job saved.

- **Claude dependency check:** Claude reads the diff and `terragrunt dag graph`, then adds the units that must be planned with the change:
  - dependents that use changed outputs;
  - coupling the graph can't see, such as hardcoded ARNs or lookups by name.

  It can add units but never drop a changed one. It stops the run when a single plan can't be right, for example when a unit and its dependency both change outputs. If Claude is unavailable, every graph dependent is planned instead.
- **Secret scan:** gitleaks and trufflehog scan this change's commits. Any finding turns the plan check red. Findings are recorded without the secret value.
- **OPA:** the `policies/platform` rules run on each plan. A deny turns the plan check red, and on main it also blocks the deploy. The review still runs.
- **checkov:** runs on each plan, report only. Findings go in the PR comment and to Claude.
- **Claude review:** advisory. It covers risk, what changes, dependency effects and the units to plan again afterwards.
- **Storage:** nothing is stored outside Terraform state. Plans pass to the deploy job as a 1-day run artifact.
- **Safety:** Claude runs read-only, with only Read, Grep and Glob (see `images/tg-pipeline/managed-settings.json`). It sees redacted digests, never raw plans.

## Files

```
.github/workflows/terragrunt.yml   plan + claude review (PR and main)
.github/workflows/apply.yml        approval + deploy (main only)
.github/actions/setup              PIPELINE_ROOT + AWS credentials from GitHub OIDC
scripts/1-changed.sh … 8-apply.sh  one script per step
scripts/claude/                    prompts, output schemas, the claude runner, the markdown renderer
policies/                          OPA rules; config/policy-data.json holds their settings
images/tg-pipeline                 the container image every job runs in (built by image.yml)
callers/                           the two workflows to put in the infra repo (PR, main)
```

## AWS

The jobs assume three IAM roles, each trusting its own GitHub Environment:

| Role | Used by | GitHub Environment |
|---|---|---|
| `tg-pipeline-pr` | plan and review jobs on a PR | `tg-pr` |
| `tg-pipeline-plan` | plan and review jobs on main | `tg-plan` |
| `tg-pipeline-protected` | apply.yml only | `tg-protected` |

The Claude API key is read from the Secrets Manager secret `tg-pipeline/anthropic-api-key`.
