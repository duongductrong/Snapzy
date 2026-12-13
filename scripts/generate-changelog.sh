#!/bin/bash
# generate-changelog.sh - Generates changelog from conventional commits between tags
# Usage: ./scripts/generate-changelog.sh [previous_tag]
# Env: EXCLUDE_PRERELEASE=1 — when no tag argument is given, skip v*-beta* tags
#      so the range starts at the last stable tag.
#      CHANGELOG_HEAD_REF   — optional target ref (default: HEAD).
#
# Deduplication layers (works across merge commits, rebase & merge, squash
# merges, cherry-pick backports, and rebased beta branches):
#   1. Patch-ID matching against PREVIOUS_TAG (direct `git cherry`, merge side
#      parents, and `git patch-id --stable` over the recent shipped window).
#   2. Cherry-pick / Backported-from SHA trailers pointing either to an ancestor
#      of PREVIOUS_TAG or to another surviving commit in the same range.
#   3. Scoped normalized-subject deduplication against diverged/recent shipped
#      commits (`HEAD..PREVIOUS_TAG` + last release cycle) and within the
#      current range (preferring the canonical human original over bot backports).
#   4. Release-automation noise filtering + contributor attribution restricted
#      strictly to surviving changelog commits (excluding `[bot]` accounts).
#
# Breaking changes (`BREAKING CHANGE:` subject/footer, `type!:`) get their own
# section at the top.

set -euo pipefail

PREVIOUS_TAG="${1:-}"
EXCLUDE_PRERELEASE="${EXCLUDE_PRERELEASE:-0}"
HEAD_REF="${CHANGELOG_HEAD_REF:-HEAD}"

exec python3 - "$PREVIOUS_TAG" "$EXCLUDE_PRERELEASE" "$HEAD_REF" <<'PY'
import json
import os
import re
import shutil
import subprocess
import sys

previous_tag = sys.argv[1].strip()
exclude_prerelease = sys.argv[2].strip() == "1"
head_ref = sys.argv[3].strip() or "HEAD"

NOISE_RE = re.compile(
    r"^chore:\s*(bump version to v|release v|update appcast|publish beta appcast|sync release metadata)",
    re.IGNORECASE,
)
TYPE_RE = re.compile(r"^([a-z]+)(\([^)]*\))?(!)?:\s*(.*)$")
BREAKING_SUBJ_RE = re.compile(r"^BREAKING[ -]CHANGE:\s*(.*)$")
BREAKING_BODY_RE = re.compile(r"^BREAKING[ -]CHANGE:", re.MULTILINE)
TRAILER_SHAS_RE = [
    re.compile(r"\(cherry picked from commit ([0-9a-f]{7,40})\)", re.IGNORECASE),
    re.compile(r"^Backported-from:\s*([0-9a-f]{7,40})", re.IGNORECASE | re.MULTILINE),
]
COAUTHOR_RE = re.compile(r"^Co-authored-by:\s*([^<\n]+?)(?:\s*<([^>\n]+)>)?\s*$", re.IGNORECASE | re.MULTILINE)
GH_NOREPLY_RE = re.compile(r"^(?:[0-9]+\+)?([^@]+)@users\.noreply\.github\.com$", re.IGNORECASE)
TRAILING_PR_RE = re.compile(r"(?:\s*(?:\((?:backport\s+)?#[0-9]+\)|\[backport\]))+\s*$", re.IGNORECASE)
PR_SUFFIX_COUNT_RE = re.compile(r"\((?:backport\s+)?#[0-9]+\)", re.IGNORECASE)
REVERT_RE = re.compile(r"^revert\b", re.IGNORECASE)


def run_git(args, check=False, input_data=None):
    res = subprocess.run(
        ["git", *args],
        input=input_data,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
    )
    if check and res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or f"git {' '.join(args)} failed")
    return res


def resolve_commit(ref: str):
    res = run_git(["rev-parse", "--verify", f"{ref}^{{commit}}"])
    if res.returncode != 0:
        return None
    return res.stdout.strip()


def is_ancestor(ancestor_sha: str, descendant_ref: str) -> bool:
    res = run_git(["merge-base", "--is-ancestor", ancestor_sha, descendant_ref])
    return res.returncode == 0


def normalize_subject(subject: str) -> str:
    s = subject.strip()
    s = TRAILING_PR_RE.sub("", s).strip()
    s = re.sub(r"\s+", " ", s).lower()
    return s


def is_bot_identity(name: str, email: str = "") -> bool:
    n = (name or "").strip().lower()
    e = (email or "").strip().lower()
    return n.endswith("[bot]") or "[bot]" in e or n == "github-actions"


def extract_trailer_shas(body: str):
    shas = []
    for rx in TRAILER_SHAS_RE:
        for m in rx.finditer(body):
            shas.append(m.group(1))
    return shas


def compute_patch_ids(git_log_args):
    """Returns dict {commit_sha: patch_id} for non-empty patches in one streamed pass."""
    p_log = subprocess.Popen(
        ["git", "log", "-p", "--no-merges", "--pretty=format:commit %H", *git_log_args],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    p_pid = subprocess.Popen(
        ["git", "patch-id", "--stable"],
        stdin=p_log.stdout,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        errors="replace",
    )
    if p_log.stdout is not None:
        p_log.stdout.close()
    out, _ = p_pid.communicate()
    p_log.wait()

    mapping = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            pid, sha = parts[0], parts[1]
            # git patch-id outputs 40 zeros for empty/diff-less commits
            if pid and pid != "0" * 40:
                mapping[sha] = pid
    return mapping


def parse_commits(git_log_args):
    res = run_git(
        [
            "log",
            "--no-merges",
            "--pretty=format:%H%x1f%h%x1f%an%x1f%ae%x1f%s%x1f%b%x1e",
            *git_log_args,
        ]
    )
    if res.returncode != 0 or not res.stdout:
        return []
    commits = []
    for raw in res.stdout.split("\x1e"):
        raw = raw.lstrip("\n")
        if not raw:
            continue
        fields = raw.split("\x1f", 5)
        if len(fields) < 6:
            continue
        full_hash, short_hash, author_name, author_email, subject, body = fields
        if not full_hash.strip():
            continue
        commits.append(
            {
                "full_hash": full_hash.strip(),
                "short_hash": short_hash.strip(),
                "author_name": author_name.strip(),
                "author_email": author_email.strip(),
                "subject": subject.strip(),
                "body": body,
                "norm_subject": normalize_subject(subject),
                "is_revert": bool(REVERT_RE.match(subject.strip())),
                "trailer_shas": extract_trailer_shas(body),
                "is_bot": is_bot_identity(author_name, author_email),
            }
        )
    return commits


# Verify head_ref exists
if resolve_commit(head_ref) is None:
    print(f"::error::Target ref '{head_ref}' does not exist", file=sys.stderr)
    sys.exit(1)

# Resolve previous tag if not provided
if not previous_tag:
    desc_args = ["describe", "--tags", "--abbrev=0"]
    if exclude_prerelease:
        desc_args.extend(["--exclude", "v*-beta*"])
    desc_args.append(head_ref)
    res = run_git(desc_args)
    if res.returncode == 0:
        previous_tag = res.stdout.strip()
else:
    if resolve_commit(previous_tag) is None:
        print(f"::error::Previous tag/ref '{previous_tag}' does not exist", file=sys.stderr)
        sys.exit(1)

commit_range = f"{previous_tag}..{head_ref}" if previous_tag else head_ref

candidates = parse_commits([commit_range])

# ── Layer 1, 2c & 3a: Build already-shipped sets from PREVIOUS_TAG ────────────
shipped_shas_by_cherry = set()
shipped_patch_ids = set()
shipped_norm_subjects = set()
shipped_source_shas = set()
candidate_patch_ids = {}

if previous_tag:
    # 1a. Direct git cherry (handles linear rebase, rebased beta branches, cherry-picks)
    res = run_git(["cherry", previous_tag, head_ref])
    if res.returncode == 0:
        for line in res.stdout.splitlines():
            if line.startswith("- "):
                shipped_shas_by_cherry.add(line[2:].strip())

    # 1b. Side parents of merge commits in range (handles beta merged into master via merge commit)
    merges_res = run_git(["rev-list", "--merges", "--parents", commit_range])
    if merges_res.returncode == 0:
        for line in merges_res.stdout.splitlines():
            parts = line.split()
            for side_parent in parts[2:]:
                ch = run_git(["cherry", previous_tag, side_parent])
                if ch.returncode == 0:
                    for ch_line in ch.stdout.splitlines():
                        if ch_line.startswith("- "):
                            shipped_shas_by_cherry.add(ch_line[2:].strip())

    # 1c. Streamed patch-id comparison over diverged commits + recent PREVIOUS_TAG window
    #     Catches linear rebase-and-merge where PREVIOUS_TAG is already an ancestor of HEAD.
    candidate_patch_ids = compute_patch_ids([commit_range])
    if candidate_patch_ids:
        diverged_pids = compute_patch_ids([f"{head_ref}..{previous_tag}"])
        shipped_patch_ids.update(diverged_pids.values())
        recent_pids = compute_patch_ids(["-n", "250", previous_tag])
        shipped_patch_ids.update(recent_pids.values())

    # 2c & 3a. Collect reverse backport trailers + scoped normalized subjects from
    #          diverged commits (HEAD..PREVIOUS_TAG) and the last release cycle.
    #          Reverse trailers catch fix-forward commits on master that were later
    #          cherry-picked onto a stable/X.Y maintenance branch (even if manually
    #          edited during conflict resolution so patch-IDs differ).
    diverged_commits = parse_commits([f"{head_ref}..{previous_tag}"])
    for c in diverged_commits:
        for src_sha in c["trailer_shas"]:
            resolved = resolve_commit(src_sha)
            if resolved:
                shipped_source_shas.add(resolved)
        if not c["is_revert"] and len(c["norm_subject"]) >= 6 and not NOISE_RE.match(c["subject"]):
            shipped_norm_subjects.add(c["norm_subject"])

    prev_prev_res = run_git(["describe", "--tags", "--abbrev=0", f"{previous_tag}^"])
    if prev_prev_res.returncode == 0 and prev_prev_res.stdout.strip():
        prev_window_args = [f"{prev_prev_res.stdout.strip()}..{previous_tag}"]
    else:
        prev_window_args = ["-n", "100", previous_tag]
    for c in parse_commits(prev_window_args):
        for src_sha in c["trailer_shas"]:
            resolved = resolve_commit(src_sha)
            if resolved:
                shipped_source_shas.add(resolved)
        if not c["is_revert"] and len(c["norm_subject"]) >= 6 and not NOISE_RE.match(c["subject"]):
            shipped_norm_subjects.add(c["norm_subject"])
else:
    candidate_patch_ids = compute_patch_ids([commit_range])

# ── Pass 1: Filter noise & commits already shipped in PREVIOUS_TAG ────────────
surviving = []
for idx, c in enumerate(candidates):
    c["orig_index"] = idx
    c["patch_id"] = candidate_patch_ids.get(c["full_hash"], "")

    if NOISE_RE.match(c["subject"]):
        continue

    if previous_tag:
        # Layer 1: git cherry or patch-id match in PREVIOUS_TAG
        if c["full_hash"] in shipped_shas_by_cherry:
            continue
        if c["patch_id"] and c["patch_id"] in shipped_patch_ids:
            continue

        # Layer 2a: cherry-pick / backport trailer pointing to ancestor of PREVIOUS_TAG
        shipped_by_trailer = False
        for src_sha in c["trailer_shas"]:
            if is_ancestor(src_sha, previous_tag):
                shipped_by_trailer = True
                break
        if shipped_by_trailer:
            continue

        # Layer 2c: reverse trailer — a shipped commit in PREVIOUS_TAG (e.g. on stable/X.Y)
        #           explicitly records that it was cherry-picked / backported from this commit
        if c["full_hash"] in shipped_source_shas:
            continue

        # Layer 3a: scoped normalized subject match against diverged/recent PREVIOUS_TAG commits
        if not c["is_revert"] and len(c["norm_subject"]) >= 6 and c["norm_subject"] in shipped_norm_subjects:
            continue

    surviving.append(c)

# ── Pass 2: In-range deduplication (e.g. #875 on master + #876 backport on beta) ──
surviving_by_sha = {c["full_hash"]: c for c in surviving}

# Layer 2b: Drop backport copy when its trailer source commit is ALSO in surviving range
dropped_in_range = set()
for c in surviving:
    for src_sha in c["trailer_shas"]:
        resolved = resolve_commit(src_sha)
        if resolved and resolved != c["full_hash"] and resolved in surviving_by_sha:
            dropped_in_range.add(c["full_hash"])
            break

surviving = [c for c in surviving if c["full_hash"] not in dropped_in_range]


def winner_rank(c):
    """Lower tuple wins when deduplicating equivalent commits inside the same release."""
    pr_count = len(PR_SUFFIX_COUNT_RE.findall(c["subject"]))
    return (
        1 if c["is_bot"] else 0,            # Prefer human author over bot backport
        1 if c["trailer_shas"] else 0,      # Prefer original commit over cherry-pick
        pr_count,                           # Prefer (#875) over (#875) (#876)
        -c["orig_index"],                   # Prefer earlier original commit (larger index in newest-first log)
    )


# Layer 3b: Deduplicate remaining in-range duplicates by patch_id or normalized subject
best_by_pid = {}
best_by_subj = {}
for c in surviving:
    pid = c["patch_id"]
    if pid:
        prev = best_by_pid.get(pid)
        if prev is None or winner_rank(c) < winner_rank(prev):
            best_by_pid[pid] = c
    if not c["is_revert"] and len(c["norm_subject"]) >= 6:
        ns = c["norm_subject"]
        prev = best_by_subj.get(ns)
        if prev is None or winner_rank(c) < winner_rank(prev):
            best_by_subj[ns] = c

deduped = []
for c in surviving:
    pid = c["patch_id"]
    if pid and best_by_pid[pid]["full_hash"] != c["full_hash"]:
        continue
    if not c["is_revert"] and len(c["norm_subject"]) >= 6:
        if best_by_subj[c["norm_subject"]]["full_hash"] != c["full_hash"]:
            continue
    deduped.append(c)

# ── Pass 3: Categorize commits ────────────────────────────────────────────────
breaking = []
features = []
fixes = []
chores = []
included_commits = []

for c in deduped:
    subj = c["subject"]
    body = c["body"]
    h = c["short_hash"]

    m_brk = BREAKING_SUBJ_RE.match(subj)
    if m_brk:
        breaking.append(f"{m_brk.group(1)} ({h})")
        included_commits.append(c)
        continue

    m_type = TYPE_RE.match(subj)
    if m_type:
        ctype, _scope, bang, desc = m_type.groups()
        if bang or BREAKING_BODY_RE.search(body):
            breaking.append(f"{desc} ({h})")
            included_commits.append(c)
            continue
        if ctype == "feat":
            features.append(f"{desc} ({h})")
            included_commits.append(c)
        elif ctype == "fix":
            fixes.append(f"{desc} ({h})")
            included_commits.append(c)
        elif ctype in {"chore", "refactor", "perf", "style", "ci", "docs", "build"}:
            chores.append(f"{subj} ({h})")
            included_commits.append(c)

# ── Pass 4: Collect Contributors strictly from included commits ───────────────
def extract_coauthor_handles(body: str):
    handles = []
    for co_m in COAUTHOR_RE.finditer(body):
        co_name = (co_m.group(1) or "").strip()
        co_email = (co_m.group(2) or "").strip()
        if is_bot_identity(co_name, co_email):
            continue
        m_gh = GH_NOREPLY_RE.match(co_email)
        if m_gh:
            handles.append(m_gh.group(1).strip())
        elif co_name:
            handles.append(co_name)
    return handles


def collect_contributors(commits_list):
    if not commits_list:
        return []

    gh_repo = os.environ.get("GITHUB_REPOSITORY", "").strip()
    gh_token = (os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or "").strip()
    sha_to_login = {}

    if gh_repo and gh_token and shutil.which("gh"):
        env = dict(os.environ, GH_TOKEN=gh_token)
        api_endpoint = (
            f"repos/{gh_repo}/compare/{previous_tag}...{head_ref}"
            if previous_tag
            else f"repos/{gh_repo}/commits?sha={head_ref}&per_page=100"
        )
        res = subprocess.run(
            ["gh", "api", api_endpoint],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
            env=env,
        )
        if res.returncode == 0 and res.stdout.strip():
            try:
                payload = json.loads(res.stdout)
                items = payload.get("commits", []) if isinstance(payload, dict) else payload
                for item in items or []:
                    sha = item.get("sha")
                    author = item.get("author") or {}
                    login = (author.get("login") or "").strip()
                    if sha and login:
                        sha_to_login[sha] = login
            except json.JSONDecodeError:
                pass

    handles = set()
    for c in commits_list:
        login = sha_to_login.get(c["full_hash"], "")
        if login:
            if not is_bot_identity(login):
                handles.add(login)
            else:
                handles.update(extract_coauthor_handles(c["body"]))
            continue

        if not c["is_bot"]:
            m_gh = GH_NOREPLY_RE.match(c["author_email"])
            if m_gh:
                handles.add(m_gh.group(1).strip())
            elif c["author_name"]:
                handles.add(c["author_name"])
        else:
            handles.update(extract_coauthor_handles(c["body"]))

    return [f"- @{name}" for name in sorted(handles, key=str.lower)]


# Build final Markdown output
sections = []
if breaking:
    sections.append("### Breaking Changes\n" + "\n".join(f"- {x}" for x in breaking))
if features:
    sections.append("### Features\n" + "\n".join(f"- {x}" for x in features))
if fixes:
    sections.append("### Bug Fixes\n" + "\n".join(f"- {x}" for x in fixes))
if chores:
    sections.append("### Chore\n" + "\n".join(f"- {x}" for x in chores))

if sections:
    contributors = collect_contributors(included_commits)
    if contributors:
        sections.append("### Contributors\n" + "\n".join(contributors))
    print("\n\n".join(sections))
else:
    # Fallback when no conventional commits matched (fixes Bash subshell bug)
    fallback_lines = [f"- {c['subject']} ({c['short_hash']})" for c in deduped]
    if fallback_lines:
        print("### Changes\n" + "\n".join(fallback_lines))
    else:
        print("### Changes\n- Maintenance and internal updates")
PY
