//
//  CITestGate.swift
//  SnapzyTests
//
//  Shared gate for interaction / nondeterministic tests. Tests that exercise
//  real UI surfaces (NSSavePanel, NSPasteboard, drag-to-app), async ML/OCR
//  pipelines, GPU rendering, or window lifecycle call `try skipIfRunningInCI()`
//  as their FIRST line so CI runs stay deterministic while the tests remain
//  runnable locally.
//
//  NOTE ON CI SKIPPING: `xcodebuild test` does NOT forward the shell's `CI` /
//  `GITHUB_ACTIONS` env vars to the separate XCTest host process. CI therefore
//  sets `TEST_RUNNER_CI=1` (.github/workflows/ci.yml, scripts/run-tests.sh):
//  xcodebuild strips the `TEST_RUNNER_` prefix and sets `CI=1` in the host, so
//  this gate trips there. Tests that crash or hang before reaching this call
//  (class-level setup, host aborts) still belong in the `SNAPZY_CI_SKIP_TESTS`
//  list in ci.yml.

import XCTest

extension XCTestCase {
  /// Skip the calling test when running under CI. Interaction / nondeterministic
  /// tests must call this as their first statement.
  func skipIfRunningInCI(
    _ message: String = "interaction/nondeterministic test skipped in CI",
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let environment = ProcessInfo.processInfo.environment
    let isRunningInCI = environment["CI"] != nil || environment["GITHUB_ACTIONS"] != nil
    try XCTSkipIf(isRunningInCI, message, file: file, line: line)
  }
}
