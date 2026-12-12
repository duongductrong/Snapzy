#!/bin/bash
# Verify the pinned Video Editor OFL font catalog against upstream google/fonts.
#
# For every asset in VideoEditorOFLFontCatalog.swift: verify that the pinned commit is
# an ancestor of google/fonts:main (not an unmerged fork commit), fetch each asset into
# a private temp directory (deleted on exit, never in the repo), and compare with the
# pinned SHA-256 and the 5 MB cap. Also checks each family's METADATA.pb says OFL and
# that OFL.txt is the SIL Open Font License 1.1. Snapzy never bundles these files.
#
# Usage: ./scripts/verify-ofl-font-catalog.sh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CATALOG="$ROOT_DIR/Snapzy/Features/VideoEditor/Services/VideoEditorOFLFontCatalog.swift"
MAX_BYTES=5242880

COMMIT="$(sed -n 's/.*pinnedGoogleFontsCommit = "\([0-9a-f]\{40\}\)".*/\1/p' "$CATALOG")"
[ -n "$COMMIT" ] || { echo "error: pinned commit not found in $CATALOG" >&2; exit 1; }
BASE="https://raw.githubusercontent.com/google/fonts/$COMMIT/ofl"

# relativePath and sha256 lines alternate in the catalog: pair them up.
PAIRS="$(grep -E '(relativePath|sha256): "' "$CATALOG" | sed -E 's/.*"([^"]+)".*/\1/' | paste - -)"
[ -n "$PAIRS" ] || { echo "error: no catalog assets parsed" >&2; exit 1; }

fetch() { curl -fsSL --proto '=https' --max-redirs 0 --max-filesize "$MAX_BYTES" "$1"; }

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Verify COMMIT belongs to official google/fonts:main (GitHub's raw endpoint also serves
# unmerged fork commits by SHA, so raw fetches alone do not prove upstream ancestry).
compare_headers=(-H "Accept: application/vnd.github+json")
if [ -n "${GITHUB_TOKEN:-}" ]; then
  compare_headers+=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi
compare_json="$TMP_DIR/compare.json"
if ! curl -fsSL --proto '=https' --max-redirs 0 "${compare_headers[@]}" \
  "https://api.github.com/repos/google/fonts/compare/$COMMIT...main?per_page=1" >"$compare_json"; then
  echo "FAIL  could not verify commit $COMMIT against google/fonts:main via GitHub API" >&2
  exit 1
fi
/usr/bin/python3 - "$compare_json" "$COMMIT" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
status = data.get("status")
behind = data.get("behind_by")
ahead = data.get("ahead_by")
if status not in ("ahead", "identical") or behind != 0:
    print(
        f"FAIL  commit {sys.argv[2]} is not on google/fonts:main "
        f"(status={status!r}, behind_by={behind!r})",
        file=sys.stderr,
    )
    sys.exit(1)
print(f"OK    commit {sys.argv[2]} is on google/fonts:main (status={status}, ahead_by={ahead}, behind_by={behind})")
PY

failures=0
count=0
echo "Pinned commit: $COMMIT"
while IFS=$'\t' read -r path expected; do
  count=$((count + 1))
  file="$TMP_DIR/asset"
  if ! fetch "$BASE/$path" >"$file"; then
    echo "FAIL  $path (download failed, redirected, or exceeded 5 MB)"
    failures=$((failures + 1))
    continue
  fi
  size="$(wc -c <"$file" | tr -d ' ')"
  actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
  if [ "$actual" = "$expected" ] && [ "$size" -le "$MAX_BYTES" ]; then
    printf 'OK    %-55s %9s bytes\n' "$path" "$size"
  else
    echo "FAIL  $path expected $expected got $actual ($size bytes)"
    failures=$((failures + 1))
  fi
done <<<"$PAIRS"

for family_dir in $(cut -f1 <<<"$PAIRS" | cut -d/ -f1 | sort -u); do
  license="$(fetch "$BASE/$family_dir/METADATA.pb" | sed -n 's/^license: "\(.*\)"/\1/p')"
  ofl="$(fetch "$BASE/$family_dir/OFL.txt" | tr '[:upper:]' '[:lower:]' | tr -s '[:space:]' ' ')"
  if [ "$license" = "OFL" ] && [[ "$ofl" == *"sil open font license"* ]] && [[ "$ofl" == *"version 1.1"* ]]; then
    echo "OK    $family_dir: METADATA license=OFL, OFL.txt is SIL OFL 1.1"
  else
    echo "FAIL  $family_dir: METADATA license='$license' or OFL.txt is not SIL OFL 1.1"
    failures=$((failures + 1))
  fi
done

echo "Checked $count assets."
[ "$failures" -eq 0 ] || { echo "$failures check(s) failed." >&2; exit 1; }
echo "All catalog assets match their pinned SHA-256 and licenses."
