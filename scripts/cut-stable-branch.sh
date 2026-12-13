#!/bin/bash
# cut-stable-branch.sh - Lazily create a stable/X.Y maintenance branch from the
# latest shipped vX.Y.* stable tag (or an explicit tag/ref) when a hotfix is
# needed after master has moved on to the next minor/major beta cycle.
#
# Usage:
#   ./scripts/cut-stable-branch.sh <X.Y> [from_ref] [--dry-run]
#
# Examples:
#   ./scripts/cut-stable-branch.sh 2.4
#   ./scripts/cut-stable-branch.sh 2.4 v2.4.0 --dry-run

set -euo pipefail

LINE=""
FROM_REF=""
DRY_RUN="false"
REMOTE="${REMOTE:-origin}"

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN="true" ;;
    -h|--help)
      echo "Usage: $0 <X.Y> [from_ref] [--dry-run]" >&2
      exit 0
      ;;
    *)
      if [ -z "$LINE" ]; then
        LINE="$arg"
      elif [ -z "$FROM_REF" ]; then
        FROM_REF="$arg"
      else
        echo "::error::Unexpected argument: $arg" >&2
        exit 1
      fi
      ;;
  esac
done

if ! [[ "$LINE" =~ ^[0-9]+\.[0-9]+$ ]]; then
  echo "::error::Expected minor line X.Y (e.g. 2.4), got '${LINE}'" >&2
  exit 1
fi

BRANCH="stable/${LINE}"

git fetch "$REMOTE" --tags --quiet

if git ls-remote --exit-code --heads "$REMOTE" "$BRANCH" >/dev/null 2>&1; then
  echo "::error::Maintenance branch ${REMOTE}/${BRANCH} already exists" >&2
  exit 1
fi

if [ -z "$FROM_REF" ]; then
  FROM_REF=$(python3 - "$LINE" <<'PY'
import re
import subprocess
import sys

line = sys.argv[1]
pat = re.compile(rf"^v{re.escape(line)}\.(\d+)$")
tags = subprocess.check_output(["git", "tag", "-l", f"v{line}.*"], text=True).splitlines()
best = None
for tag in tags:
    m = pat.fullmatch(tag.strip())
    if m:
        patch = int(m.group(1))
        if best is None or patch > best[0]:
            best = (patch, tag.strip())
if best is not None:
    print(best[1])
PY
)
  if [ -z "$FROM_REF" ]; then
    echo "::error::No stable tag matching v${LINE}.* found; pass an explicit ref" >&2
    exit 1
  fi
fi

TARGET_SHA=$(git rev-parse --verify "${FROM_REF}^{commit}")
TAG_VER=$(git show "${TARGET_SHA}:Snapzy.xcodeproj/project.pbxproj" | grep -m1 'MARKETING_VERSION' | sed 's/.*= //' | sed 's/;.*//' | tr -d ' ')
TAG_BLD=$(git show "${TARGET_SHA}:Snapzy.xcodeproj/project.pbxproj" | grep -m1 'CURRENT_PROJECT_VERSION' | sed 's/.*= //' | sed 's/;.*//' | tr -d ' ')

if [[ "$TAG_VER" != "${LINE}."* ]] || [[ "$TAG_VER" == *-beta* ]]; then
  echo "::error::Ref '${FROM_REF}' (${TARGET_SHA:0:9}) has MARKETING_VERSION='${TAG_VER}', expected stable ${LINE}.*" >&2
  exit 1
fi

echo "Maintenance branch : ${BRANCH}"
echo "Source ref         : ${FROM_REF} (${TARGET_SHA:0:9})"
echo "Version / Build    : v${TAG_VER} (build ${TAG_BLD})"

if [ "$DRY_RUN" = "true" ]; then
  echo "[dry-run] Would run: git push ${REMOTE} ${TARGET_SHA}:refs/heads/${BRANCH}"
  exit 0
fi

git push "$REMOTE" "${TARGET_SHA}:refs/heads/${BRANCH}"
echo "Created ${REMOTE}/${BRANCH} at ${TARGET_SHA:0:9}."
echo "Next: add label 'backport:${BRANCH}' to merged master PRs to cherry-pick fixes into ${BRANCH}."
