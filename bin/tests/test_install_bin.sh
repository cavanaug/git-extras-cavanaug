#!/usr/bin/env bash
# Self-check for ./install-bin (source tree only).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/install-bin-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

"$ROOT/install-bin" "$TMP/out"
for name in gh-auth-router git-browse git-colorize git-url lg; do
  test -x "$TMP/out/$name" || { echo "missing or not executable: $name" >&2; exit 1; }
done

# Subdir contents must not be installed
test ! -e "$TMP/out/tests"

# The source alias shares one implementation. install may dereference it;
# installed names must still select print versus open behavior.
test -L "$ROOT/bin/git-url"
test "$(readlink "$ROOT/bin/git-url")" = git-browse
export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_CONFIG_COUNT
mkdir -p "$HOME" "$TMP/repo" "$TMP/stubs"
git init -q "$TMP/repo"
git -C "$TMP/repo" remote add origin https://github.example/owner/repo.git
export BROWSER_LOG="$TMP/browser"
cat >"$TMP/stubs/xdg-open" <<'EOF'
#!/usr/bin/env bash
[[ $# == 1 ]] || exit 99
printf '%s\n' "$1" >"$BROWSER_LOG"
EOF
cat >"$TMP/stubs/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux\n'
EOF
chmod +x "$TMP/stubs/xdg-open" "$TMP/stubs/uname"
export PATH="$TMP/stubs:$PATH" OSTYPE=linux-gnu
cd "$TMP/repo"
"$TMP/out/git-url" >"$TMP/url" 2>"$TMP/err"
test "$(cat "$TMP/url")" = https://github.example/owner/repo
test "$(wc -l <"$TMP/url")" -eq 1
test ! -s "$TMP/err"
test ! -e "$BROWSER_LOG"
"$TMP/out/git-browse" --print-url >"$TMP/print-url" 2>"$TMP/err"
cmp "$TMP/url" "$TMP/print-url"
test ! -s "$TMP/err"
test ! -e "$BROWSER_LOG"
"$TMP/out/git-browse" >"$TMP/open-out" 2>"$TMP/err"
test ! -s "$TMP/open-out"
test ! -s "$TMP/err"
cmp "$TMP/url" "$BROWSER_LOG"

echo "self-test: ok (install-bin)"
