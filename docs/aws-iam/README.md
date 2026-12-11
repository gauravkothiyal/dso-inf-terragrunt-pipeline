# AWS roles for the pipeline

Four roles per account, one per GitHub Environment. Each role trusts only one thing: a job from the
platform workflow at a release tag, running in the right repository and environment. A caller cannot
reach these roles by editing its own workflow, and a job that skipped the approval gate cannot get
deploy credentials.

| Role | GitHub Environment | Used by | Can do |
|---|---|---|---|
| `tg-pipeline-pr` | `tg-pr` | PR changes, preflight, resolve, plan, opa, checkov, review, finalize | Read AWS, decrypt SOPS, read state, write `evidence/`, `work/`, `reviews/` |
| `tg-pipeline-plan` | `tg-plan` (deploy branch `main` only) | The same jobs on main/dispatch | As `pr`, plus write `plans/` and `markers/` |
| `tg-pipeline-selfserve` | `tg-selfserve` | deploy of dev/qa/stg groups | Change resources; write state only under `aws/*/dev/`, `aws/*/qa/`, `aws/*/stg/` |
| `tg-pipeline-protected` | `tg-protected` | deploy of prod/nonprod/_global groups | Change resources; write any state key |
| `tg-pipeline-platform` | `tg-platform` | deploy of devops and platform-file runs | Same as protected; separate so its use is visible |

All environments live in one account (885508228202), so IAM can't fence `stg` resources off from `prod`
ones. What IAM *can* fence is the state bucket: the selfserve role cannot write a prod state key, so a
selfserve job pointed at a prod folder fails at the state write. The rest of the separation comes from
the Environment gates, CODEOWNERS and branch protection.

## 1. OIDC provider for GitHub Enterprise Server

The issuer is `https://github.veritextcorp.com/_services/token`. AWS must be able to reach
`/.well-known/openid-configuration` and the JWKS under it over the internet. If it cannot, set
`auth.use_runner_role: true` in `config/defaults.yml` and isolate with runner groups instead (see the main README).

```bash
aws iam create-open-id-connect-provider \
  --url https://github.veritextcorp.com/_services/token \
  --client-id-list sts.amazonaws.com
```

## 2. Put `job_workflow_ref` into the token's `sub`

By default `sub` only names the repo and environment. Add the workflow ref so the trust policy can pin the
platform workflow and its release. On the consumer repository (and every future project repo):

```bash
gh api --hostname github.veritextcorp.com -X PUT \
  repos/Veritext/dso-inf-aws-terragrunt/actions/oidc/customization/sub \
  -f use_default=false \
  -F 'include_claim_keys[]=repo' -F 'include_claim_keys[]=context' -F 'include_claim_keys[]=job_workflow_ref'
```

The `sub` for a deploy job then looks like:

```
repo:Veritext/dso-inf-aws-terragrunt:environment:tg-protected:job_workflow_ref:Veritext/dso-inf-terragrunt-pipeline/.github/workflows/terragrunt.yml@refs/tags/v1.0.0
```

## 3. Trust policies

`trust-deploy.json` (the protected role shown; change the environment name per role):

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Federated": "arn:aws:iam::885508228202:oidc-provider/github.veritextcorp.com/_services/token"},
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {"github.veritextcorp.com/_services/token:aud": "sts.amazonaws.com"},
      "StringLike": {
        "github.veritextcorp.com/_services/token:sub": [
          "repo:Veritext/dso-inf-aws-terragrunt:environment:tg-protected:job_workflow_ref:Veritext/dso-inf-terragrunt-pipeline/.github/workflows/terragrunt.yml@refs/tags/v1.*"
        ]
      }
    }
  }]
}
```

- `@refs/tags/v1.*` accepts any v1 release. Protect `v*` tags in the pipeline repo with a ruleset so a tag
  can't be moved or created outside a reviewed release.
- To onboard another project repository later, add one more `sub` pattern per repo. The workflow, policies
  and roles stay the same.
- Set `MaxSessionDuration` to 7200 or more on the three deploy roles (deploy jobs ask for 2h).

## 4. Permissions

**State bucket, selfserve role** (the other deploy roles get `aws/*`):

```json
{
  "Effect": "Allow",
  "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
  "Resource": [
    "arn:aws:s3:::veritext-aws-terraform-tfstate/aws/*/dev/*",
    "arn:aws:s3:::veritext-aws-terraform-tfstate/aws/*/qa/*",
    "arn:aws:s3:::veritext-aws-terraform-tfstate/aws/*/stg/*"
  ]
},
{
  "Effect": "Allow",
  "Action": "s3:GetObject",
  "Resource": "arn:aws:s3:::veritext-aws-terraform-tfstate/aws/*"
},
{
  "Effect": "Deny",
  "Action": ["s3:PutObject", "s3:DeleteObject"],
  "Resource": "arn:aws:s3:::veritext-aws-terraform-tfstate/aws/global/*"
}
```

The Deny matters: `_global/stg` units store state under `aws/global/stg/...`, which `aws/*/stg/*` would
otherwise match, and those units are protected tier.

The read on every key stays because dependencies are read from state (`TG_DEPENDENCY_FETCH_OUTPUT_FROM_STATE`).
`DeleteObject` covers the S3 lockfile (`use_lockfile = true`).

**Pipeline bucket** (`veritext-tg-pipeline`, SSE-KMS with `alias/tg-pipeline`, versioning on, Object Lock in
compliance mode on `evidence/` if audit needs immutability, lifecycle: `plans/` and `work/` 7 days):

| Prefix | pr | plan | selfserve / protected / platform |
|---|---|---|---|
| `plans/` | — | Put | Get |
| `evidence/` | Put | Put | Put |
| `markers/` | — | Get, Put | — |
| `reviews/` (Claude review cache) | Get, Put | Get, Put | — |
| `work/` (plan JSON for the opa/checkov jobs, review input) | Get, Put | Get, Put | — |

`work/` is separate from `plans/` on purpose: PR runs write there, and deploy roles can't read it, so nothing a
PR writes can reach a deploy.

Every role also needs `kms:GenerateDataKey` and `kms:Decrypt` on `alias/tg-pipeline`'s key, because each upload
and download goes through SSE-KMS.

**SOPS, every role including `pr`**: 357 units call `sops_decrypt_file`, and terragrunt evaluates it just to
parse a config, so detect (`dag graph`), plan and render all decrypt. The current runner role
(`devops-github-runners-eks-role-us-east-1-eks-role`) is denied this, which is why OIDC roles are needed at all.

```json
{
  "Effect": "Allow",
  "Action": "kms:Decrypt",
  "Resource": [
    "arn:aws:kms:us-east-1:885508228202:key/34913dda-12ec-4ad6-9a38-d3a9c321d502",
    "arn:aws:kms:us-east-2:885508228202:key/b154bcbe-2a5e-4e1b-9700-186f36397769"
  ]
}
```

**Claude review** (pr and plan roles): Claude Code in the platform image calls the Bedrock Invoke API with
`us.anthropic.claude-sonnet-5-5` for dev/qa/stg groups and `us.anthropic.claude-opus-5-5` for prod and platform
groups (both inference profiles). The policy Claude Code documents:

```json
{
  "Effect": "Allow",
  "Action": ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream",
             "bedrock:ListInferenceProfiles", "bedrock:GetInferenceProfile"],
  "Resource": ["arn:aws:bedrock:*:*:inference-profile/*", "arn:aws:bedrock:*:*:application-inference-profile/*",
               "arn:aws:bedrock:*::foundation-model/*"]
},
{
  "Effect": "Allow",
  "Action": ["aws-marketplace:ViewSubscriptions", "aws-marketplace:Subscribe"],
  "Resource": "*",
  "Condition": {"StringEquals": {"aws:CalledViaLast": "bedrock.amazonaws.com"}}
}
```

Model access for both Sonnet 5.5 and Opus 5.5 has to be granted in every region of the `us` inference-profile group.

Model access for Claude Opus 5.5 is not open to every account by default: confirm it is enabled in
885508228202 before the first run, or the assessment shows "unavailable" (the run itself is unaffected).

**Read**: `ReadOnlyAccess` (or the scoped read policy the Atlantis role uses today) on pr and plan.
Plans run with `-lock=false`, so neither read role needs write access to the state bucket.

**Deploy**: start from `devops-atlantis-apply-policy` (on `devops-atlantis-eks-role-us-east-1-eks-role`):
`*:*` with Denies on changing its own role and policies, stopping CloudTrail, and changing the state buckets.
- protected and platform: copy it as is, keep every Deny, and extend the self-protection Deny to all
  `tg-pipeline-*` roles and the OIDC provider.
- selfserve: the same, plus Deny on IAM users, access keys, OIDC/SAML providers and anything tagged as
  devops-owned, and the state-key scoping above.
- State access: copy `devops-atlantis-tfstate-policy` and scope it per tier as above.

**Claude API key (only if `assessment.provider: anthropic`)**: `secretsmanager:GetSecretValue` on
`tg-pipeline/anthropic-api-key` for the pr and plan roles. Store it with:

```bash
aws secretsmanager create-secret --name tg-pipeline/anthropic-api-key --region us-east-1 \
  --secret-string file://<(printf '%s' "$ANTHROPIC_API_KEY")
```

**Module repos**: `secretsmanager:GetSecretValue` on the `module_auth.secret_id` secret, for every role.

**Image**: runner nodes pull `885508228202.dkr.ecr.us-east-1.amazonaws.com/tg-pipeline` (ECR pull on the node
role, or `container.credentials`). A separate `tg-pipeline-image` role, trusted only for the pipeline repo's
`tg-image` environment on `refs/tags/v*`, pushes it.

## Second account: vtxt-main-non-production (760560299177)

One unit (`us-east-2/devops/ecr`) lives there with its own state bucket, and it has no `iam_role`: it uses
whatever credentials the job has. It is platform tier (`devops`), so it needs:
- the same OIDC provider in 760560299177
- `tg-pipeline-plan`, `tg-pipeline-pr` and `tg-pipeline-platform` there, with read/write on
  `vtxt-main-non-production-aws-terraform-tfstate`
- `kms:Decrypt` on the two SOPS keys in 885508228202 (a cross-account key grant), if that unit reads secrets

If you'd rather not, remove `vtxt-main-non-production` from `accounts` in `config/defaults.yml`: changes
there then fail detection, and the unit stays with Atlantis.
