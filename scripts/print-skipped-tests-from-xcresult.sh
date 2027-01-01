#!/bin/bash
# Print every skipped test in an .xcresult bundle with its skip reason.
# The plain xcodebuild log names skipped tests but drops the XCTSkip message.
#
# Usage: ./scripts/print-skipped-tests-from-xcresult.sh build/ci-test.xcresult

set -euo pipefail

RESULT_BUNDLE="${1:?usage: $0 <path.xcresult>}"

xcrun xcresulttool get test-results tests --path "$RESULT_BUNDLE" | python3 -I -c '
import json, sys

def walk(node, found):
    if node.get("nodeType") == "Test Case" and node.get("result") == "Skipped":
        reasons = [c.get("name", "") for c in node.get("children", [])]
        found.append((node.get("nodeIdentifier", node.get("name", "?")), "; ".join(r for r in reasons if r)))
    for child in node.get("children", []):
        walk(child, found)

found = []
for root in json.load(sys.stdin).get("testNodes", []):
    walk(root, found)
for identifier, reason in found:
    print(identifier + ": " + (reason or "(no reason)"))
print(f"{len(found)} skipped test(s)")
'
