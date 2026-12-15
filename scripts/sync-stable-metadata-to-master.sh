#!/bin/bash
# sync-stable-metadata-to-master.sh - Mirror release metadata from a stable/X.Y
# maintenance branch onto master without overwriting master's source code or
# next-release README/docs content.
#
# Behavior:
#   1. Always syncs appcast.xml onto master (validated XML with the released item).
#   2. Always inserts the released ## [X.Y.Z] section into master's CHANGELOG.md
#      in descending SemVer order (below any active higher beta sections, above
#      older stable entries) if not already present.
#   3. ONLY when X.Y.Z is the highest published stable SemVer in appcast.xml:
#      - Updates version/sha256 (and missing CLI binary stanza) in master's Casks/snapzy.rb.
#      - Updates ONLY the /Snapzy/v.../install.sh URL in master's README.md.
#      (Protects master from downgrading cask/README if an EOL patch ships after a newer minor.)

set -euo pipefail

VERSION=""
TARGET_BRANCH=""
APPCAST_SOURCE=""
SHA256=""
SOURCE_CHANGELOG="CHANGELOG.md"
HAS_CLI_HELPER="false"
REMOTE="origin"
MASTER_BRANCH="master"
DRY_RUN="false"

usage() {
  cat <<'EOF' >&2
Usage: sync-stable-metadata-to-master.sh \
  --version <X.Y.Z> \
  --target-branch <stable/X.Y> \
  --appcast <path/to/appcast.xml> \
  --sha256 <dmg_sha256> \
  [--source-changelog <path/to/CHANGELOG.md>] \
  [--has-cli-helper <true|false>] \
  [--remote <origin>] \
  [--master-branch <master>] \
  [--dry-run]
EOF
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:-}"; shift 2 ;;
    --target-branch) TARGET_BRANCH="${2:-}"; shift 2 ;;
    --appcast) APPCAST_SOURCE="${2:-}"; shift 2 ;;
    --sha256) SHA256="${2:-}"; shift 2 ;;
    --source-changelog) SOURCE_CHANGELOG="${2:-}"; shift 2 ;;
    --has-cli-helper) HAS_CLI_HELPER="${2:-false}"; shift 2 ;;
    --remote) REMOTE="${2:-origin}"; shift 2 ;;
    --master-branch) MASTER_BRANCH="${2:-master}"; shift 2 ;;
    --dry-run) DRY_RUN="true"; shift ;;
    -h|--help) usage ;;
    *) echo "::error::Unknown argument: $1" >&2; usage ;;
  esac
done

VERSION="${VERSION#v}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::Expected stable SemVer X.Y.Z for --version, got '${VERSION}'" >&2
  exit 1
fi
if [ -z "$TARGET_BRANCH" ] || [ -z "$APPCAST_SOURCE" ] || [ -z "$SHA256" ]; then
  usage
fi
if [ ! -f "$APPCAST_SOURCE" ]; then
  echo "::error::Appcast source file not found: $APPCAST_SOURCE" >&2
  exit 1
fi

APPCAST_ABS="$(cd "$(dirname "$APPCAST_SOURCE")" && pwd)/$(basename "$APPCAST_SOURCE")"
CHANGELOG_ABS=""
if [ -n "$SOURCE_CHANGELOG" ] && [ -f "$SOURCE_CHANGELOG" ]; then
  CHANGELOG_ABS="$(cd "$(dirname "$SOURCE_CHANGELOG")" && pwd)/$(basename "$SOURCE_CHANGELOG")"
fi

WORKTREE_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
METADATA_WORKTREE="$(mktemp -d "${WORKTREE_ROOT%/}/snapzy-master-metadata.XXXXXX")"
# Remove the empty temp dir so `git worktree add` can create it cleanly
rmdir "$METADATA_WORKTREE"

cleanup() {
  git worktree remove --force "$METADATA_WORKTREE" >/dev/null 2>&1 || true
  rm -rf "$METADATA_WORKTREE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

apply_metadata_to_worktree() {
  local wt="$1"
  cp "$APPCAST_ABS" "$wt/appcast.xml"

  python3 - "$wt" "$VERSION" "$SHA256" "$HAS_CLI_HELPER" "$CHANGELOG_ABS" <<'PY'
import os
import re
import sys
import xml.etree.ElementTree as ET

wt, version, sha256, has_cli_helper, source_changelog = sys.argv[1:6]
has_cli = has_cli_helper.strip().lower() == "true"

NS = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?$")


def parse_semver(raw: str):
    m = SEMVER_RE.fullmatch(raw.strip())
    if not m:
        return None
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    beta = m.group(4)
    if beta is not None:
        return (major, minor, patch, 0, int(beta))
    return (major, minor, patch, 1, 0)


target_sv = parse_semver(version)
if target_sv is None or target_sv[3] != 1:
    print(f"::error::Invalid stable version '{version}'", file=sys.stderr)
    sys.exit(1)

# 1. Validate appcast.xml and check whether `version` is the highest stable SemVer
appcast_path = os.path.join(wt, "appcast.xml")
try:
    tree = ET.parse(appcast_path)
except ET.ParseError as exc:
    print(f"::error::Invalid appcast.xml: {exc}", file=sys.stderr)
    sys.exit(1)

found_target = 0
highest_stable = None
for item in tree.findall("./channel/item"):
    item_ver = (item.findtext("sparkle:shortVersionString", namespaces=NS) or "").strip()
    item_ch = (item.findtext("sparkle:channel", namespaces=NS) or "").strip()
    if item_ver == version and item_ch == "":
        found_target += 1
    if item_ch == "":
        sv = parse_semver(item_ver)
        if sv is not None and (highest_stable is None or sv > highest_stable):
            highest_stable = sv

if found_target != 1:
    print(
        f"::error::Expected exactly 1 stable appcast item for v{version}, found {found_target}",
        file=sys.stderr,
    )
    sys.exit(1)

is_highest_stable = highest_stable is None or target_sv >= highest_stable
print(
    f"v{version} is_highest_stable={is_highest_stable} "
    f"(highest in appcast={highest_stable[:3] if highest_stable else None})"
)

# 2. Update Casks/snapzy.rb and README.md install URL ONLY if highest stable
if is_highest_stable:
    cask_path = os.path.join(wt, "Casks", "snapzy.rb")
    if os.path.isfile(cask_path):
        with open(cask_path, "r", encoding="utf-8") as f:
            cask = f.read()
        cask_new = re.sub(r'version "[^"]*"', f'version "{version}"', cask, count=1)
        cask_new = re.sub(r'sha256 "[^"]*"', f'sha256 "{sha256}"', cask_new, count=1)
        if has_cli and not re.search(r"^  binary ", cask_new, flags=re.MULTILINE):
            cask_new = re.sub(
                r'(  app "Snapzy\.app"\n)',
                r'\1  binary "#{appdir}/Snapzy.app/Contents/Helpers/snapzy"\n',
                cask_new,
                count=1,
            )
        if cask_new != cask:
            with open(cask_path, "w", encoding="utf-8") as f:
                f.write(cask_new)
            print(f"Updated Casks/snapzy.rb to v{version}")

    readme_path = os.path.join(wt, "README.md")
    if os.path.isfile(readme_path):
        with open(readme_path, "r", encoding="utf-8") as f:
            readme = f.read()
        readme_new = re.sub(
            r"/Snapzy/v[0-9][0-9.]*/install\.sh",
            f"/Snapzy/v{version}/install.sh",
            readme,
        )
        if readme_new != readme:
            with open(readme_path, "w", encoding="utf-8") as f:
                f.write(readme_new)
            print(f"Updated README.md install.sh URL to v{version}")
else:
    print(
        f"Skipping Casks/snapzy.rb and README.md update: v{version} is older than latest stable "
        f"v{highest_stable[0]}.{highest_stable[1]}.{highest_stable[2]}"
    )

# 3. Mirror ## [version] entry into master's CHANGELOG.md in descending SemVer order
master_cl_path = os.path.join(wt, "CHANGELOG.md")
if source_changelog and os.path.isfile(source_changelog) and os.path.isfile(master_cl_path):
    with open(source_changelog, "r", encoding="utf-8") as f:
        src_lines = f.readlines()

    section_lines = []
    capturing = False
    target_prefix = f"## [{version}]"
    for line in src_lines:
        if line.startswith("## ["):
            if capturing:
                break
            if line.startswith(target_prefix + " ") or line.strip() == target_prefix:
                capturing = True
        if capturing:
            section_lines.append(line)

    while section_lines and section_lines[-1].strip() == "":
        section_lines.pop()

    if section_lines:
        with open(master_cl_path, "r", encoding="utf-8") as f:
            master_lines = f.readlines()

        already_present = any(
            ln.startswith(target_prefix + " ") or ln.strip() == target_prefix
            for ln in master_lines
        )
        if already_present:
            print(f"CHANGELOG.md on master already contains {target_prefix}; skipping")
        else:
            heading_re = re.compile(r"^## \[([^\]]+)\]")
            insert_idx = len(master_lines)
            for idx, ln in enumerate(master_lines):
                m = heading_re.match(ln)
                if not m:
                    continue
                sv = parse_semver(m.group(1))
                if sv is not None and sv < target_sv:
                    insert_idx = idx
                    break

            before = master_lines[:insert_idx]
            after = master_lines[insert_idx:]
            while before and before[-1].strip() == "":
                before.pop()
            while after and after[0].strip() == "":
                after.pop(0)

            entry_text = "".join(section_lines).rstrip() + "\n"
            out_parts = []
            if before:
                out_parts.append("".join(before).rstrip() + "\n\n")
            out_parts.append(entry_text)
            if after:
                out_parts.append("\n" + "".join(after))

            with open(master_cl_path, "w", encoding="utf-8") as f:
                f.write("".join(out_parts))
            print(f"Inserted {target_prefix} into master CHANGELOG.md at line {insert_idx + 1}")
    else:
        print(f"::warning::Could not find {target_prefix} section in {source_changelog}; skipping CHANGELOG sync")
PY
}

for attempt in 1 2 3; do
  git fetch "$REMOTE" "$MASTER_BRANCH" --no-tags
  git worktree remove --force "$METADATA_WORKTREE" >/dev/null 2>&1 || true
  rm -rf "$METADATA_WORKTREE" >/dev/null 2>&1 || true
  git worktree add --detach "$METADATA_WORKTREE" "${REMOTE}/${MASTER_BRANCH}"

  apply_metadata_to_worktree "$METADATA_WORKTREE"

  git -C "$METADATA_WORKTREE" config user.name "github-actions[bot]"
  git -C "$METADATA_WORKTREE" config user.email "github-actions[bot]@users.noreply.github.com"
  git -C "$METADATA_WORKTREE" add appcast.xml Casks/snapzy.rb README.md CHANGELOG.md

  if git -C "$METADATA_WORKTREE" diff --cached --quiet; then
    echo "Canonical ${MASTER_BRANCH} release metadata is already current"
    exit 0
  fi

  if [ "$DRY_RUN" = "true" ]; then
    echo "=== Dry-run diff for ${MASTER_BRANCH} ==="
    git -C "$METADATA_WORKTREE" diff --cached --stat
    exit 0
  fi

  git -C "$METADATA_WORKTREE" commit -m "chore: sync release metadata for v${VERSION} from ${TARGET_BRANCH}"
  if git -C "$METADATA_WORKTREE" push "$REMOTE" "HEAD:${MASTER_BRANCH}"; then
    echo "Synced release metadata for v${VERSION} from ${TARGET_BRANCH} -> ${MASTER_BRANCH}"
    exit 0
  fi

  if [ "$attempt" -eq 3 ]; then
    echo "::error::Failed to push synced metadata to ${MASTER_BRANCH} after 3 attempts" >&2
    exit 1
  fi
  echo "::warning::Push to ${MASTER_BRANCH} raced with another commit (attempt ${attempt}/3); retrying..."
  sleep $((attempt * 5))
done
