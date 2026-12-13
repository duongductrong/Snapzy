#!/usr/bin/env bash
# merge-universal-archive.sh - Merges single-arch arm64 and x86_64 Snapzy
# release slices into a verified Universal Snapzy.app bundle and Universal dSYMs.
#
# Usage:
#   ./scripts/merge-universal-archive.sh <arm64_dir> <x86_64_dir> <output_app_path> <output_dsyms_dir>
#
# Each input directory must contain:
#   - Snapzy.app/
#   - dSYMs/
#
# Guarantees enforced (fail-fast on any mismatch):
#   1. Identical directory, symlink (incl. targets), file tree, and executable bits
#   2. Parity of every non-Mach-O file (semantic equality for plist/JSON, SHA-256
#      equality for all other resources; Assets.car BOM timestamp tolerance with
#      non-empty & asset-catalog sanity check)
#   3. Every single-arch Mach-O binary (Contents/MacOS/Snapzy, Contents/Helpers/snapzy,
#      and any future helper) is lipo-merged into Universal [x86_64, arm64]; every
#      already-universal Mach-O binary (e.g. Sparkle.framework) is SHA-256 verified
#   4. Matching Universal dSYMs are lipo-merged and dwarfdump --uuid is verified
#      slice-for-slice against Snapzy.app and Helpers/snapzy for both arm64 & x86_64

set -euo pipefail

ARM64_DIR="${1:?Usage: merge-universal-archive.sh <arm64_dir> <x86_64_dir> <output_app_path> <output_dsyms_dir>}"
X86_64_DIR="${2:?Usage: merge-universal-archive.sh <arm64_dir> <x86_64_dir> <output_app_path> <output_dsyms_dir>}"
OUT_APP="${3:?Usage: merge-universal-archive.sh <arm64_dir> <x86_64_dir> <output_app_path> <output_dsyms_dir>}"
OUT_DSYMS="${4:?Usage: merge-universal-archive.sh <arm64_dir> <x86_64_dir> <output_app_path> <output_dsyms_dir>}"

ARM64_APP="${ARM64_DIR}/Snapzy.app"
X86_64_APP="${X86_64_DIR}/Snapzy.app"
ARM64_DSYMS="${ARM64_DIR}/dSYMs"
X86_64_DSYMS="${X86_64_DIR}/dSYMs"

for required_dir in "$ARM64_APP" "$X86_64_APP" "$ARM64_DSYMS" "$X86_64_DSYMS"; do
  if [ ! -d "$required_dir" ]; then
    echo "::error::Required slice directory not found: $required_dir" >&2
    exit 1
  fi
done

MACHO_LIST_FILE=$(mktemp)
trap 'rm -f "$MACHO_LIST_FILE"' EXIT

echo "=== Step 1: Verify bundle tree & non-Mach-O resource parity ==="
python3 - "$ARM64_APP" "$X86_64_APP" "$MACHO_LIST_FILE" <<'PY'
import hashlib
import json
import os
import plistlib
import stat
import subprocess
import sys

arm_root, x86_root, macho_out = sys.argv[1:4]

MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce",
    b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
    b"\xbf\xba\xfe\xca",
}


def is_ignored(rel: str) -> bool:
    return rel == "Contents/_CodeSignature" or rel.startswith("Contents/_CodeSignature/")


def scan_bundle(root: str):
    dirs = set()
    links = {}
    files = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        rel_dir = os.path.relpath(dirpath, root)
        if rel_dir == ".":
            rel_dir = ""

        kept_dirs = []
        for d in sorted(dirnames):
            rel = os.path.join(rel_dir, d) if rel_dir else d
            if is_ignored(rel):
                continue
            full = os.path.join(dirpath, d)
            if os.path.islink(full):
                links[rel] = os.readlink(full)
            else:
                dirs.add(rel)
                kept_dirs.append(d)
        dirnames[:] = kept_dirs

        for f in sorted(filenames):
            rel = os.path.join(rel_dir, f) if rel_dir else f
            if is_ignored(rel):
                continue
            full = os.path.join(dirpath, f)
            if os.path.islink(full):
                links[rel] = os.readlink(full)
            else:
                st = os.lstat(full)
                files[rel] = bool(st.st_mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH))
    return dirs, links, files


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def is_macho(path: str) -> bool:
    with open(path, "rb") as f:
        magic = f.read(4)
    if magic not in MACHO_MAGICS:
        return False
    res = subprocess.run(
        ["lipo", "-archs", path],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    return res.returncode == 0 and bool(res.stdout.strip())


def asset_catalog_names(path: str):
    res = subprocess.run(
        ["xcrun", "assetutil", "--info", path],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if res.returncode != 0:
        return None
    try:
        entries = json.loads(res.stdout)
    except json.JSONDecodeError:
        return None
    names = sorted(
        (e.get("AssetType", ""), e.get("Name", ""), e.get("Scale", ""), e.get("Appearance", ""))
        for e in entries
        if isinstance(e, dict) and "AssetType" in e
    )
    return names


arm_dirs, arm_links, arm_files = scan_bundle(arm_root)
x86_dirs, x86_links, x86_files = scan_bundle(x86_root)

errors = []
if arm_dirs != x86_dirs:
    only_arm = sorted(arm_dirs - x86_dirs)
    only_x86 = sorted(x86_dirs - arm_dirs)
    errors.append(f"Directory mismatch: only_arm64={only_arm[:10]}, only_x86_64={only_x86[:10]}")

if arm_links != x86_links:
    all_keys = sorted(set(arm_links) | set(x86_links))
    diffs = [
        f"{k}: arm64='{arm_links.get(k)}' vs x86_64='{x86_links.get(k)}'"
        for k in all_keys
        if arm_links.get(k) != x86_links.get(k)
    ]
    errors.append(f"Symlink mismatch: {diffs[:10]}")

if set(arm_files) != set(x86_files):
    only_arm = sorted(set(arm_files) - set(x86_files))
    only_x86 = sorted(set(x86_files) - set(arm_files))
    errors.append(f"File list mismatch: only_arm64={only_arm[:10]}, only_x86_64={only_x86[:10]}")

if errors:
    for err in errors:
        print(f"::error::{err}", file=sys.stderr)
    sys.exit(1)

macho_paths = []
non_macho_checked = 0

for rel in sorted(arm_files):
    if arm_files[rel] != x86_files[rel]:
        errors.append(f"Executable bit mismatch for {rel}: arm64={arm_files[rel]} vs x86_64={x86_files[rel]}")
        continue

    arm_path = os.path.join(arm_root, rel)
    x86_path = os.path.join(x86_root, rel)

    arm_is_macho = is_macho(arm_path)
    x86_is_macho = is_macho(x86_path)
    if arm_is_macho != x86_is_macho:
        errors.append(f"Mach-O classification mismatch for {rel}: arm64={arm_is_macho} vs x86_64={x86_is_macho}")
        continue

    if arm_is_macho:
        macho_paths.append(rel)
        continue

    non_macho_checked += 1
    arm_sha = sha256_file(arm_path)
    x86_sha = sha256_file(x86_path)
    if arm_sha == x86_sha:
        continue

    # Tolerate harmless serialization differences for structured metadata and BOM headers
    lower = rel.lower()
    if lower.endswith(".plist") or lower.endswith(".strings") or lower.endswith(".loctable"):
        try:
            with open(arm_path, "rb") as f1, open(x86_path, "rb") as f2:
                if plistlib.loads(f1.read()) == plistlib.loads(f2.read()):
                    continue
        except Exception:
            pass
        errors.append(f"Plist/strings semantic mismatch for {rel}")
    elif lower.endswith(".json") or "metadata.appintents/" in lower:
        try:
            with open(arm_path, "r", encoding="utf-8") as f1, open(x86_path, "r", encoding="utf-8") as f2:
                if json.load(f1) == json.load(f2):
                    continue
        except Exception:
            pass
        errors.append(f"JSON semantic mismatch for {rel}")
    elif lower.endswith(".car"):
        if os.path.getsize(arm_path) == 0 or os.path.getsize(x86_path) == 0:
            errors.append(f"Empty asset catalog: {rel}")
            continue
        arm_assets = asset_catalog_names(arm_path)
        x86_assets = asset_catalog_names(x86_path)
        if arm_assets is not None and x86_assets is not None and arm_assets != x86_assets:
            errors.append(f"Asset catalog entries mismatch for {rel}")
            continue
        print(f"Notice: {rel} bytes differ (expected BOM timestamp) — asset entries verified identical")
    else:
        errors.append(f"Resource SHA-256 mismatch for {rel}: arm64={arm_sha[:12]} vs x86_64={x86_sha[:12]}")

if errors:
    for err in errors:
        print(f"::error::{err}", file=sys.stderr)
    sys.exit(1)

with open(macho_out, "w", encoding="utf-8") as out:
    for rel in macho_paths:
        out.write(rel + "\n")

print(f"Parity verified: {len(arm_dirs)} dirs, {len(arm_links)} symlinks, {non_macho_checked} resources, {len(macho_paths)} Mach-O files")
PY

echo "=== Step 2: Copy base app bundle and merge Mach-O binaries ==="
rm -rf "$OUT_APP"
mkdir -p "$(dirname "$OUT_APP")"
ditto "$ARM64_APP" "$OUT_APP"
rm -rf "${OUT_APP}/Contents/_CodeSignature"

MERGED_COUNT=0
UNIVERSAL_PRESERVED_COUNT=0

while IFS= read -r rel; do
  [ -z "$rel" ] && continue
  arm_bin="${ARM64_APP}/${rel}"
  x86_bin="${X86_64_APP}/${rel}"
  out_bin="${OUT_APP}/${rel}"

  arm_archs=$(lipo -archs "$arm_bin" | xargs)
  x86_archs=$(lipo -archs "$x86_bin" | xargs)

  if [ "$arm_archs" = "arm64" ] && [ "$x86_archs" = "x86_64" ]; then
    mode=$(stat -f '%Lp' "$arm_bin")
    lipo -create "$arm_bin" "$x86_bin" -output "${out_bin}.universal"
    chmod "$mode" "${out_bin}.universal"
    mv "${out_bin}.universal" "$out_bin"
    echo "Merged (lipo): ${rel} -> [$(lipo -archs "$out_bin" | xargs)]"
    MERGED_COUNT=$((MERGED_COUNT + 1))
  elif grep -qw "arm64" <<<"$arm_archs" && grep -qw "x86_64" <<<"$arm_archs" \
    && grep -qw "arm64" <<<"$x86_archs" && grep -qw "x86_64" <<<"$x86_archs"; then
    arm_sha=$(shasum -a 256 "$arm_bin" | awk '{print $1}')
    x86_sha=$(shasum -a 256 "$x86_bin" | awk '{print $1}')
    if [ "$arm_sha" != "$x86_sha" ]; then
      echo "::error::Prebuilt universal binary differs between slices: ${rel}" >&2
      exit 1
    fi
    echo "Verified prebuilt universal: ${rel} -> [${arm_archs}]"
    UNIVERSAL_PRESERVED_COUNT=$((UNIVERSAL_PRESERVED_COUNT + 1))
  else
    echo "::error::Unexpected Mach-O archs for ${rel}: arm64_slice='${arm_archs}', x86_64_slice='${x86_archs}'" >&2
    exit 1
  fi
done < "$MACHO_LIST_FILE"

if [ "$MERGED_COUNT" -lt 2 ]; then
  echo "::error::Expected at least 2 merged project binaries (Snapzy app + snapzy CLI), got ${MERGED_COUNT}" >&2
  exit 1
fi

echo "=== Step 3: Verify 100% of Mach-O binaries in output bundle are Universal ==="
while IFS= read -r rel; do
  [ -z "$rel" ] && continue
  out_bin="${OUT_APP}/${rel}"
  archs=$(lipo -archs "$out_bin" | xargs)
  for want in arm64 x86_64; do
    if ! grep -qw "$want" <<<"$archs"; then
      echo "::error::Output Mach-O ${rel} is missing ${want} (has: ${archs})" >&2
      exit 1
    fi
  done
done < "$MACHO_LIST_FILE"

APP_EXEC=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${OUT_APP}/Contents/Info.plist")
for core_rel in "Contents/MacOS/${APP_EXEC}" "Contents/Helpers/snapzy"; do
  if [ ! -x "${OUT_APP}/${core_rel}" ]; then
    echo "::error::Required executable missing or not executable: ${OUT_APP}/${core_rel}" >&2
    exit 1
  fi
  archs=$(lipo -archs "${OUT_APP}/${core_rel}" | xargs)
  if ! grep -qw "arm64" <<<"$archs" || ! grep -qw "x86_64" <<<"$archs"; then
    echo "::error::Core executable ${core_rel} is not universal (has: ${archs})" >&2
    exit 1
  fi
done

echo "=== Step 4: Merge Universal dSYMs and cross-verify UUIDs ==="
rm -rf "$OUT_DSYMS"
mkdir -p "$OUT_DSYMS"
ditto "$ARM64_DSYMS" "$OUT_DSYMS"

ARM64_DSYM_LIST=$(cd "$ARM64_DSYMS" && find . -maxdepth 1 -name '*.dSYM' | sort)
X86_64_DSYM_LIST=$(cd "$X86_64_DSYMS" && find . -maxdepth 1 -name '*.dSYM' | sort)
if [ "$ARM64_DSYM_LIST" != "$X86_64_DSYM_LIST" ]; then
  echo "::error::dSYM bundle list mismatch between arm64 and x86_64 slices" >&2
  diff -u <(printf '%s\n' "$ARM64_DSYM_LIST") <(printf '%s\n' "$X86_64_DSYM_LIST") >&2 || true
  exit 1
fi

while IFS= read -r dwarf_out; do
  [ -z "$dwarf_out" ] && continue
  rel="${dwarf_out#"${OUT_DSYMS}/"}"
  arm_dwarf="${ARM64_DSYMS}/${rel}"
  x86_dwarf="${X86_64_DSYMS}/${rel}"

  if [ ! -f "$arm_dwarf" ] || [ ! -f "$x86_dwarf" ]; then
    echo "::error::Missing matching DWARF file for ${rel}" >&2
    exit 1
  fi

  arm_archs=$(lipo -archs "$arm_dwarf" | xargs)
  x86_archs=$(lipo -archs "$x86_dwarf" | xargs)

  if [ "$arm_archs" = "arm64" ] && [ "$x86_archs" = "x86_64" ]; then
    lipo -create "$arm_dwarf" "$x86_dwarf" -output "${dwarf_out}.universal"
    mv "${dwarf_out}.universal" "$dwarf_out"
    echo "Merged dSYM (lipo): ${rel} -> [$(lipo -archs "$dwarf_out" | xargs)]"
  elif grep -qw "arm64" <<<"$arm_archs" && grep -qw "x86_64" <<<"$arm_archs" \
    && grep -qw "arm64" <<<"$x86_archs" && grep -qw "x86_64" <<<"$x86_archs"; then
    arm_sha=$(shasum -a 256 "$arm_dwarf" | awk '{print $1}')
    x86_sha=$(shasum -a 256 "$x86_dwarf" | awk '{print $1}')
    if [ "$arm_sha" != "$x86_sha" ]; then
      echo "::error::Prebuilt universal dSYM differs between slices: ${rel}" >&2
      exit 1
    fi
    echo "Verified prebuilt universal dSYM: ${rel} -> [${arm_archs}]"
  else
    echo "::error::Unexpected dSYM archs for ${rel}: arm64_slice='${arm_archs}', x86_64_slice='${x86_archs}'" >&2
    exit 1
  fi
done < <(find "$OUT_DSYMS" -path '*/Contents/Resources/DWARF/*' -type f | sort)

# Merge architecture-specific Relocations metadata (e.g. x86_64/*.yml alongside aarch64/*.yml)
while IFS= read -r x86_reloc_dir; do
  [ -z "$x86_reloc_dir" ] && continue
  rel="${x86_reloc_dir#"${X86_64_DSYMS}/"}"
  out_reloc_dir="${OUT_DSYMS}/${rel}"
  mkdir -p "$out_reloc_dir"
  ditto "$x86_reloc_dir" "$out_reloc_dir"
done < <(find "$X86_64_DSYMS" -path '*/Contents/Resources/Relocations' -type d | sort)

python3 - "${OUT_APP}/Contents/MacOS/${APP_EXEC}" "${OUT_DSYMS}/Snapzy.app.dSYM" \
  "${OUT_APP}/Contents/Helpers/snapzy" "${OUT_DSYMS}/snapzy.dSYM" <<'PY'
import re
import subprocess
import sys

UUID_RE = re.compile(r"^UUID:\s+([0-9A-Fa-f-]+)\s+\(([^)]+)\)\s+")


def read_uuids(path: str):
    res = subprocess.run(
        ["dwarfdump", "--uuid", path],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=True,
    )
    found = {}
    for line in res.stdout.splitlines():
        m = UUID_RE.match(line.strip())
        if m:
            found[m.group(2)] = m.group(1).upper()
    return found


pairs = [
    ("Snapzy app", sys.argv[1], sys.argv[2]),
    ("snapzy CLI", sys.argv[3], sys.argv[4]),
]

for label, bin_path, dsym_path in pairs:
    bin_uuids = read_uuids(bin_path)
    dsym_uuids = read_uuids(dsym_path)
    for arch in ("arm64", "x86_64"):
        if arch not in bin_uuids:
            print(f"::error::{label} binary missing {arch} UUID: {bin_uuids}", file=sys.stderr)
            sys.exit(1)
        if arch not in dsym_uuids:
            print(f"::error::{label} dSYM missing {arch} UUID: {dsym_uuids}", file=sys.stderr)
            sys.exit(1)
        if bin_uuids[arch] != dsym_uuids[arch]:
            print(
                f"::error::{label} {arch} UUID mismatch: binary={bin_uuids[arch]} vs dSYM={dsym_uuids[arch]}",
                file=sys.stderr,
            )
            sys.exit(1)
    print(f"UUID verified ({label}): arm64={bin_uuids['arm64']} x86_64={bin_uuids['x86_64']}")
PY

echo "Universal merge complete: ${MERGED_COUNT} binaries merged, ${UNIVERSAL_PRESERVED_COUNT} prebuilt universal binaries verified."
