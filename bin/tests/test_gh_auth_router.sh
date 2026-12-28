#!/usr/bin/env bash
# Offline integration tests: real yq and Git, fake gh (no real tokens/keychain).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REAL_YQ="$(command -v yq)" || { echo 'tests require yq' >&2; exit 1; }
TMP="$(mktemp -d "${TMPDIR:-/private/tmp/opencode}/gh-auth-router-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_CONFIG_COUNT
unset GH_CONFIG_DIR XDG_CONFIG_HOME GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_USER GH_HOST
mkdir -p "$HOME/.config/gh" "$TMP/stubs" "$TMP/work profile" "$TMP/self" "$TMP/repo"
export GH_LOG="$TMP/gh.log" REAL_YQ
cat >"$TMP/stubs/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_LOG"
if [[ "$*" == 'auth token --hostname github.com --user developer_acme' ]]; then
    [[ -n "${KEYRING_TOKEN:-}" ]] || exit 1
    printf '%s\n' "$KEYRING_TOKEN"
elif [[ "$*" == 'auth git-credential get' ]]; then
    cat >"$GH_LOG.input"
    printf 'username=fallback\npassword=fake-fallback\n\n'
    exit "${GH_STATUS:-0}"
else
    exit 99
fi
EOF
cat >"$TMP/stubs/yq" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${BROKEN_YQ:-}" ]]; then
    echo 'parser error on stdout'
    exit 1
fi
exec "$REAL_YQ" "$@"
EOF
chmod +x "$TMP/stubs/gh" "$TMP/stubs/yq"
export PATH="$TMP/stubs:$PATH"
CLI="$ROOT/bin/gh-auth-router"
git init -q "$TMP/repo"
cd "$TMP/repo"
git remote add origin https://github.com/acme-tools/project.git

reset_fixture() {
    unset GH_CONFIG_DIR XDG_CONFIG_HOME GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_USER GH_HOST
    unset KEYRING_TOKEN GH_STATUS BROKEN_YQ
    cat >"$HOME/.config/gh/hosts.yml" <<'EOF'
github.com:
  user: developer
  users:
    developer:
      oauth_token: fake-self
    developer_acme:
      oauth_token: fake-work
    first_part_lab:
      oauth_token: fake-lab
enterprise.example:
  user: enterprise-user
  users:
    enterprise-user:
      oauth_token: fake-enterprise
EOF
    cp "$HOME/.config/gh/hosts.yml" "$TMP/work profile/hosts.yml"
    cat >"$TMP/self/hosts.yml" <<'EOF'
github.com:
  user: personal-user
  users:
    personal-user:
      oauth_token: fake-personal-profile
EOF
    rm -f -- "$GH_LOG" "$GH_LOG.input"
    git remote set-url origin https://github.com/acme-tools/project.git
}

fail() { printf 'FAIL (%s): %s\n' "$case_name" "$*" >&2; exit 1; }
run_cli() {
    if "$CLI" "$@" >"$TMP/out" 2>"$TMP/err"; then status=0; else status=$?; fi
}
request() {
    local host="${1:-github.com}" path="${2-acme-tools/project.git}" protocol="${3:-https}"
    printf 'protocol=%s\nhost=%s\npath=%s\nusername=old-user\n\n' "$protocol" "$host" "$path" >"$TMP/input"
    run_cli git-credential get <"$TMP/input"
}
success() { [[ $status == 0 ]] || fail "exit $status: $(cat "$TMP/err")"; }
selected() {
    success
    grep -qx "username=$1" "$TMP/out" || fail "wrong username: $(cat "$TMP/out")"
    grep -qx "password=$2" "$TMP/out" || fail 'wrong fake token'
    [[ $(grep -c '^username=' "$TMP/out") == 1 ]] || fail 'duplicate username'
    grep -qx 'quit=true' "$TMP/out" || fail 'missing quit'
}
no_gh() { [[ ! -e "$GH_LOG" ]] || fail 'unexpected gh call'; }
fallback() {
    success
    grep -qx 'username=fallback' "$TMP/out" || fail 'missing fallback'
    grep -qx 'auth git-credential get' "$GH_LOG" || fail 'wrong gh fallback'
    cmp "$TMP/input" "$GH_LOG.input" || fail 'fallback changed credential input'
}
identified() {
    success
    [[ $(cat "$TMP/out") == "$(printf 'host=%s\nusername=%s' "$1" "$2")" ]] || fail 'wrong whoami output'
}

test_suffix() { request; selected developer_acme fake-work; no_gh; }
test_default() { request github.com other-org/project; selected developer fake-self; no_gh; }
test_no_path() { request github.com ''; selected developer fake-self; }
test_exact_prefix() { request github.com acme/project; selected developer fake-self; }
test_case_sensitive() { request github.com ACME-tools/project; selected developer fake-self; }
test_last_suffix() { request github.com lab-tools/project; selected first_part_lab fake-lab; }
test_duplicate_suffix() {
    # Insert into the account map, using the same yq syntax as the helper.
    yq -r '.["github.com"].users.another_acme.oauth_token = "fake-other"' \
        "$HOME/.config/gh/hosts.yml" >"$TMP/duplicate.yml"
    mv "$TMP/duplicate.yml" "$HOME/.config/gh/hosts.yml"
    request
    success
    grep -q 'matches multiple accounts' "$TMP/err" || fail 'missing ambiguity warning'
    [[ $(grep -c '^username=' "$TMP/out") == 1 ]] || fail 'ambiguous credentials'
}
test_profile() {
    export GH_CONFIG_DIR="$TMP/work profile"
    request; selected developer_acme fake-work
    export GH_CONFIG_DIR="$TMP/self"
    request; selected personal-user fake-personal-profile
}
test_xdg() {
    export XDG_CONFIG_HOME="$TMP/xdg"
    mkdir -p "$XDG_CONFIG_HOME/gh"
    cp "$TMP/self/hosts.yml" "$XDG_CONFIG_HOME/gh/hosts.yml"
    request; selected personal-user fake-personal-profile
    export GH_CONFIG_DIR="$TMP/work profile"
    request; selected developer_acme fake-work
}
test_keyring() {
    sed '/oauth_token: fake-work/d' "$HOME/.config/gh/hosts.yml" >"$TMP/keyring.yml"
    mv "$TMP/keyring.yml" "$HOME/.config/gh/hosts.yml"
    export KEYRING_TOKEN=fake-keyring
    request; selected developer_acme fake-keyring
    grep -qx 'auth token --hostname github.com --user developer_acme' "$GH_LOG" || fail 'wrong keyring account'
}
test_missing_token() {
    sed '/oauth_token: fake-work/d' "$HOME/.config/gh/hosts.yml" >"$TMP/keyring.yml"
    mv "$TMP/keyring.yml" "$HOME/.config/gh/hosts.yml"
    request; fallback
}
test_missing_config() { export GH_CONFIG_DIR="$TMP/absent"; request; fallback; }
test_malformed_config() { echo '[broken:' >"$HOME/.config/gh/hosts.yml"; request; fallback; }
test_broken_yq() { export BROKEN_YQ=1; request; fallback; }
test_unknown_host() { request unknown.example; fallback; }
test_fallback_status() { export GH_STATUS=17 GH_CONFIG_DIR="$TMP/absent"; request; [[ $status == 17 ]] || fail 'lost gh status'; }
test_environment_public() {
    export GH_TOKEN=fake-env GITHUB_TOKEN=fake-lower-priority
    request; fallback
    run_cli whoami; identified github.com 'from GH_TOKEN (overrides stored accounts)'
    unset GH_TOKEN
    run_cli whoami; identified github.com 'from GITHUB_TOKEN (overrides stored accounts)'
    request; fallback
}
test_environment_enterprise() {
    export GH_TOKEN=fake-public
    request enterprise.example; selected enterprise-user fake-enterprise
    export GH_ENTERPRISE_TOKEN=fake-enterprise-env GITHUB_ENTERPRISE_TOKEN=fake-lower-priority
    request enterprise.example; fallback
    run_cli whoami enterprise.example
    identified enterprise.example 'from GH_ENTERPRISE_TOKEN (overrides stored accounts)'
    unset GH_ENTERPRISE_TOKEN
    run_cli whoami enterprise.example
    identified enterprise.example 'from GITHUB_ENTERPRISE_TOKEN (overrides stored accounts)'
    request enterprise.example; fallback
    request github.ghe.com; fallback
}
test_gh_user_ignored() { export GH_USER=nonexistent; request; selected developer_acme fake-work; }
test_gist() {
    request gist.github.com ''; selected developer fake-self
    export GH_TOKEN=fake-env
    request gist.github.com ''; fallback
}
test_whoami_origins() {
    local url
    for url in https://github.com/acme-tools/project.git git@github.com:acme-tools/project.git ssh://git@github.com/acme-tools/project.git; do
        git remote set-url origin "$url"
        run_cli whoami; identified github.com developer_acme
    done
}
test_whoami_host() { run_cli whoami github.com; identified github.com developer; }
test_whoami_no_remote() {
    git remote remove origin
    run_cli whoami; identified github.com developer
    git remote add origin https://github.com/acme-tools/project.git
}
test_whoami_missing() {
    export GH_CONFIG_DIR="$TMP/absent"
    run_cli whoami; identified github.com 'not authenticated'
}
test_whoami_missing_token() {
    sed '/oauth_token: fake-work/d' "$HOME/.config/gh/hosts.yml" >"$TMP/keyring.yml"
    mv "$TMP/keyring.yml" "$HOME/.config/gh/hosts.yml"
    run_cli whoami; identified github.com 'developer_acme (no valid token)'
}
test_token() {
    run_cli token; success
    [[ $(cat "$TMP/out") == fake-work ]] || fail 'wrong routed token'
    run_cli token github.com; success
    [[ $(cat "$TMP/out") == fake-self ]] || fail 'wrong host token'
    export GH_TOKEN=fake-env
    run_cli token; success
    [[ $(cat "$TMP/out") == fake-fallback ]] || fail 'wrong fallback token'
}
test_token_failure() {
    export GH_CONFIG_DIR="$TMP/absent" GH_STATUS=17
    run_cli token
    [[ $status == 17 && ! -s "$TMP/out" ]] || fail 'lost fallback failure'
    run_cli token github.com extra
    [[ $status == 2 ]] || fail 'accepted extra argument'
}
test_helper_operations() {
    local operation
    for operation in store erase; do
        run_cli git-credential "$operation" </dev/null
        success
        [[ ! -s "$TMP/out" && ! -s "$TMP/err" ]] || fail 'non-get output'
        no_gh
    done
    printf 'protocol=https\nhost=github.com\npath=acme-tools/project\n\n' >"$TMP/input"
    run_cli git-credential <"$TMP/input"; selected developer_acme fake-work
    request github.com acme-tools/project http
    success
    [[ ! -s "$TMP/out" ]] || fail 'returned credentials for HTTP'
}
test_usage() {
    run_cli --help; success
    grep -q '^Usage: gh-auth-router ' "$TMP/out" || fail 'wrong command name'
    run_cli invalid; [[ $status == 2 && ! -s "$TMP/out" ]] || fail 'accepted invalid command'
    run_cli git-credential invalid; [[ $status == 2 ]] || fail 'accepted invalid operation'
    run_cli whoami github.com extra; [[ $status == 2 ]] || fail 'accepted extra argument'
}
test_git_integration() {
    "$ROOT/install-bin" "$TMP/installed tools" >"$TMP/install.log"
    git config credential.https://github.com.helper ''
    git config --add credential.https://github.com.helper "!\"$TMP/installed tools/gh-auth-router\" git-credential"
    git config credential.https://github.com.useHttpPath true
    printf 'url=https://github.com/acme-tools/project.git\n\n' >"$TMP/git-input"
    git credential fill <"$TMP/git-input" >"$TMP/out" 2>"$TMP/err" || fail 'Git credential fill failed'
    grep -qx 'username=developer_acme' "$TMP/out" || fail 'Git lost repo path'
    git config credential.https://github.com.useHttpPath false
    git credential fill <"$TMP/git-input" >"$TMP/out" 2>"$TMP/err" || fail 'Git credential fill failed'
    grep -qx 'username=developer' "$TMP/out" || fail 'unexpected routing without useHttpPath'
    git config --unset-all credential.https://github.com.helper
    git config --unset credential.https://github.com.useHttpPath
}

cases=(suffix default no_path exact_prefix case_sensitive last_suffix duplicate_suffix
    profile xdg keyring missing_token missing_config malformed_config broken_yq unknown_host
    fallback_status environment_public environment_enterprise gh_user_ignored gist
    whoami_origins whoami_host whoami_no_remote whoami_missing whoami_missing_token token token_failure
    helper_operations usage git_integration)
[[ $# == 0 ]] || cases=("$@")
count=0
for case_name in "${cases[@]}"; do
    reset_fixture
    "test_$case_name"
    count=$((count + 1))
    printf 'ok %s - %s\n' "$count" "$case_name"
done
printf 'self-test: ok (gh-auth-router, %s cases)\n' "$count"
