# tg-pipeline image

Every pipeline job runs in this image: terraform, terragrunt, sops, opa and the AWS CLI at pinned versions,
plus Claude Code with a managed policy the reviewed repository can't loosen.

| Tool | Version | How it's verified |
|---|---|---|
| terraform | 1.15.8 | HashiCorp SHA256SUMS |
| terragrunt | 1.1.2 | release SHA256SUMS |
| sops | 3.13.3 | release checksums.txt |
| opa | 1.4.2 | release .sha256 |
| aws cli | 2.36.25 | copied from AWS's official `public.ecr.aws/aws-cli/aws-cli` image |
| Claude Code | 2.1.332 (npm `stable` on 2026-12-11) | npm registry |

Bump a version by changing its `ARG`, then merge; `image.yml` builds `tg-pipeline:<git tag>` and the
release that references it.

## Claude Code lockdown

`managed-settings.json` is the highest-precedence settings file, so a `.claude/settings.json` or CLAUDE.md in
the reviewed repository can't change it. `allowManagedPermissionRulesOnly` makes it ignore permission rules
from anywhere else, including the command line.
- **Tools.** Bash, Edit, Write, web, subagents and MCP are all denied. In `dontAsk` mode, anything not explicitly
  allowed is refused.
- **Reads.** At run time, `scripts/review/claude-review.sh` adds a managed drop-in that allows reads in only two
  places: the workspace and the review folder. The deny list still wins over that allow. It blocks plan files
  and plan JSON (decrypted SOPS values), state, `.terraform/`, `secrets*.yaml`, `.git/`, `/proc` (process
  environment, including AWS credentials), `/etc` and home directories.
- **Repo config.** The review runs with `--bare`, so the repository's hooks, `.mcp.json`, skills and CLAUDE.md
  are never loaded.

The image is platform-owned: it is built from this repository, not from the consumer's.
