#!/usr/bin/env bash
# Step 1: the files this change touches under aws/, mapped to the units they belong to.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"

# PR: from where the branch left main. Push: the commits this push added (HEAD~1 if GitHub gives no usable base).
if [ "${GITHUB_EVENT_NAME}" = "pull_request" ]; then
  BASE="$(git merge-base "${BASE_SHA:?}" HEAD)"
elif [[ -n "${BASE_SHA:-}" && ! "${BASE_SHA}" =~ ^0+$ ]] && git cat-file -e "${BASE_SHA}^{commit}" 2>/dev/null; then
  BASE="${BASE_SHA}"
else
  BASE="$(git rev-parse HEAD~1)"
fi
echo "${BASE}" > "${OUT}/base"
git log --format='%h %an: %s%n%b' "${BASE}..HEAD" > "${OUT}/commits.full"
head -c 20000 "${OUT}/commits.full" > "${REVIEW}/commits.txt"
git diff --name-status "${BASE}" HEAD -- aws > "${OUT}/changed-files.txt"
all_units > "${OUT}/all-units.txt"

python3 - "${OUT}" <<'EOF'
import os, sys
out = sys.argv[1]
units = set(open(f"{out}/all-units.txt").read().split())
changed, deleted = set(), set()
for line in open(f"{out}/changed-files.txt"):
    parts = line.rstrip("\n").split("\t")
    for path in parts[1:]:                       # renames list old and new path
        d = os.path.dirname(path)
        while d and d not in units and d != "aws":
            d = os.path.dirname(d)
        if d in units:
            changed.add(d)
        elif os.path.basename(path) == "terragrunt.hcl":
            deleted.add(os.path.dirname(path))   # the unit folder is gone
        elif path.endswith((".hcl", ".yaml", ".yml", ".json")):
            # A shared file (root.hcl, common.hcl, region.hcl, environment.hcl): every unit below it reads it.
            folder = os.path.dirname(path)
            changed.update(u for u in units if u.startswith(folder + "/"))
open(f"{out}/changed-units.txt", "w").write("".join(u + "\n" for u in sorted(changed)))
open(f"{out}/deleted-units.txt", "w").write("".join(u + "\n" for u in sorted(deleted)))
EOF

for u in $(cat "${OUT}/deleted-units.txt"); do
  warn "${u} was deleted. This pipeline does not destroy; remove its resources by hand first."
done
{
  echo "### 1. What changed"
  echo ""
  echo "Base \`${BASE:0:7}\` → head \`$(git rev-parse --short HEAD)\`"
  echo ""
  if [ -s "${OUT}/changed-units.txt" ]; then sed 's/.*/- `&`/' "${OUT}/changed-units.txt"; else echo "No unit changed."; fi
  echo ""
} | tee "${OUT}/1-changed.md" | summary
cat "${OUT}/1-changed.md"
