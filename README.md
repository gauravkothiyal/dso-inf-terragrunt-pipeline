# dso-inf-terragrunt-pipeline

The shared GitHub Actions pipeline for Terragrunt repositories laid out as
`aws/<account>/<region|_global>/<env>/[<service>/]<unit>`. Developers own planning and deploying their
dev/qa/stg units. The platform team owns the rules: what is allowed, who approves what, and the audit
trail. Those rules live here, not in the consumer repositories.

It is adapted from the sgmctech aiops shared pipeline: thin callers, SHA/tag-pinned shared code, plans
that are sealed and checked before deploy, scanners as separate concerns, evidence to S3. The differences
come from Terragrunt and GitHub Enterprise:

| sgmc aiops | here |
|---|---|
| One terraform component per run, picked from a dropdown | Units found from the git diff, plus their dependents, grouped by tier |
| Pipeline generates backend and provider | `root.hcl` keeps owning the backend; the pipeline never rewrites it |
| Second dispatch with `plan_run_id` as the approval | One run: plan, then a GitHub Environment approval, then deploy |
| Plans as GitHub artifacts | Plans in KMS-encrypted S3; they hold decrypted SOPS values |
| cosign signature on the plan | sha256 of the sealed bundle passed through job outputs, checked before deploy |
| conftest with a flat deny/warn | OPA with rule ids, per-tier enforcement levels, dated exceptions |
| Toolchain images (devops-base/tools/apply) | One platform image: pinned toolchain plus locked-down Claude Code |
| — | Claude Code reviews every plan group (read-only agent), shown to the approver |

## What a run does

```
         ┌─ fmt ───────┐                 ┌─ opa ─────┐
changes ─┼─ secrets ───┼─ resolve ─ plan ┼─ checkov ─┼─ review ─ gate ─ deploy ─ finalize
         └─ preflight ─┘                 └───────────┘
```

1. **changes** fixes the base and head commits every later job works from (PR base, the deploy marker, or the
   push range) and lists the units changed directly:
   - A file inside a unit folder (`terragrunt.hcl`, `secrets.yaml`, policy `*.json`) maps to that unit.
   - `environment.hcl`, `region.hcl`, `common.hcl` and service files like `partner-best-match.hcl` map to
     every unit below them. Atlantis can't trace these files today.
   - Platform files (`root.hcl`, `.github/**`, `mise.toml`) escalate the whole run to the platform tier.
2. **Checks**, in parallel, on file contents only (nothing is parsed yet):
   - **fmt**: changed `.hcl` files pass `terragrunt hcl fmt --check`, changed `.tf` files `terraform fmt -check`.
   - **secrets**: gitleaks over the new commits (SOPS ciphertext is allowlisted).
   - **preflight**: OPA on the changed files. This stops `run_cmd`, hooks, local module sources, plaintext
     `secrets.yaml`, renamed units and deleted units with live state.
3. **resolve** runs only after all three pass, because `terragrunt dag graph` evaluates HCL. It adds the units
   that depend on the changed ones, sets each unit's tier, and groups units by account × tier. Dependencies:
   - **A unit and something it depends on both edited in one change:** refused, with "split into two PRs,
     dependency first". One plan can't see outputs that haven't been deployed yet. Destroys are exempt.
   - **Dependents that weren't edited** are planned in the same run against current outputs, and terragrunt
     applies them in dependency order. If the dependency's plan changes outputs, the report says to re-run
     the dependents with a dispatch after it deploys.
   - **The Claude review does the judgment calls.** The graph decides which units run. Claude checks which
     dependents actually use the changed outputs, looks for coupling the graph can't see (lookups by name or
     tag, hardcoded ARNs, SSM parameters), and lists the exact units to re-plan, with the dispatch command.
4. **plan**: one matrix leg per account × tier group. Each leg:
   - runs `terragrunt run --all --queue-strict-include ... -- plan`
   - writes a redacted digest per unit and renders its config (module source, dependency mocks, tags)
   - hands each unit's plan JSON to the next jobs through KMS-encrypted S3 (`work/`, expires in 7 days)
   - seals plans and provider locks into an S3 bundle, and outputs the bundle's sha256
5. **opa**, **checkov** and **review**, per group:
   - **opa** runs the platform policy bundle against each unit's plan. Any deny fails it, and the deploy.
   - **checkov** runs its `terraform_plan` checks. Findings are warnings until `checkov.enforce: true`.
   - **review** waits for both, runs headless read-only Claude Code over the redacted digest, config, OPA and
     checkov results, then writes the report to the summary and the PR. It runs even when opa failed, so the
     denials reach the PR. Only `assessment.block_on` makes it fail.
6. **gate** drops groups with no changes, so nobody is asked to approve a no-op.
7. **deploy** waits on the tier's GitHub Environment. After approval it:
   - downloads the bundle and checks its digest, its commit, its age and every plan file's hash
   - restores the provider locks
   - deploys the saved plans
   - records the approvers in the evidence
8. **finalize** records the run and advances the deploy marker: the last commit that fully deployed, so a
   failed or cancelled run is picked up again by the next push.

PRs and `plan` dispatches stop after review and never deploy.

## Tiers and who approves

| Tier | Paths | GitHub Environment | Reviewers |
|---|---|---|---|
| selfserve | `*/dev`, `*/qa`, `*/stg` | `tg-selfserve` | none: the merged PR's CODEOWNERS approval is the gate |
| protected | `*/prod`, `*/nonprod`, `_global/**`, unknown envs | `tg-protected` | @Veritext/DevOps, prevent self-review |
| platform | `*/devops`, any run touching platform files | `tg-platform` | @Veritext/DevOps, prevent self-review |

A destroy is always at least protected. An env folder the config doesn't know is protected (fail closed).

## Enforcement layers

Developers can edit anything in their repository, so nothing that enforces lives there:

1. **AWS trust.** Roles trust only `job_workflow_ref` = this workflow at a `v1.*` tag, in a specific
   repository and GitHub Environment ([docs/aws-iam](docs/aws-iam/README.md)). Edit the caller, add a job,
   call an old release: no credentials.
2. **Environments.** Deploy jobs can't start without the tier's approval, and the deploy role only trusts
   tokens from that environment.
3. **OPA.** `policies/platform`: 40+ rules with tests. Levels come from `config/defaults.yml` (off / audit /
   enforce, globally and per tier). Exceptions live only in `policies/exceptions/exceptions.json` here; each
   needs a reason, an approver, a ticket and an expiry, and stops applying after its expiry date.
4. **Config merge.** A consumer's `.github/terragrunt-pipeline.yml` can only tighten: raise a rule, raise a
   tier, lower a limit, narrow `managed_paths`. Unknown keys fail the run.
5. **Consumer policies.** Consumers may add Rego under `package platform.custom.<name>`. Those rules can add
   findings but can't redefine rules, exceptions or the decision. They default to audit.
6. **Evidence.** Every plan and deploy writes a record to S3: actor, approvers, commit, AWS identity,
   toolchain, digests, policy results and assessment.

### Residual risk to know about

A PR plan runs the PR's HCL with the read role, and that role can decrypt SOPS. Preflight blocks the
obvious ways to run code (`run_cmd`, hooks, local sources). A module can still run code at plan time through
`data "external"`. Atlantis has the same exposure today. Keep module sources restricted
(UC002) and the modules repo DevOps-reviewed.

## Claude review

Each plan group is reviewed by **Claude Code running headless inside the platform image**
(`images/tg-pipeline`, `scripts/review/`). It's an agent, not a single API call: it starts from the redacted plan
digests and OPA results, then reads the repository itself. That means each unit's `terragrunt.hcl`, the units on
both sides of every `dependency`, `environment.hcl`/`region.hcl`, and the module code terragrunt downloaded. With
that it can tell the approver, for example, "this replace is forced by `hash_key`, and `api` reads `table_arn`
from this unit".

It returns structured JSON (`--json-schema`) containing:
- a risk level and a recommendation
- per-unit concerns
- dependency impact
- what to check before approving
- mismatches between the plan and the commit messages
- every file it read

The approver sees this at the top of the run summary and in the PR comment.

How it's contained:
- **Read-only.** `--tools Read,Grep,Glob`; Bash, Edit, Write, web, subagents and MCP are denied by managed
  settings baked into the image. `allowManagedPermissionRulesOnly` means nothing in the reviewed repo or on the
  command line can loosen that.
- **Two readable trees.** At run time a managed drop-in allows reads in the workspace and the review folder
  only. Plan files, plan JSON, state, `.terraform/`, `secrets*.yaml`, `.git/`, `/proc` (which holds the AWS
  credentials in the environment), `/etc` and home directories stay denied. Raw plan JSON is also deleted
  before the agent starts.
- **The repo can't steer it.** `--bare` skips the repo's CLAUDE.md, hooks, `.mcp.json` and skills. The system
  prompt treats everything it reads as untrusted developer text.
- **Only where it earns its cost.** It always runs for protected and platform groups. For selfserve groups it
  runs only when the plan has a delete or replace, sensitive resource types (IAM, security groups, KMS, data
  stores, DNS, load balancers…), policy findings, changed outputs or 25+ changes. Routine selfserve changes skip
  it. Results are cached by a hash of exactly what the agent sees, so the merge run reuses the PR's review when
  the plan is unchanged.
- **Bounded.** At most 25 turns, a $2 estimated budget and a 10-minute timeout per review. These are ceilings;
  typical reviews use far less.
- **Model per tier, no secret.** Claude Sonnet 5.5 for dev/qa/stg, Claude Opus 5.5 for prod and platform (`assessment.models`), on Bedrock with the job's plan role.
- **Advisory.** OPA is the gate. `assessment.block_on: critical|high` can fail the plan job and so add
  friction, but the review can never remove a policy denial.
- **Failures never block.** An outage, timeout, budget stop or refusal shows "unavailable" and the run
  continues on OPA alone.

## Onboarding a repository

1. **Pipeline repo**: internal visibility; Settings → Actions → Access: allow repositories in the org; a
   ruleset protecting `v*` tags; CODEOWNERS `* @Veritext/DevOps`.
2. **Image**: create the `tg-pipeline` ECR repo and the `tg-image`
   environment, then tag `v1.0.0`. `image.yml` builds and pushes `tg-pipeline:v1.0.0`. Runner nodes need ECR pull,
   and the `docker-runner` scale set has to allow `container:` jobs.
3. **AWS**: the OIDC provider, the `sub` customization and the five roles ([docs/aws-iam](docs/aws-iam/README.md));
   the pipeline bucket and KMS key; model access for Claude in Amazon Bedrock.
4. **Consumer repo**:
   - copy `consumer/.github/workflows/terragrunt.yml` and `consumer/.github/terragrunt-pipeline.yml`
   - merge `CODEOWNERS.additions`
   - create the environments:
     - `tg-pr`
     - `tg-plan` (deploy branch `main`)
     - `tg-selfserve` (deploy branch `main`)
     - `tg-protected` and `tg-platform` (DevOps reviewers, prevent self-review, deploy branch `main`, no admin bypass)
   - add a branch ruleset on `main`: PR required, CODEOWNERS review, and these checks required:
     `terragrunt / fmt`, `terragrunt / secrets`, `terragrunt / preflight`, `terragrunt / resolve`, `terragrunt / opa`
5. **Pin actions**: replace `actions/checkout@v4` with the commit SHA available on your GHES instance.
6. **Caller workflow**: copy `consumer/.github/workflows/terragrunt.yml` (PR, push to `main`, and a
   `workflow_dispatch` for platform-team runs by unit).
7. **Seed the deploy marker** before the first merge, so the pipeline doesn't treat the whole repo as new
   (with no marker it plans every managed unit, and `max_units_per_run` stops the run):
   ```bash
   git rev-parse origin/main | aws s3 cp - s3://<artifacts-bucket>/markers/<owner>-<repo>/main.sha \
     --sse aws:kms --sse-kms-key-id alias/tg-pipeline
   ```
   `actions/checkout@v4` stays on GHES 3.12 (its runners ship Node 20); the github.com sandbox pins v7.0.1.

## Migrating from Atlantis

`managed_paths` in the consumer config is the switch. For each folder you move:
- add it to `managed_paths`
- add `locals { atlantis_skip = true }` to its units, in the same PR

Start with `us-east-2/stg/partner-best-match` (17 units), then `us-east-1/stg/veritext-ai` (207). Units
outside `managed_paths` are reported as "left to Atlantis" and never planned here. Watch for dependencies
across the boundary: a change in an Atlantis-managed unit does not re-plan pipeline-managed dependents.

## Splitting into more repositories later

Nothing here is specific to `dso-inf-aws-terragrunt`. A new project repository needs four things:
- the same 30-line caller
- its own `.github/terragrunt-pipeline.yml`
- the OIDC `sub` customization
- one more `sub` pattern in each role's trust policy

Accounts and their roles are listed once in `config/defaults.yml`.

## Releasing

1. Change code, policies or config in a PR. `self-test.yml` runs:
   - `opa fmt`, `opa check --strict` and `opa test`
   - a check that every rule id has a test
   - the Python tests and shell syntax checks
2. Bump every `@vX.Y.Z` in `.github/workflows/terragrunt.yml` to the new tag in the same PR (self-test
   rejects mixed refs), merge, then tag.
3. Consumers move by bumping their caller's ref. AWS trust accepts any `v1.*`, so a breaking change is `v2`.

## Status of the environment checks (2026-12-11)

Verified in the repo: the state layout and keys, the `--out-dir`/`--json-out-dir` layout
(`<dir>/<path relative to --working-dir>/tfplan.{tfplan,json}`), `dag graph` (relative paths, edges point
unit → dependency, ~60s), the `render` keys, and the lock file written into each unit folder. GHES is 3.12.1;
the OIDC-sub and environments APIs work.

Still open:
- whether AWS can reach `https://github.veritextcorp.com/_services/token/.well-known/openid-configuration`
  (if not: `auth.use_runner_role` plus per-tier runner groups)
- whether "prevent self-review" is available on GHES 3.12
- the run approvals endpoint
- container jobs on the ARC runners: the `docker-runner` scale set must allow `container:` (dind or kubernetes
  mode) and pull from ECR
- Claude Opus 5.5 model access in Bedrock for 885508228202
- the module-read credential (`module_auth.secret_id`)
- the 26 `secrets.yaml` files with no SOPS metadata (see below)

Known data issues the policies account for:
- **Branch refs.** 14 partner-best-match units pin module branches (UC001 audits them in stg and would deny in
  prod).
- **Unit tags.** JiraTask/Service are missing on ~440/~584 units, so UC004 is audit only and case-insensitive.
- **Plaintext-looking secrets.** 26 `secrets.yaml` files have no SOPS metadata. PF005 denies any of them the
  moment one is touched in a PR. Check whether they are plaintext and rotate if so.
