#!/usr/bin/env bash
# Integration tests: capture browser dispatch without opening a real browser.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/git-browse-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_TERMINAL_PROMPT=0
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_CONFIG_COUNT
mkdir -p "$HOME" "$TMP/stubs" "$TMP/work"
git config --global core.hooksPath /dev/null
git config --global commit.gpgSign false
export BROWSER_LOG="$TMP/browser" BROWSER_STATUS=0 KERNEL_NAME=Linux
export OSTYPE=linux-gnu
cat >"$TMP/stubs/launcher" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${0##*/}" >>"$BROWSER_LOG"
printf '%s\0' "$@" >>"$BROWSER_LOG"
exit "${BROWSER_STATUS:-0}"
EOF
cat >"$TMP/stubs/uname" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$KERNEL_NAME"
EOF
chmod +x "$TMP/stubs/launcher" "$TMP/stubs/uname"
for launcher in xdg-open open start win-browser; do
    ln -s launcher "$TMP/stubs/$launcher"
done
export PATH="$TMP/stubs:$PATH"
git init -q --initial-branch=main "$TMP/work"
cd "$TMP/work"
mkdir docs
printf 'committed\n' >docs/file.md
git add .
git commit -qm initial
head=$(git rev-parse HEAD)
git remote add origin https://github.example/owner/repo.git
git update-ref refs/remotes/origin/main "$head"
base=https://github.example/owner/repo
file_url="$base/blob/$head/docs/file.md"
CLI="$ROOT/bin/git-browse"

fail() { printf 'FAIL (%s): %s\n' "$case_name" "$*" >&2; exit 1; }
run_cli() {
    rm -f -- "$BROWSER_LOG"
    if "$CLI" "$@" >"$TMP/out" 2>"$TMP/err"; then status=0; else status=$?; fi
}
success() { [[ $status == 0 ]] || fail "exit $status: $(cat "$TMP/err")"; }
no_browser() { [[ ! -e $BROWSER_LOG ]] || fail 'unexpected browser launch'; }
opened() {
    local launcher argument _extra
    [[ -f $BROWSER_LOG ]] || fail 'browser was not launched'
    {
        IFS= read -r launcher || fail 'missing launcher name'
        IFS= read -r -d '' argument || fail 'missing URL argument'
        [[ $launcher == "$1" && $argument == "$2" ]] || fail "unexpected launch: $launcher $argument"
        if IFS= read -r -n 1 _extra; then fail 'extra browser arguments or launches'; fi
    } <"$BROWSER_LOG"
    [[ ! -s $TMP/out ]] || fail 'open mode printed a URL'
}
printed() {
    success
    no_browser
    # BSD wc pads counts with spaces; compare numerically on macOS and GNU/Linux.
    [[ $(cat "$TMP/out") == "$1" && $(wc -l <"$TMP/out") -eq 1 ]] || fail 'unexpected printed URL'
}

test_print_file() { run_cli --print-url docs/file.md; printed "$file_url"; }
test_open_file() { run_cli docs/file.md; success; opened xdg-open "$file_url"; }
test_symlink_print() {
    [[ -L $ROOT/bin/git-url && $(readlink "$ROOT/bin/git-url") == git-browse ]] || fail 'git-url must be a relative symlink'
    CLI="$ROOT/bin/git-url"
    run_cli docs/file.md; printed "$file_url"
    CLI="$ROOT/bin/git-browse"
}
test_invalid_no_browser() {
    run_cli --unknown
    [[ $status == 2 && ! -s $TMP/out ]] || fail 'invalid argument was accepted'
    no_browser
}
test_launcher_failure() {
    BROWSER_STATUS=17
    run_cli docs/file.md
    BROWSER_STATUS=0
    [[ $status == 17 ]] || fail "launcher exit status lost: $status"
    opened xdg-open "$file_url"
}
test_warning_opens() {
    printf 'dirty\n' >>docs/file.md
    run_cli docs/file.md
    git restore -- docs/file.md
    success; opened xdg-open "$file_url"
    grep -q uncommitted "$TMP/err" || fail 'missing uncommitted warning'
}
test_homepage() { run_cli; success; opened xdg-open "$base"; }
test_directory() { run_cli docs; success; opened xdg-open "$base/tree/$head/docs"; }
test_root() { run_cli .; success; opened xdg-open "$base/tree/$head"; }
test_remote() {
    git remote add upstream https://github.example/original/repo.git
    git update-ref refs/remotes/upstream/main "$head"
    run_cli --remote upstream docs/file.md
    success; opened xdg-open "https://github.example/original/repo/blob/$head/docs/file.md"
}
test_print_homepage() { run_cli --print-url; printed "$base"; }
test_print_directory() { run_cli --print-url docs; printed "$base/tree/$head/docs"; }
test_missing_no_browser() { run_cli missing; [[ $status == 1 ]] || fail 'missing path accepted'; no_browser; }
test_extra_args_no_browser() { run_cli docs/file.md extra; [[ $status == 2 ]] || fail 'extra argument accepted'; no_browser; }
test_diagnostics_name() {
    run_cli missing
    grep -q '^git-browse:' "$TMP/err" || fail 'wrong browse diagnostic prefix'
    CLI="$ROOT/bin/git-url"
    run_cli missing
    CLI="$ROOT/bin/git-browse"
    grep -q '^git-url:' "$TMP/err" || fail 'wrong url diagnostic prefix'
}
test_macos() { OSTYPE=darwin23 run_cli docs/file.md; success; opened open "$file_url"; }
test_windows() { OSTYPE=msys run_cli docs/file.md; success; opened start "$file_url"; }
test_wsl() { KERNEL_NAME='Linux Microsoft WSL2' run_cli docs/file.md; success; opened win-browser "$file_url"; }
test_unknown_platform() { OSTYPE=freebsd run_cli docs/file.md; success; opened xdg-open "$file_url"; }
test_wsl_fallback() {
    # A restricted PATH makes absence of win-browser independent of the host.
    mkdir "$TMP/fallback-bin"
    for command in bash git grep readlink rm cat; do
        ln -s "$(command -v "$command")" "$TMP/fallback-bin/$command"
    done
    ln -s "$TMP/stubs/uname" "$TMP/fallback-bin/uname"
    ln -s "$TMP/stubs/launcher" "$TMP/fallback-bin/xdg-open"
    PATH="$TMP/fallback-bin" KERNEL_NAME='Linux Microsoft WSL2' run_cli docs/file.md
    success; opened xdg-open "$file_url"
}
test_installed() {
    "$ROOT/install-bin" "$TMP/installed" >"$TMP/install-log"
    CLI="$TMP/installed/git-url"
    run_cli; printed "$base"
    run_cli docs/file.md; printed "$file_url"
    run_cli --print-url docs; printed "$base/tree/$head/docs"
    CLI="$TMP/installed/git-browse"
    run_cli --print-url; printed "$base"
    run_cli; success; opened xdg-open "$base"
    run_cli docs; success; opened xdg-open "$base/tree/$head/docs"
    CLI="$ROOT/bin/git-browse"
}
test_git_subcommands() {
    "$ROOT/install-bin" "$TMP/subcommands" >"$TMP/install-log"
    rm -f -- "$BROWSER_LOG"
    PATH="$TMP/subcommands:$PATH" git url docs/file.md >"$TMP/out" 2>"$TMP/err" || fail 'git url failed'
    status=0; printed "$file_url"
    PATH="$TMP/subcommands:$PATH" git browse docs >"$TMP/out" 2>"$TMP/err" || fail 'git browse failed'
    opened xdg-open "$base/tree/$head/docs"
}

cases=(print_file open_file symlink_print invalid_no_browser launcher_failure warning_opens
    homepage directory root remote print_homepage print_directory missing_no_browser
    extra_args_no_browser diagnostics_name macos windows wsl unknown_platform wsl_fallback
    installed git_subcommands)
[[ $# == 0 ]] || cases=("$@")
count=0
for case_name in "${cases[@]}"; do
    "test_$case_name"
    count=$((count + 1))
    printf 'ok %s - %s\n' "$count" "$case_name"
done
printf 'self-test: ok (git-browse, %s cases)\n' "$count"
