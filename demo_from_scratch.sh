#!/bin/bash
# Present the self-contained CodeChecker results feature from scratch:
#
#   1. Clones CodeChecker and rules_codechecker into a fresh directory and
#      checks out the feature branches
#   2. Builds the standalone CodeChecker package from the CodeChecker clone
#      and bundles it into the rules_codechecker clone (codechecker/dist)
#   3. Runs demo_standalone.sh of the rules_codechecker clone: analyzes
#      //test/unit/basic in normal and per-file mode, shows the
#      self-contained results, parses them and stores them into a local
#      CodeChecker server
#
# Usage:
#   ./demo_from_scratch.sh [options]
#
# Options:
#   --work-dir DIR           Directory to clone into (must not contain the
#                            clones yet; default: a new temporary directory)
#   --codechecker-url URL    (default: $CODECHECKER_URL)
#   --codechecker-branch BR  (default: $CODECHECKER_BRANCH)
#   --rules-url URL          (default: $RULES_URL)
#   --rules-branch BR        (default: $RULES_BRANCH)
#   --port PORT              Port of the demo server (default: 8999)
#   --no-serve               Stop the server after storing the results
#                            instead of keeping it running until Ctrl-C
#
# Requirements: git, make, python3 (with venv), docker (to generate the
# Thrift API stubs), npm (to build the web UI), bazel, clang, clang-tidy.
set -euo pipefail

CODECHECKER_URL="https://github.com/furtib/codechecker.git"
CODECHECKER_BRANCH="combined-bazel-standalone"
RULES_URL="https://github.com/furtib/rules_codechecker.git"
RULES_BRANCH="test-standalone-trim-prefix-cc"
WORK_DIR=""
DEMO_ARGS=()

while [ $# -gt 0 ]; do
    case "$1" in
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --codechecker-url) CODECHECKER_URL="$2"; shift 2 ;;
        --codechecker-branch) CODECHECKER_BRANCH="$2"; shift 2 ;;
        --rules-url) RULES_URL="$2"; shift 2 ;;
        --rules-branch) RULES_BRANCH="$2"; shift 2 ;;
        --port) DEMO_ARGS+=(--port "$2"); shift 2 ;;
        --no-serve) DEMO_ARGS+=(--no-serve); shift ;;
        -h|--help)
            sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//' |
                sed "s|\$CODECHECKER_URL|$CODECHECKER_URL|;
                     s|\$CODECHECKER_BRANCH|$CODECHECKER_BRANCH|;
                     s|\$RULES_URL|$RULES_URL|;
                     s|\$RULES_BRANCH|$RULES_BRANCH|"
            exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

step() { printf '\n\033[1;35m### %s\033[0m\n' "$*"; }

# 0. Prerequisites ------------------------------------------------------------
step "Checking prerequisites"
missing=()
for tool in git make python3 docker npm bazel clang clang-tidy; do
    command -v "$tool" >/dev/null || missing+=("$tool")
done
if [ ${#missing[@]} -gt 0 ]; then
    echo "Missing required tools: ${missing[*]}" >&2
    exit 1
fi
python3 -c "import venv, ensurepip" 2>/dev/null || {
    echo "python3 venv/ensurepip is not available (e.g. apt install" \
         "python3-venv)" >&2
    exit 1
}
echo "OK"

if [ -z "$WORK_DIR" ]; then
    WORK_DIR="$(mktemp -d -t codechecker-demo-XXXXXX)"
fi
mkdir -p "$WORK_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
CC_DIR="$WORK_DIR/codechecker"
RULES_DIR="$WORK_DIR/codechecker_bazel"

# 1. Clone --------------------------------------------------------------------
for dir in "$CC_DIR" "$RULES_DIR"; do
    if [ -e "$dir" ]; then
        echo "$dir already exists, use an empty --work-dir" >&2
        exit 1
    fi
done

step "Cloning $CODECHECKER_URL ($CODECHECKER_BRANCH)"
git clone --branch "$CODECHECKER_BRANCH" "$CODECHECKER_URL" "$CC_DIR"

step "Cloning $RULES_URL ($RULES_BRANCH)"
git clone --branch "$RULES_BRANCH" "$RULES_URL" "$RULES_DIR"

step "Feature commits"
echo "CodeChecker:"
git -C "$CC_DIR" log --oneline -5 | cat
echo "rules_codechecker:"
git -C "$RULES_DIR" log --oneline -2 | cat

# 2 + 3. Build the bundle and run the demo -----------------------------------
# demo_standalone.sh builds the bundle (codechecker/package.sh) because
# codechecker/dist does not exist in a fresh clone.
step "Building the standalone CodeChecker and running the demo"
"$RULES_DIR/demo_standalone.sh" \
    --codechecker-src "$CC_DIR" \
    --demo-dir "$WORK_DIR/demo" \
    "${DEMO_ARGS[@]}"

step "Done"
echo "Clones and demo output are in $WORK_DIR"
