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

**Use `beta` for most pull requests.** GitHub defaults to `master`, so check the **base** branch before you submit. Start your work from the same branch you plan to target.

| Start from and target | Purpose | Examples |
| --- | --- | --- |
| `beta` | Development and testing for the next release | New features, refactors, UI improvements, fixes for beta-only bugs |
| `master` | Maintenance of the current stable release | A focused fix for a crash or regression in the published app |

For documentation, target the branch that contains the behavior you describe. If a bug needs a stable patch and also affects `beta`, open one PR against `master` and mention both versions. Maintainers will bring the fix into `beta`.

Maintainers merge tested changes from `beta` into `master` when the next stable release is ready. The [release workflow](docs/RELEASES.md#branch-model) creates temporary `release/v*` branches for version bumps and release notes. Leave those branches to the workflow.

## Contribution workflow

After [cloning Snapzy](docs/DEVELOPMENT.md#clone-the-repository), create a short-lived branch for your change. This example starts a new feature from `beta`.

```bash
git fetch origin
git switch --no-track -c feat/annotation-shortcut origin/beta
```

For a stable fix, use `git switch --no-track -c fix/capture-crash origin/master` instead. If `origin` points to your fork, use the remote for `duongductrong/Snapzy` (usually `upstream`) in both commands and push your branch to your fork.

1. Make one focused change and update any affected documentation.
2. Validate the change locally and push your branch.
3. Open a pull request in `duongductrong/Snapzy` with clear context and test notes.
4. Check **Files changed** for unrelated changes. If a stable fix brings in beta features, create a clean branch from `master` and apply just the fix there.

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
