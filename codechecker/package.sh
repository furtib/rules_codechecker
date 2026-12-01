#!/bin/bash
# Build the CodeChecker 'standalone_package' target from a CodeChecker source
# checkout and install a relocatable copy under codechecker/dist/, which is
# picked up by the default_codechecker_tools repository (src/tools.bzl).
#
# Usage: codechecker/package.sh /path/to/codechecker
#
# Layout of the result:
#   dist/CodeChecker/   The CodeChecker package (bin/, lib/, config/, ...)
#   dist/venv/          Python virtual environment used to run it
#
# The upstream standalone wrapper hardcodes absolute paths, so it is replaced
# by a wrapper which finds everything relative to its own location.
set -euo pipefail

if [ $# -ne 1 ] || [ ! -f "$1/Makefile" ]; then
    echo "Usage: $0 /path/to/codechecker" >&2
    exit 1
fi

SRC="$(cd "$1" && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST="$HERE/dist"

make -C "$SRC" standalone_package

rm -rf "$DIST"
mkdir -p "$DIST"
cp -a "$SRC/build/CodeChecker" "$DIST/CodeChecker"
cp -a "$SRC/venv" "$DIST/venv"

BIN="$DIST/CodeChecker/bin"

# Lowercase alias must not point to the original build directory.
ln -sfn CodeChecker "$BIN/codechecker"

cat > "$BIN/CodeChecker" <<'EOF'
#!/bin/bash
# Relocatable CodeChecker launcher: runs _CodeChecker in the bundled venv.
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
BIN_DIR="$(dirname "$SELF")"
DIST_DIR="$(cd "$BIN_DIR/../.." && pwd)"
export VIRTUAL_ENV="$DIST_DIR/venv"
export PATH="$VIRTUAL_ENV/bin:$PATH"
unset PYTHONHOME
exec "$VIRTUAL_ENV/bin/python3" "$BIN_DIR/_CodeChecker" "$@"
EOF
chmod +x "$BIN/CodeChecker"

echo "Standalone CodeChecker installed to $DIST"
"$BIN/CodeChecker" version
