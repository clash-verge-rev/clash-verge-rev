#!/usr/bin/env python3
"""Generate an executable test runner for the XCTest shim.

Usage: gen_runner.py <tests-directory> <output-file>
"""
import glob
import os
import re
import sys

tests_dir = sys.argv[1]
output = sys.argv[2]

classes = []  # (name, is_main_actor)
tests = []    # (class_name, method, is_async, is_throws, is_main_actor)
current = None

for path in sorted(glob.glob(os.path.join(tests_dir, "*.swift"))):
    pending_main_actor = False
    for line in open(path, encoding="utf-8"):
        stripped = line.strip()
        if stripped.startswith("@MainActor"):
            pending_main_actor = True
        m = re.match(r"\s*(?:final\s+|public\s+|private\s+|internal\s+)*class\s+(\w+)\s*:\s*XCTestCase\b", line)
        if m:
            current = (m.group(1), pending_main_actor or "@MainActor" in line)
            classes.append(current)
            pending_main_actor = False
            continue
        if current is not None and line.startswith("}"):
            current = None
            continue
        if current is None:
            if not stripped.startswith("@"):
                pending_main_actor = pending_main_actor and stripped == ""
            continue
        m = re.match(r"\s*(?:@MainActor\s+)?func\s+(test\w+)\s*\(\s*\)\s*(async\s+)?(throws\s+)?\{?", line)
        if not m:
            continue
        method = m.group(1)
        is_async = bool(m.group(2))
        is_throws = bool(m.group(3))
        tests.append((current[0], method, is_async, is_throws, current[1]))

lines = [
    "import Foundation",
    "import XCTest",
    "import ClashVergeCore",
    "",
    "@main",
    "struct TestRunner {",
    "    @MainActor static func main() async {",
    "        var total = 0",
    "        var failed = 0",
    "        var skipped = 0",
    "        func runOne(_ name: String, _ body: @MainActor () async -> Void) async {",
    "            let before = testFailureCount()",
    "            let skipBefore = FailureRecorder.shared.skipTotal",
    "            await body()",
    "            let after = testFailureCount()",
    "            let skipAfter = FailureRecorder.shared.skipTotal",
    "            total += 1",
    "            if skipAfter > skipBefore { skipped += 1; print(\"  SKIP \\(name)\") }",
    "            else if after == before { print(\"  PASS \\(name)\") }",
    "            else { failed += 1; print(\"  FAIL \\(name) (\\(after - before) failure(s))\") }",
    "        }",
]

for cls, method, is_async, is_throws, _ in tests:
    prefix = ""
    if is_throws:
        prefix += "try "
    if is_async:
        prefix += "await "
    lines += [
        f"        await runOne(\"{cls}.{method}\") {{",
        f"            let t = {cls}()",
        "            do {",
        "                try t.setUpWithError()",
        "                t.setUp()",
        "            } catch is XCTSkip {",
        "                FailureRecorder.shared.recordSkip(\"skipped in setUp\")",
        "                return",
        "            } catch { recordTestFailure(\"Uncaught error in setUp: \\(error)\") }",
        "            do {",
        f"                {prefix}t.{method}()",
        "            } catch is XCTSkip {",
        "                FailureRecorder.shared.recordSkip(\"skipped\")",
        "            } catch { recordTestFailure(\"Uncaught error in \\(error)\") }",
        "            t.tearDown()",
        "            try? t.tearDownWithError()",
        "        }",
    ]

lines += [
    "        print(\"\\n\\(total - failed - skipped)/\\(total) tests passed\\(skipped > 0 ? \" (\\(skipped) skipped)\" : \"\")\")",
    "        exit(failed == 0 ? 0 : 1)",
    "    }",
    "}",
    "",
    "// Touch referenced classes so the compiler never warns about unused types.",
    "let _allTestClasses: [AnyClass] = [" + ", ".join(f"{c[0]}.self" for c in classes) + "]",
]

with open(output, "w", encoding="utf-8") as handle:
    handle.write("\n".join(lines) + "\n")

print(f"Generated runner with {len(tests)} tests in {len(classes)} classes")
