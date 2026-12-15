# Contributing to Snapzy

Thanks for contributing to Snapzy.

Snapzy is an open-source native macOS screenshot and screen recording app built with SwiftUI and ScreenCaptureKit. This guide keeps contributions aligned with the current project workflow and structure.

## Ways to contribute

- Report bugs
- Propose features or UX improvements
- Improve documentation
- Submit code fixes or new features
- Help test changes on macOS

## Before you start

- Search existing issues and pull requests before opening a new one.
- For larger changes, open an issue first so the approach can be discussed before implementation.
- Keep contributions focused. Small, reviewable pull requests move faster than broad refactors.

## Development setup

Use [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for local setup, cloning, opening the Xcode project, and running a debug build.

If you need archive, export, or DMG packaging commands, see [docs/BUILD.md](docs/BUILD.md).

## Project conventions

Snapzy uses a feature-based structure with limited nesting.

- Keep primary feature entry points at the root of each feature folder.
- Use `Components`, `Managers`, `Services`, and `Models` only when needed.
- Prefer colocating feature-specific logic with the feature.
- Avoid unrelated renames or directory reshuffles in the same pull request.

See [docs/STRUCTURE.md](docs/STRUCTURE.md) for the current architecture guidance.

## Choose a branch

**Target `master` for all regular pull requests** (GitHub's default branch). Snapzy uses a trunk-based release model:

| Branch | Purpose | Examples |
| --- | --- | --- |
| `master` | Primary development trunk (beta releases and next minor/major promotion) | New features, refactors, UI improvements, docs, bug fixes |
| `stable/X.Y` | Short-lived maintenance branch for the current stable minor line (e.g. `stable/2.3`) | Urgent hotfixes backported from `master` (or stable-only patches if the subsystem was rewritten on `master`) |

Always fix bugs on `master` first ("fix-forward") so beta and upcoming releases never regress. Mention in your PR description if the fix should also ship as a stable patch — maintainers will apply the `backport:stable/X.Y` label to cherry-pick it onto the active maintenance branch automatically.

The [release workflow](docs/RELEASES.md#branch-model) creates temporary `release/v*` branches for version bumps and release notes. Leave those branches to the workflow.

## Contribution workflow

After [cloning Snapzy](docs/DEVELOPMENT.md#clone-the-repository), create a short-lived branch from `master`:

```bash
git fetch origin
git switch --no-track -c feat/annotation-shortcut origin/master
```

If `origin` points to your fork, use the remote for `duongductrong/Snapzy` (usually `upstream`) and push your branch to your fork.

1. Make one focused change and update any affected documentation.
2. Validate the change locally and push your branch.
3. Open a pull request against `master` in `duongductrong/Snapzy` with clear context and test notes.
4. Check **Files changed** for unrelated changes. If a fix needs backporting to `stable/X.Y`, keep it atomic (do not mix unrelated refactors) and add a unit test reproducing the bug.

## Coding guidelines

- Follow the existing Swift and SwiftUI style already used in the repository.
- Prefer clear, descriptive type and file names.
- Keep changes scoped to the problem being solved.
- Add comments only when the intent is not obvious from the code.
- Preserve existing user-facing behavior unless the pull request explicitly changes it.

## Validation

Before opening a pull request, verify the following:

- The project builds successfully in Xcode or via `xcodebuild`
- The affected feature works as expected on macOS
- Permission-sensitive flows are tested when relevant, especially screen recording
- New UI behavior includes screenshots or recordings in the pull request when helpful

If your change affects capture, recording, annotation, export, onboarding, or updates, include manual test steps in the pull request description.

## Pull request checklist

- Confirm the PR base matches the [branch you chose](#choose-a-branch)
- Describe what changed and why
- Link the related issue when one exists
- Keep the pull request focused and reviewable
- Include screenshots or short recordings for UI changes
- Note any follow-up work or known limitations
- Confirm how you tested the change

## Commit messages

Use short, imperative commit messages. Prefixes such as `feat:`, `fix:`, `docs:`, `refactor:`, and `chore:` are preferred when they fit the change.

Examples:

- `fix: prevent duplicate quick access panels`
- `docs: update local build instructions`
- `chore: clean up release workflow notes`

## Reporting bugs

When filing a bug report, include:

- macOS version
- Snapzy version or commit SHA
- Steps to reproduce
- Expected behavior
- Actual behavior
- Screenshots or screen recordings if relevant

## Security issues

Please do not report security vulnerabilities in public issues. Contact the repository maintainer privately through GitHub first so the issue can be handled responsibly.
