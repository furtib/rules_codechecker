#!/bin/bash
# Demo: self-contained CodeChecker results with the bundled standalone
# CodeChecker (codechecker/dist), for both the normal and the per-file rule.
#
#   1. (Re)builds the bundled CodeChecker if needed (codechecker/package.sh)
#   2. Builds //test/unit/basic:basic_codechecker and :basic_per_file
#   3. Inspects the result directories in bazel-bin (in place, nothing is
#      copied): the plists only use relative paths pointing to real file
#      copies, and there are no symlinks
#   4. Runs 'CodeChecker parse' on the results
#   5. Starts a local CodeChecker server and stores both results into it
#      (the zip is written outside of the read-only bazel-bin: --zip-loc)
#
# Usage:
#   ./demo_standalone.sh [options]
#
# Options:
#   --codechecker-src DIR  CodeChecker checkout used to (re)build the bundle
#                          (default: ../codechecker next to this repository)
#   --rebuild              Rebuild the bundled CodeChecker even if it exists
#   --port PORT            Port of the demo server (default: 8999)
#   --demo-dir DIR         Where the store zips, server workspace and log go
#                          (default: a new temporary directory)
#   --no-serve             Stop the server after storing instead of keeping
#                          it running until Ctrl-C
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CC_SRC="$(cd "$REPO/.." && pwd)/codechecker"
REBUILD=0
PORT=8999
DEMO_DIR=""
SERVE=1

while [ $# -gt 0 ]; do
    case "$1" in
        --codechecker-src) CC_SRC="$2"; shift 2 ;;
        --rebuild) REBUILD=1; shift ;;
        --port) PORT="$2"; shift 2 ;;
        --demo-dir) DEMO_DIR="$2"; shift 2 ;;
        --no-serve) SERVE=0; shift ;;
        -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

CODECHECKER="$REPO/codechecker/dist/CodeChecker/bin/CodeChecker"
PACKAGE="//test/unit/basic"
TARGETS=(basic_codechecker basic_per_file)

cd "$REPO"

# 1. Bundled CodeChecker --------------------------------------------------
if [ "$REBUILD" = 1 ] || [ ! -x "$CODECHECKER" ]; then
    step "Building bundled standalone CodeChecker from $CC_SRC"
    codechecker/package.sh "$CC_SRC"
    # The repository rule only looks at codechecker/dist when it is re-run.
    bazel shutdown
    bazel clean --expunge
fi
"$CODECHECKER" version 2>/dev/null | grep -m1 "Base package version" || true

# 2. Bazel build ------------------------------------------------------------
step "Building ${TARGETS[*]}"
# 'build' instead of 'test': the demo code has a HIGH severity finding, so
# the test would (correctly) fail.
bazel build "${TARGETS[@]/#/$PACKAGE:}"

STANDALONE="$(grep CODECHECKER_STANDALONE \
    "$(bazel info output_base)"/external/*default_codechecker_tools/defs.bzl)"
echo "$STANDALONE"
case "$STANDALONE" in
    *True) ;;
    *) echo "The bundled CodeChecker is not used, run with --rebuild" >&2
       exit 1 ;;
esac

# 3. Inspect results ----------------------------------------------------------
if [ -z "$DEMO_DIR" ]; then
    DEMO_DIR="$(mktemp -d -t codechecker-standalone-demo-XXXXXX)"
fi
mkdir -p "$DEMO_DIR"
DEMO_DIR="$(cd "$DEMO_DIR" && pwd)"
BAZEL_BIN="$(bazel info bazel-bin)"

# Result directory of a target, used in place (read-only Bazel output).
result_dir() {
    echo "$BAZEL_BIN/test/unit/basic/$1/codechecker-files/data"
}

for target in "${TARGETS[@]}"; do
    RESULTS="$(result_dir "$target")"
    step "Inspecting $target results in $RESULTS"

    echo "Copied sources:"
    (cd "$RESULTS" && find . -path "*sources*" -type f | sort)

    echo "Symlinks in the result directory (should be none):"
    find "$RESULTS" -type l

    echo "Plist 'files' entries (relative, must exist):"
    find "$RESULTS" -name "*.plist" -print0 |
        xargs -0 python3 -c '
import os, plistlib, sys
for plist in sys.argv[1:]:
    with open(plist, "rb") as f:
        files = plistlib.load(f).get("files", [])
    for entry in files:
        ok = (not os.path.isabs(entry)
              and os.path.isfile(os.path.join(os.path.dirname(plist), entry)))
        status = "OK" if ok else "BROKEN"
        print(f"  [{status}] {os.path.basename(plist)} -> {entry}")
'
done

# 4. Parse results ----------------------------------------------------------
for target in "${TARGETS[@]}"; do
    step "CodeChecker parse $target"
    # Exit code 2 means "reports found", which is expected here.
    "$CODECHECKER" parse "$(result_dir "$target")" || [ $? -eq 2 ]
done

# 5. Server + store ---------------------------------------------------------
step "Starting CodeChecker server on port $PORT"
WORKSPACE="$DEMO_DIR/server-workspace"
mkdir -p "$WORKSPACE"
# Run the server in its own session, so it can be stopped together with all
# of its worker processes by killing the process group.
setsid "$CODECHECKER" server -w "$WORKSPACE" -v "$PORT" \
    > "$DEMO_DIR/server.log" 2>&1 &
SERVER_PID=$!
cleanup() {
    kill -- "-$SERVER_PID" 2>/dev/null || true
    # Wait (max. 30s) for the server and its workers to shut down.
    for _ in $(seq 30); do
        kill -0 -- "-$SERVER_PID" 2>/dev/null || return 0
        sleep 1
    done
    kill -9 -- "-$SERVER_PID" 2>/dev/null || true
}
trap cleanup EXIT

URL="http://localhost:$PORT/Default"
for _ in $(seq 60); do
    if "$CODECHECKER" cmd runs --url "$URL" >/dev/null 2>&1; then
        break
    fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        echo "Server failed to start, see $DEMO_DIR/server.log" >&2
        exit 1
    fi
    sleep 1
done

for target in "${TARGETS[@]}"; do
    step "Storing $target"
    # Store from an unrelated working directory: the result directory
    # must not depend on the current directory either. bazel-bin is
    # read-only, so the zip is written into the demo directory instead.
    mkdir -p "$DEMO_DIR/zip/$target"
    (cd / && "$CODECHECKER" store "$(result_dir "$target")" \
        --zip-loc "$DEMO_DIR/zip/$target" \
        --name "standalone-demo-$target" --url "$URL")
done

step "Stored runs"
"$CODECHECKER" cmd runs --url "$URL"
for target in "${TARGETS[@]}"; do
    "$CODECHECKER" cmd results "standalone-demo-$target" --url "$URL"
done

echo
echo "Demo directory : $DEMO_DIR"
echo "Server log     : $DEMO_DIR/server.log"
echo "Web UI         : $URL"

if [ "$SERVE" = 1 ]; then
    echo "Server is running, press Ctrl-C to stop it."
    wait "$SERVER_PID"
fi
