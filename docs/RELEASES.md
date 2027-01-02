# Snapzy Release Workflow

Maintainers can jump to the [release branches and workflows](#branch-model). Contributors can use the [PR branch guide](../CONTRIBUTING.md#choose-a-branch).

## Prerequisites

1. EdDSA private key for Sparkle (`SPARKLE_PRIVATE_KEY` secret)
2. One of the following signing strategies (in priority order):

| Strategy | Required Secrets | Notarization |
|----------|-----------------|--------------|
| Developer ID | `DEVELOPER_ID_P12`, `DEVELOPER_ID_PASSWORD` | Yes (with `APPLE_ID`, `APPLE_ID_PASSWORD`, `APPLE_TEAM_ID`) |
| Self-signed cert | `SELF_SIGNED_CERT_P12`, `SELF_SIGNED_CERT_PASSWORD` | No |
| Ad-hoc | `ALLOW_ADHOC_RELEASE=true` (repo variable) | No |

## CI Build & Signing Architecture

`Release Publish` runs as a three-stage pipeline on standard GitHub-hosted runners (`ubuntu-latest` and `macos-15`):

```
resolve (ubuntu-latest)
   ├── build [arm64]  (macos-15) ─┐
   └── build [x86_64] (macos-15) ─┴─▶ package-and-publish (macos-15)
```

1. **`resolve`**: validates the merged `release/v*` PR, channel/branch pairing, and build number against `origin/master:appcast.xml` via [`validate-build-number.sh`](../scripts/validate-build-number.sh) before allocating macOS runners.
2. **`build` (`arm64` ∥ `x86_64`)**: archives each architecture in parallel (`ARCHS=<arch> ONLY_ACTIVE_ARCH=NO`), checks architecture and [`check-runtime-weak-imports.sh`](../scripts/check-runtime-weak-imports.sh) (`#725`), logs Xcode timing and swap telemetry via [`summarize-xcode-build-timing.sh`](../scripts/summarize-xcode-build-timing.sh), and uploads a SHA-256 verified slice tarball (retained for 1 day for fast `Re-run failed jobs` recovery). The `arm64` slice also bundles the resolved Sparkle `sign_update` tool.
3. **`package-and-publish`**: verifies slice manifests and SHA-256 digests, merges both slices into a Universal `Snapzy.app` and Universal `dSYMs` via [`merge-universal-archive.sh`](../scripts/merge-universal-archive.sh) (enforcing directory/symlink/resource parity, `lipo -create` on all single-arch Mach-O binaries, and per-architecture `dwarfdump --uuid` parity against dSYMs), runs `#725` + native CLI smoke checks, signs, creates and notarizes the DMG, verifies the final mounted DMG, signs the DMG with Sparkle EdDSA **before** creating the GitHub Release, updates `appcast.xml` idempotently via [`update-appcast.sh`](../scripts/update-appcast.sh), commits release metadata, and uploads a `release-receipt` artifact.

The release workflow uses manual `codesign` for all signing strategies. The merged Universal bundle is signed component-by-component (inside-out for Sparkle framework, then `Contents/Helpers/snapzy`, then `Snapzy.app`).

- **Developer ID builds** use `--timestamp` (secure timestamp from Apple) and hardened runtime (`-o runtime`) — both required for notarization.
- **Self-signed and ad-hoc builds** use `--timestamp=none` (no Apple server access needed) but still enable hardened runtime.

## Release Steps

This section covers manual packaging and upload. For automated releases, follow the [branch model](#branch-model).

### 1. Build & Archive

```bash
# In Xcode:
# Product > Archive > Distribute App > Developer ID
# Wait for notarization to complete
```

### 2. Create Update Archive

```bash
# Navigate to exported app location
cd /path/to/exported

# Create ZIP archive (preserves code signature)
zip -r ~/Snapzy-Updates/Snapzy-X.Y.Z.zip Snapzy.app

# Optional: Create release notes HTML
cat > ~/Snapzy-Updates/Snapzy-X.Y.Z.html << 'EOF'
<html>
<body>
<h2>What's New in X.Y.Z</h2>
<ul>
  <li>Feature 1</li>
  <li>Bug fix 2</li>
</ul>
</body>
</html>
EOF
```

### 3. Generate Appcast

Preserve the existing stable and beta entries when updating the shared feed. Verify that every beta item has a `beta` channel tag before publishing.

```bash
# Locate Sparkle tools
SPARKLE_BIN=~/Library/Developer/Xcode/DerivedData/Snapzy-*/SourcePackages/artifacts/sparkle/Sparkle/bin

# Generate appcast (auto-signs and creates deltas)
$SPARKLE_BIN/generate_appcast ~/Snapzy-Updates

# Output:
# - appcast.xml (updated)
# - *.delta files (for incremental updates)
```

### 4. Upload to GitHub Releases

```bash
# Create and push tag
git tag -a vX.Y.Z -m "Version X.Y.Z"
git push origin vX.Y.Z

# Create release with assets
gh release create vX.Y.Z \
  ~/Snapzy-Updates/Snapzy-X.Y.Z.zip \
  ~/Snapzy-Updates/Snapzy-X.Y.Z.html \
  --title "Snapzy X.Y.Z" \
  --notes "See release notes for details"

# Upload appcast.xml to repo root or GitHub Pages
cp ~/Snapzy-Updates/appcast.xml ./appcast.xml
git add appcast.xml
git commit -m "chore: update appcast for vX.Y.Z"
git push
```

## Beta Channel

Snapzy ships two Sparkle update channels from a single `appcast.xml`:

- **Stable** (default): items with no channel tag. All users receive these.
- **Beta**: items tagged `<sparkle:channel>beta</sparkle:channel>`. Only users who opt in via **Settings → About → Update Channel → Beta** receive them (beta users also receive stable items).

The channel preference is stored in `updates.channel` (UserDefaults) and exported to `config.toml` under `[updates] channel`. `UpdaterManager.allowedChannels(for:)` returns `["beta"]` only when opted in.

### Branch Model

Snapzy uses a **trunk-based model with short-lived stable maintenance branches** (no long-lived `beta` branch):

| Branch | Lifecycle | What lands here | Allowed Release Prepare channel | Allowed bump types |
| --- | --- | --- | --- | --- |
| `master` | Permanent (default) | All features, refactors, docs, and bug fixes ("fix-forward") | `beta`, `stable` | `patch`, `minor`, `major` |
| `stable/X.Y` | Short-lived (lazy-created per minor line, retired after next minor ships) | P0/P1 fixes backported from `master` (or stable-only hotfixes) | `stable` only | `patch` only (enforced to match `X.Y.*`) |

- Release Prepare creates a temporary `release/vX.Y.Z` or `release/vX.Y.Z-beta.N` branch. Merging its PR triggers Release Publish. Merging a feature, fix, or backport PR alone does not publish a release.
- Both channels read [`master/appcast.xml`](https://raw.githubusercontent.com/duongductrong/Snapzy/master/appcast.xml).
- When `stable/X.Y` publishes a patch release, [`scripts/sync-stable-metadata-to-master.sh`](../scripts/sync-stable-metadata-to-master.sh) mirrors `appcast.xml` and the SemVer-ordered `CHANGELOG.md` entry onto `master`, and updates `Casks/snapzy.rb` + the `install.sh` URL in `README.md` only when that patch is the highest published stable version (never overwriting `master`'s feature documentation or downgrading a newer stable line).

### Versioning Scheme

| Release | Marketing version | Git tag | Build number (`sparkle:version`) |
|---------|------------------|---------|-------------------------------|
| Stable (`>= 2.4.0`) | `2.4.0`, `2.4.1`, … | `v2.4.0`, `v2.4.1` | `MAJOR * 10_000_000 + MINOR * 100_000 + PATCH * 1_000 + 999` (e.g. `20400999`, `20401999`) |
| Beta (`>= 2.4.0`) | `2.4.0-beta.2`, … | `v2.4.0-beta.N` | `MAJOR * 10_000_000 + MINOR * 100_000 + PATCH * 1_000 + N` (e.g. `20400002`, `20500001`) |
| Legacy `2.3.x` bridge | `2.3.1`, `2.3.2`, … | `v2.3.1`, `v2.3.2` | `255.<PATCH>` for stable (`255.1`), `255.<PATCH-1>.<N>` for beta (`255.0.1`) |

[`bump-version.sh`](../scripts/bump-version.sh) computes `CURRENT_PROJECT_VERSION` deterministically from the target semantic version (bounds: `MINOR <= 99`, `PATCH <= 99`, `1 <= N <= 998`). Because build numbers depend only on the target version rather than an independent per-branch counter, `master` (beta) and `stable/X.Y` (stable patches) can ship in parallel without ever colliding or inverting Sparkle's update order:

- Stable patches for an older line always rank below any active beta of the next line (`20401999 < 20500001`; and for legacy `2.3.x`, `255 < 255.1 < 255.2 < 256`), so beta users are never downgraded.
- Promoting a beta line to stable on `master` always ranks above every beta of that line (`20400002 < 20400999`), so beta users converge smoothly onto the promoted stable build.
- [`validate-build-number.sh`](../scripts/validate-build-number.sh) runs in both `Release Prepare` and `Release Publish` (and inside `update-appcast.sh`) against the live `master` `appcast.xml`, failing fast if any duplicate build number or SemVer/Sparkle ordering inversion is detected.

### Patching Stable (`stable/X.Y`)

1. If `stable/X.Y` does not exist yet (because `master` already moved on to the next beta line), create it lazily from the latest shipped `vX.Y.*` tag:
   ```bash
   ./scripts/cut-stable-branch.sh X.Y
   ```
2. **Fix-forward on `master` first:** merge a focused, atomic fix PR (ideally with a regression unit test) into `master`. This guarantees beta and future releases always carry the fix first.
3. Add the label **`backport:stable/X.Y`** to the PR (either before or after merging into `master`), or manually run **Actions → Backport to Stable**:
   - [`.github/workflows/backport-to-stable.yml`](../.github/workflows/backport-to-stable.yml) cherry-picks the merged commit onto `backport/pr-<N>-to-stable-X.Y`, verifies `stable/X.Y`'s `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` are unchanged, and opens a PR targeting `stable/X.Y`.
   - Wait for full `CI Build Check` (`checks`, `test`, `release-build`) to pass on `stable/X.Y` before merging — this guards against semantic conflicts.
   - Add label `release:stable` on urgent hotfix PRs if merging the backport PR into `stable/X.Y` should automatically dispatch **Release Prepare (`patch`, `stable`)**.
   - **Escape hatch (stable-only fix):** if the affected subsystem was rewritten on `master` so cherry-picking is impractical and `master` no longer has the bug, open a focused fix PR targeting `stable/X.Y` directly (include `Backported-from: <master_sha>` in the PR body if it mirrors a `master` fix). Because `stable/X.Y` is never merged back into `master`, this stays isolated and conflict-free.
4. Run **Actions → Release Prepare** on `stable/X.Y` with `stable` and `patch` (or push `release(patch): ...`). `Release Prepare` enforces `channel=stable`, `version_type=patch`, and `X.Y.*` line parity.
5. Merge the generated `release/vX.Y.Z` PR into `stable/X.Y`. `Release Publish` seeds `appcast.xml` from `origin/master`, publishes the signed/notarized DMG, commits metadata to `stable/X.Y`, and runs `sync-stable-metadata-to-master.sh` to mirror `appcast.xml`, `CHANGELOG.md`, and (when highest stable) `Casks/snapzy.rb` + `README.md` install URL onto `master`.

### Releasing a Beta (on `master`)

Choose one way to start Release Prepare on `master`:

- Run **Actions → Release Prepare** on `master` with `channel = beta` and a bump type (`patch`, `minor`, or `major`). The first beta starts a new version line. Subsequent betas increment `N` from existing `vX.Y.Z-beta.*` tags unless the bump type starts a higher version line (e.g. from `2.4.0-beta.2`, choose `patch` or `minor` for `2.4.0-beta.3`, or `major` for `3.0.0-beta.1`).
- Push a commit to `master` titled `release(minor-beta): ...` (also `patch-beta`, `major-beta`).

Review the build number and merge the generated `release/vX.Y.Z-beta.N` PR into `master`. The publish pipeline performs these steps:

- Build, sign, and notarize the DMG exactly like stable
- Create the GitHub Release with **prerelease = true** (the "latest" pointer stays on stable)
- Add a `<sparkle:channel>beta</sparkle:channel>` item to `appcast.xml`
- **Skip** Homebrew cask, README install-URL, and `docs/*.md` version-stamp updates
- Send the Discord notification prefixed with `[Beta]`
- Commit only `appcast.xml` to `master` (`chore: update appcast for vX.Y.Z-beta.N`)

> **Note:** merge or close an open release PR before dispatching the next one — two open prepare runs bump from the same pbxproj state and would collide.

### Promoting a Beta to Stable (In-Place on `master`)

Promotion happens directly on `master` with **zero branch merges and zero metadata conflicts** (it still requires a fresh stable build because the signed binary embeds the version string):

1. Verify both runtime upgrade paths before promoting:
   - **Stable → Stable** (e.g. `2.3.x → 2.4.0`): verify `UserDefaults`, `config.toml`, SQLite/history, and new project migrations on a clean install of the previous stable release.
   - **Beta → Stable** (e.g. `2.4.0-beta.N → 2.4.0`): verify migrations are idempotent and Sparkle offers `2.4.0` (`20400999 > 2040000N`).
2. Run **Actions → Release Prepare** on `master` with `stable` and `patch`. For a beta version, this strips the `-beta.N` suffix and keeps the tested base version (e.g. `2.4.0-beta.2` becomes `2.4.0`).
   - *(Optional edge case: if `master` already contains post-`2.4.0` features you want to hold for `2.5.0`, cut `stable/2.4` from the RC commit first and release `2.4.0` from there.)*
3. Review the `release/vX.Y.Z` PR into `master` — `Release Prepare` picks the highest stable tag `< X.Y.Z` across all branches (including patches shipped on `stable/2.3`), and `generate-changelog.sh` automatically deduplicates fixes already shipped on `stable/X.Y` via patch-ID, reverse `Backported-from:` trailers, and normalized subjects. Merge.
4. The publish pipeline runs the full stable path: `prerelease = false`, untagged appcast item, Homebrew cask + README install URL + docs version stamps updated, Discord notify without `[Beta]`. When the app contains `Contents/Helpers/snapzy` and the cask has no `binary` stanza yet, the cask step adds `binary "#{appdir}/Snapzy.app/Contents/Helpers/snapzy"` so Homebrew links the [`snapzy` command](CLI.md).
5. Verify a beta-channel install is offered `X.Y.Z` (its build number is higher than every beta).
6. Once the new stable line is healthy, retire (delete) the previous `stable/<prev>` maintenance branch — it never needs to be merged back into `master`.

> **Breaking changes:** commits titled `BREAKING CHANGE: …`, `type!: …` / `type(scope)!: …`, or carrying a `BREAKING CHANGE:` footer are listed in a `### Breaking Changes` section at the top of the generated changelog. Commits are classified on their subject line only.
>
> **Changelog folding:** the stable entry is the single source of truth for the whole beta cycle. `generate-changelog.sh` filters release-automation commits (`chore: bump version …`, `chore: update appcast …`, `chore: release v…`, `chore: sync release metadata …`) out of every generated changelog, and `update-changelog.sh` removes the `## [X.Y.Z-beta.N]` sections of the same base version from `CHANGELOG.md` when the stable `X.Y.Z` entry is prepended — beta entries never appear alongside their stable promotion. Beta entries of abandoned lines (different base version) are left untouched.
>
> **Changelog deduplication:** `generate-changelog.sh` deduplicates across merge commits, rebase-and-merge, cherry-pick backports (both `master → stable/X.Y` and legacy `master → beta`), and rebased branches using four layers: (1) patch-ID matching (`git cherry` and `git patch-id --stable`) against the previous tag's diverged/recent window, (2) bidirectional `(cherry picked from commit …)` / `Backported-from:` trailer tracking (forward from candidate to `PREVIOUS_TAG`, in-range, and reverse from diverged `stable/X.Y` commits back to their `master` origin), (3) scoped normalized-subject deduplication (preferring the canonical human commit over bot backports while never suppressing `Revert` commits), and (4) `### Contributors` attribution restricted strictly to surviving non-bot changelog commits (resolving human `Co-authored-by:` handles when needed).

### Switching Back from Beta (Downgrade Policy)

Sparkle never offers a lower build than the one installed, so switching the channel back to Stable does **not** downgrade:

- **Supported path (default):** the beta build stays installed until the next stable release ships with a higher build number — the promotion flow guarantees this. The About-tab warning communicates it.
- **Manual immediate downgrade:** quit Snapzy, download the latest stable DMG from [GitHub Releases](https://github.com/duongductrong/Snapzy/releases), and replace the app in `/Applications`. Caveat: beta builds may have migrated preferences/data formats; going backwards is unsupported. Recommend exporting the TOML config before joining the beta.
- Avoid inflating the build number of an older stable release. Sparkle could offer it to users already running a beta of the next version.

### Prerequisites & Process Notes

- The first beta must not ship before the app release containing the channel picker (users need the UI to opt in).
- Don't leave a beta line dangling: promote or supersede betas promptly so beta users converge back onto stable.
- Abandoned beta lines (e.g. `1.29.0` never promoted, jump to `1.30.0`) are fine — items stay as prereleases; optionally clean them from `appcast.xml` later.

## Key Management

### Backup Private Key
```bash
$SPARKLE_BIN/generate_keys -x sparkle_private_key.pem
# Store securely (password manager, encrypted backup)
# NEVER commit to git!
```

### Restore on New Machine
```bash
$SPARKLE_BIN/generate_keys -f sparkle_private_key.pem
```

### View Public Key
```bash
$SPARKLE_BIN/generate_keys -p
```

## SUFeedURL Configuration

Current URL in Info.plist:
```
https://raw.githubusercontent.com/duongductrong/Snapzy/master/appcast.xml
```

Update this value in `Snapzy/Resources/Info.plist` if your release repository changes.

## Testing Updates

```bash
# Clear last check time to force update check
defaults delete com.trongduong.snapzy SULastCheckTime

# Run app and click "Check for Updates..."
```

## Distribution Tiers

### Developer ID (recommended)
- Signed with Apple Developer ID certificate
- Hardened runtime enabled
- Notarized by Apple (if credentials configured)
- Users can install without Gatekeeper warnings

### Self-signed Certificate
- Preserves TCC permissions across Sparkle updates
- Not notarized — users must right-click > Open on first launch
- Move the app to `/Applications` before first launch

### Ad-hoc (emergency fallback)
- Requires `ALLOW_ADHOC_RELEASE=true` repository variable
- TCC permissions and Keychain trust lost after every update
- Not suitable for regular distribution

## Release Notifications

Release notifications are handled by a **separate workflow** (`release-notify.yml`) that triggers automatically after `release-publish.yml` completes successfully. This keeps the publish workflow focused on build/sign/release, and makes it easy to add new notification channels.

**Architecture:**

```
release-publish.yml (resolve → parallel arm64/x86_64 build → merge/sign/release + receipt)
        ↓ workflow_run trigger
release-notify.yml
  ├── prepare  (read release-receipt artifact → fetch exact tag from GitHub API; fallback to latest)
  ├── discord  (parallel)
  ├── alook    (parallel)
  ├── slack    (parallel, add when needed)
  └── telegram (parallel, add when needed)
```

### Discord

#### 1. Create a Discord Webhook

1. Open your Discord server
2. Go to **Server Settings → Integrations → Webhooks**
3. Click **New Webhook**
4. Choose the target channel for release announcements
5. (Optional) Set the webhook name (e.g., "Snapzy Releases") and avatar
6. Click **Copy Webhook URL** — it looks like:
   ```
   https://discord.com/api/webhooks/123456789012345678/abcdefg...
   ```

#### 2. Add the Secret to GitHub

1. Go to your GitHub repository → **Settings → Secrets and variables → Actions**
2. Click **New repository secret**
3. Name: `DISCORD_WEBHOOK_URL`
4. Value: paste the webhook URL from step 1
5. Click **Add secret**

#### What Gets Posted

Each release notification includes:
- **Title**: version number with link to the GitHub release page
- **Body**: full changelog from `CHANGELOG.md` (features, bug fixes, etc.)
- **Quick links**: DMG download and release page
- **Timestamp**: when the release was published

If `DISCORD_WEBHOOK_URL` is not configured, the job is silently skipped — no failures.

### Alook

Posts to an [Alook](https://alook.ai) channel through the `@alook/daemon` CLI. It needs no agent or paired computer.

#### 1. Create an Access Code

1. In Alook, go to **Settings → Automation** and create an access code
2. Enable only **Send messages**, turn off the read permissions, and set a low hourly limit
3. Choose an expiry and copy the code; it is shown only once. The code must still be valid at the next release, so the 24-hour default is too short. Use 30 days and replace it on time, or no expiry if you accept the higher risk from a leak

> **Warning:** An access code is not limited to one channel. Anyone who has it can send messages as you anywhere you can post, including DMs. If it leaks, delete it in **Settings → Automation**.

#### 2. Configure GitHub

In **Settings → Secrets and variables → Actions**, add:

| Type | Name | Value |
| --- | --- | --- |
| Secret | `ALOOK_ACCESS_CODE` | The access code (`aac_…`) |
| Variable | `ALOOK_RELEASE_CHANNEL` | The channel reference, e.g. `/snapzy#1234/releases` |

#### What Gets Posted

The version, release notes, and links to the DMG and release page, sent from the account that created the code. Notes over Alook's 4,000-character limit are cut at a line break and link to the full release notes.

If either value is missing, the job is skipped. A failed send logs a warning, and no error in this job fails the workflow. It is not retried, because the message may already have been delivered.

The CLI version is pinned in `ALOOK_CLI_VERSION`. Review the release before updating it.

### Adding a New Channel

To add a notification channel (e.g., Slack, Telegram):

1. Open `.github/workflows/release-notify.yml`
2. Add a new job that depends on `prepare`
3. Use `${{ needs.prepare.outputs.version }}`, `.release_url`, `.download_url`, and `.body` for release data
4. Add the required secrets (e.g., `SLACK_WEBHOOK_URL`) to GitHub repository settings

See the commented examples at the bottom of `release-notify.yml`.

## Troubleshooting

1. **Button always disabled**: Check Info.plist has SUFeedURL and SUPublicEDKey
2. **Signature errors**: Ensure private key matches public key in app
3. **No updates found**: Verify appcast.xml sparkle:version > current CFBundleVersion
4. **Notification not sent**: Verify the channel secret (e.g., `DISCORD_WEBHOOK_URL`) is set correctly in GitHub repository settings. For Alook, also check that the access code has not expired. Check the `release-notify` workflow run logs for HTTP status warnings.
5. **Notarization rejected**: Check the notarization log in the GitHub Actions output (printed automatically on failure). Common causes:
   - Missing hardened runtime (`flags=` line doesn't show `runtime`)
   - Missing secure timestamp (`--timestamp=none` was used)
   - `com.apple.security.get-task-allow` entitlement present in release build
6. **Notarization timeout**: Apple service can be slow. The workflow uses a 15-minute timeout. If consistently timing out, check DMG size and Apple system status.
7. **Stapling failed**: Ensure the DMG was notarized successfully first. `stapler staple` only works after Apple issues a ticket.
