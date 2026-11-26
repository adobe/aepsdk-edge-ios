#!/bin/bash
#
# Copyright 2025 Adobe. All rights reserved.
# This file is licensed to you under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License. You may obtain a copy
# of the License at http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software distributed under
# the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR REPRESENTATIONS
# OF ANY KIND, either express or implied. See the License for the specific language
# governing permissions and limitations under the License.
#
# Guards the test setup:
#   1. The shipped package (Package.swift) never depends on AEPTestUtils or exposes test targets.
#   2. SDK sources never import test-only modules.
#   3. Every test source file is a member of the SPM test project (and every member exists).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PBXPROJ="TestApps/AEPEdgeSPMTests/AEPEdgeSPMTests.xcodeproj/project.pbxproj"
FAILED=0
fail() { echo "error: $*"; FAILED=1; }

echo "== 1. Package.swift must not reference test utilities"
DUMP="$(swift package dump-package)"
if echo "$DUMP" | grep -qiE 'testutils|"type" : "test"'; then
  fail "Package.swift references AEPTestUtils or declares test targets"
fi
PRODUCTS="$(echo "$DUMP" | python3 -c 'import json,sys; print(" ".join(sorted(p["name"] for p in json.load(sys.stdin)["products"])))')"
if [ "$PRODUCTS" != "AEPEdge" ]; then
  fail "unexpected products: $PRODUCTS"
fi

echo "== 2. SDK sources must not import test-only modules"
if grep -rnE '^\s*(@testable\s+)?import\s+(XCTest|AEPTestUtils)\b' Sources; then
  fail "SDK sources import a test-only module"
fi

echo "== 3. Test project membership"
plutil -convert json -o - "$PBXPROJ" | python3 -c '
import json, os, sys, glob
objs = json.load(sys.stdin)["objects"]
parent = {}
for k, v in objs.items():
    for c in v.get("children", []):
        parent[c] = k
def full_path(k):
    parts = []
    while k in objs:
        v = objs[k]
        if v.get("path"):
            parts.append(v["path"])
        if v.get("sourceTree") not in (None, "<group>"):
            break
        k = parent.get(k)
    return os.path.normpath(os.path.join("TestApps/AEPEdgeSPMTests", *reversed(parts)))
members = {full_path(k) for k, v in objs.items() if v.get("isa") == "PBXFileReference" and v.get("lastKnownFileType") != "wrapper.cfbundle" and "explicitFileType" not in v}
expected = set(glob.glob("Tests/**/*.swift", recursive=True))
bad = 0
for f in sorted(expected - members):
    print("error: not in test project:", f); bad = 1
for f in sorted(m for m in members if not os.path.exists(m)):
    print("error: test project references missing file:", f); bad = 1
print("checked %d test sources, %d project file references" % (len(expected), len(members)))
sys.exit(bad)
' || FAILED=1

if [ "$FAILED" -ne 0 ]; then
  echo "check-test-setup: FAILED"
  exit 1
fi
echo "check-test-setup: OK"
