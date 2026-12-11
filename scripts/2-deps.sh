#!/usr/bin/env bash
# Step 2: Claude decides which other units this change must plan. It can add units, never drop a changed one.
# If Claude is unavailable, every unit that depends on a changed one (from the graph) is planned instead.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
HERE="${PIPELINE_ROOT}/scripts/claude"
D="${REVIEW}/deps"
mkdir -p "${D}"
cp "${OUT}/changed-files.txt" "${OUT}/changed-units.txt" "${D}/"
cp "${OUT}/changed-units.txt" "${OUT}/plan-units.txt"

if [ ! -s "${OUT}/changed-units.txt" ]; then
  echo "No unit changed; nothing to check." | tee "${OUT}/2-deps.md"
  exit 0
fi

git diff "$(cat "${OUT}/base")" HEAD -- aws > "${OUT}/diff.full"
head -c 200000 "${OUT}/diff.full" > "${D}/diff.patch"

# One graph per account folder, node paths rewritten to start at the repo root.
: > "${D}/graph.dot"
for acct in $(cut -d/ -f2 "${OUT}/changed-units.txt" | sort -u); do
  terragrunt dag graph --working-dir "${GITHUB_WORKSPACE}/aws/${acct}" 2> "${OUT}/graph.err" \
    | sed -E "s#\"([^\"/][^\"]*)\"#\"aws/${acct}/\1\"#g" >> "${D}/graph.dot" \
    || { warn "terragrunt dag graph failed for aws/${acct}"; tail -5 "${OUT}/graph.err"; }
done

if bash "${HERE}/run.sh" "${HERE}/deps.md" "${HERE}/deps-schema.json" \
     "Which units must this change plan? REVIEW is ${REVIEW}. Start with REVIEW/deps/changed-units.txt and REVIEW/deps/graph.dot." \
     "${D}/deps.json"; then
  # Only real units are accepted; anything else Claude names is reported and ignored.
  jq -r '.plan[].unit' "${D}/deps.json" | while read -r u; do
    if grep -qxF "${u}" "${OUT}/all-units.txt"; then echo "${u}" >> "${OUT}/plan-units.txt"; else warn "Claude named ${u}, which is not a unit; ignored"; fi
  done
  VERDICT="$(jq -r .verdict "${D}/deps.json")"
  {
    echo "### 2. Claude dependency check"
    echo ""
    jq -r .summary "${D}/deps.json"
    echo ""
    jq -r '.plan[] | "- adds `\(.unit)`: \(.why)"' "${D}/deps.json"
    echo ""
  } > "${OUT}/2-deps.md"
else
  warn "Claude dependency check unavailable; planning every unit the graph says depends on a changed one"
  python3 - "${D}/graph.dot" "${OUT}/changed-units.txt" >> "${OUT}/plan-units.txt" <<'EOF'
import re, sys
edges = re.findall(r'"([^"]+)"\s*->\s*"([^"]+)"', open(sys.argv[1]).read())
todo = set(open(sys.argv[2]).read().split())
seen = set(todo)
while todo:
    nxt = {a for a, b in edges if b in todo and a not in seen}
    seen |= nxt
    todo = nxt
print("\n".join(sorted(seen)))
EOF
  VERDICT=ok
  printf '### 2. Claude dependency check\n\n_Unavailable; planned the changed units and everything the graph says depends on them._\n\n' > "${OUT}/2-deps.md"
fi

sort -u -o "${OUT}/plan-units.txt" "${OUT}/plan-units.txt"
{ echo "**Units to plan:**"; echo ""; sed 's/.*/- `&`/' "${OUT}/plan-units.txt"; echo ""; } >> "${OUT}/2-deps.md"
summary < "${OUT}/2-deps.md"
cat "${OUT}/2-deps.md"

[ "${VERDICT}" = "split" ] && die "Claude: this change can't be planned in one run. Split it into two PRs (see the summary above)."
exit 0
