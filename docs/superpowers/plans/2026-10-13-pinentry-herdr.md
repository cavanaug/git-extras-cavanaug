# pinentry-herdr Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship `bin/pinentry-herdr`, a gpg `pinentry-program` that opens a herdr pane for `pinentry-curses` when the requesting tty maps to a herdr session, and otherwise execs a fallback pinentry.

**Architecture:** The script never reads Assuan. It takes the requesting tty from argv `--ttyname` or `GPG_TTY`, maps it through `$PINENTRY_HERDR_PROC` (default `/proc`) to `HERDR_SOCKET_PATH` + `HERDR_PANE_ID`, splits a sibling pane, parks the shell, runs `pinentry-curses --ttyname` on the new pts with inherited stdio, then restores focus (split is always `down`, so restore is `--direction up`) and closes the pane. Cleanup trap is installed only after the prompt pane exists. Exec fallback must not run that trap.

**Tech Stack:** bash, python3 (stdlib `json` only, to parse herdr CLI output), Linux `/proc`, herdr CLI, `pinentry-curses`.

## Global Constraints

- Linux `/proc` only (including WSL). No macOS/Windows tty discovery.
- No Assuan parser. Do not read gpg-agent stdin except by the child pinentry.
- No new dependencies. No jq. JSON via `python3 -c` + stdlib `json`.
- No herdr plugin. No config file.
- Never exec a fallback whose `realpath` equals this script.
- Once a prompt pane exists, do not fall back (no double prompt).
- Herdr CLI has no focus-by-id. Split `--direction down`; restore with `herdr pane focus --direction up --pane <prompt>`.
- Herdr `process-info.tty` is always null; resolve tty from `shell_pid` → `$PINENTRY_HERDR_PROC/<pid>/fd/0`.
- Optional env: `PINENTRY_HERDR_FALLBACK`, `PINENTRY_HERDR_PINENTRY` (default `pinentry-curses`), `PINENTRY_HERDR_PROC` (default `/proc`).
- Spec: `docs/superpowers/specs/2026-10-13-pinentry-herdr-design.md`

## File structure

| File | Responsibility |
|---|---|
| `bin/pinentry-herdr` | pinentry-program |
| `bin/tests/test_pinentry_herdr.sh` | self-check with fake `herdr` / pinentry / `/proc` |
| `install-bin` | copy `bin/*` executables to dest (`~/bin` default) |
| `README.md` | install + `pinentry-program` one-liner |

---

### Task 1: Fallback paths

**Files:**
- Create: `bin/tests/test_pinentry_herdr.sh`
- Create: `bin/pinentry-herdr`

**Interfaces:**
- Consumes: nothing
- Produces: `bin/pinentry-herdr` that execs fallback (or Assuan `ERR`) and does not talk to herdr. Env: `PINENTRY_HERDR_FALLBACK`, `PINENTRY_HERDR_PROC`. Functions later tasks keep: `requesting_tty`, `realpath_of`, `assuan_err`, `exec_fallback`.

- [ ] **Step 1: Write the failing tests (unknown tty, recurse, split-fail is Task 2 — only 2 and 3 here)**

Create `bin/tests/test_pinentry_herdr.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PINENTRY_HERDR="$ROOT/bin/pinentry-herdr"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# --- helpers ---
make_fallback() {
  cat >"$TMP/fallback-pinentry" <<'EOF'
#!/usr/bin/env bash
printf 'fallback-ran\n' >>"${PINENTRY_HERDR_LOG}"
printf 'argv:%s\n' "$*" >>"${PINENTRY_HERDR_LOG}"
cat >>"${PINENTRY_HERDR_STDIN_LOG}"
echo OK
EOF
  chmod +x "$TMP/fallback-pinentry"
}

run_pinentry() {
  PINENTRY_HERDR_FALLBACK="${PINENTRY_HERDR_FALLBACK:-$TMP/fallback-pinentry}" \
  PINENTRY_HERDR_PROC="${PINENTRY_HERDR_PROC:-$TMP/proc}" \
  PINENTRY_HERDR_LOG="$TMP/log" \
  PINENTRY_HERDR_STDIN_LOG="$TMP/stdin.log" \
  PATH="$TMP/bin:$PATH" \
    "$PINENTRY_HERDR" "$@"
}

make_fallback
mkdir -p "$TMP/proc" "$TMP/bin"
: >"$TMP/log"
: >"$TMP/stdin.log"

# 2. Unknown tty → exec fallback, no herdr pane split
echo GETPIN | run_pinentry --ttyname /dev/pts/no-such-herdr >/dev/null
grep -qx 'fallback-ran' "$TMP/log" || fail "unknown tty should exec fallback"
grep -q 'herdr pane split' "$TMP/log" && fail "unknown tty must not split" || true
grep -q GETPIN "$TMP/stdin.log" || fail "fallback should receive Assuan stdin"

# 3. Fallback realpath is us → Assuan ERR, no recurse
: >"$TMP/log"
out="$(PINENTRY_HERDR_FALLBACK="$PINENTRY_HERDR" PINENTRY_HERDR_PROC="$TMP/proc" \
  "$PINENTRY_HERDR" --ttyname /dev/pts/no-such-herdr <<<"GETPIN" || true)"
printf '%s\n' "$out" | grep -q '^ERR ' || fail "expected Assuan ERR, got: $out"
grep -q 'fallback-ran' "$TMP/log" && fail "must not exec ourselves" || true

echo "self-test: ok (fallback)"
```

chmod +x the test and `bin/pinentry-herdr` once it exists.

- [ ] **Step 2: Run test to verify it fails**

Run: `bash bin/tests/test_pinentry_herdr.sh`

Expected: FAIL because `bin/pinentry-herdr` does not exist.

- [ ] **Step 3: Write fallback-only `bin/pinentry-herdr`**

```bash
#!/usr/bin/env bash
set -euo pipefail

PROC="${PINENTRY_HERDR_PROC:-/proc}"
PINENTRY="${PINENTRY_HERDR_PINENTRY:-pinentry-curses}"
FALLBACK="${PINENTRY_HERDR_FALLBACK:-pinentry-curses}"
SELF="$(realpath "$0")"

assuan_err() {
  printf 'ERR 1 pinentry-herdr %s\n' "$1"
  exit 1
}

realpath_of() {
  local p
  p="$(command -v "$1" 2>/dev/null)" || return 1
  realpath "$p"
}

requesting_tty() {
  local prev=""
  local arg
  for arg in "$@"; do
    if [[ "$prev" == --ttyname ]]; then
      printf '%s\n' "$arg"
      return 0
    fi
    if [[ "$arg" == --ttyname=* ]]; then
      printf '%s\n' "${arg#--ttyname=}"
      return 0
    fi
    prev="$arg"
  done
  if [[ -n "${GPG_TTY:-}" ]]; then
    printf '%s\n' "$GPG_TTY"
    return 0
  fi
  return 1
}

exec_fallback() {
  trap - EXIT INT TERM
  local resolved
  if ! resolved="$(realpath_of "$FALLBACK")"; then
    assuan_err "fallback unavailable"
  fi
  if [[ "$resolved" == "$SELF" ]]; then
    assuan_err "fallback unavailable"
  fi
  exec "$resolved" "$@"
}

# Task 1: always fall through. Task 2 replaces this tail.
if ! requesting_tty "$@" >/dev/null; then
  exec_fallback "$@"
fi
exec_fallback "$@"
```

chmod +x `bin/pinentry-herdr`.

- [ ] **Step 4: Run tests and make sure they pass**

Run: `bash bin/tests/test_pinentry_herdr.sh`

Expected: `self-test: ok (fallback)`

- [ ] **Step 5: Commit**

```bash
git add bin/pinentry-herdr bin/tests/test_pinentry_herdr.sh
git commit -m "$(cat <<'EOF'
Add pinentry-herdr fallback when the requesting tty is not a herdr pane.

EOF
)"
```

---

### Task 2: Tty → herdr pane → pinentry-curses

**Files:**
- Modify: `bin/pinentry-herdr`
- Modify: `bin/tests/test_pinentry_herdr.sh`

**Interfaces:**
- Consumes: `requesting_tty`, `exec_fallback`, `assuan_err`, `realpath_of`, `PROC`, `PINENTRY`, `FALLBACK`, `SELF` from Task 1
- Produces: `find_herdr_env`, `json_get`, `herdr()`, `prompt_tty_from_pid`, `cleanup_prompt_pane`; herdr path uses `PINENTRY_HERDR_PINENTRY`

- [ ] **Step 1: Extend the test with mapped-tty and split-fail cases**

Replace `bin/tests/test_pinentry_herdr.sh` with:

```bash
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PINENTRY_HERDR="$ROOT/bin/pinentry-herdr"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

make_fallback() {
  cat >"$TMP/fallback-pinentry" <<'EOF'
#!/usr/bin/env bash
printf 'fallback-ran\n' >>"${PINENTRY_HERDR_LOG}"
printf 'argv:%s\n' "$*" >>"${PINENTRY_HERDR_LOG}"
cat >>"${PINENTRY_HERDR_STDIN_LOG}"
echo OK
EOF
  chmod +x "$TMP/fallback-pinentry"
}

make_curses() {
  cat >"$TMP/bin/pinentry-curses" <<'EOF'
#!/usr/bin/env bash
printf 'curses-ran\n' >>"${PINENTRY_HERDR_LOG}"
printf 'curses-argv:%s\n' "$*" >>"${PINENTRY_HERDR_LOG}"
cat >>"${PINENTRY_HERDR_STDIN_LOG}"
echo OK
EOF
  chmod +x "$TMP/bin/pinentry-curses"
}

make_herdr() {
  cat >"$TMP/bin/herdr" <<'EOF'
#!/usr/bin/env bash
printf 'herdr:%s\n' "$*" >>"${PINENTRY_HERDR_LOG}"
case "$*" in
  *"pane split"*)
    if [[ -n "${PINENTRY_HERDR_SPLIT_FAIL:-}" ]]; then
      echo '{"error":{"code":"split_failed","message":"no"}}' >&2
      exit 1
    fi
    echo '{"id":"cli:pane:split","result":{"type":"pane_info","pane":{"pane_id":"w1:p2"}}}'
    ;;
  *"pane process-info"*)
    echo '{"id":"cli:pane:process_info","result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":2000}}}'
    ;;
  *"pane run"*|*"pane focus"*|*"pane close"*)
    echo '{"id":"ok","result":{}}'
    ;;
  *)
    echo '{"error":{"code":"unexpected","message":"'"$*"'"}}' >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$TMP/bin/herdr"
}

setup_proc() {
  local proc="$TMP/proc"
  mkdir -p "$proc/1000/fd" "$proc/2000/fd"
  ln -sfn /dev/pts/5 "$proc/1000/fd/0"
  ln -sfn /dev/pts/99 "$proc/2000/fd/0"
  printf 'HERDR_SOCKET_PATH=/tmp/herdr-test.sock\0HERDR_PANE_ID=w1:p1\0' >"$proc/1000/environ"
  printf '\0' >"$proc/2000/environ"
}

run_pinentry() {
  PINENTRY_HERDR_FALLBACK="${PINENTRY_HERDR_FALLBACK:-$TMP/fallback-pinentry}" \
  PINENTRY_HERDR_PINENTRY="${PINENTRY_HERDR_PINENTRY:-pinentry-curses}" \
  PINENTRY_HERDR_PROC="${PINENTRY_HERDR_PROC:-$TMP/proc}" \
  PINENTRY_HERDR_LOG="$TMP/log" \
  PINENTRY_HERDR_STDIN_LOG="$TMP/stdin.log" \
  PATH="$TMP/bin:$PATH" \
    "$PINENTRY_HERDR" "$@"
}

make_fallback
make_curses
make_herdr
setup_proc
mkdir -p "$TMP/bin"

# 1. Mapped tty → split, park, curses --ttyname on NEW pts, focus up, close
: >"$TMP/log"
: >"$TMP/stdin.log"
echo GETPIN | run_pinentry --ttyname /dev/pts/5 >/dev/null
grep -qx 'curses-ran' "$TMP/log" || fail "mapped tty should run pinentry-curses"
grep -q 'curses-argv:.*--ttyname /dev/pts/99' "$TMP/log" || fail "curses must use new pane tty"
grep -q 'herdr:pane split --pane w1:p1 --direction down --ratio 0.3 --focus' "$TMP/log" || fail "expected split"
grep -q "herdr:pane run w1:p2 exec sleep infinity" "$TMP/log" || fail "expected park"
grep -q 'herdr:pane focus --direction up --pane w1:p2' "$TMP/log" || fail "expected focus restore"
grep -q 'herdr:pane close w1:p2' "$TMP/log" || fail "expected close"
grep -q GETPIN "$TMP/stdin.log" || fail "curses should receive Assuan stdin"
grep -q 'fallback-ran' "$TMP/log" && fail "mapped tty must not fallback" || true

# 2. Unknown tty → exec fallback, no split
: >"$TMP/log"
: >"$TMP/stdin.log"
echo GETPIN | run_pinentry --ttyname /dev/pts/no-such-herdr >/dev/null
grep -qx 'fallback-ran' "$TMP/log" || fail "unknown tty should exec fallback"
grep -q 'herdr:pane split' "$TMP/log" && fail "unknown tty must not split" || true
grep -q GETPIN "$TMP/stdin.log" || fail "fallback should receive Assuan stdin"

# 3. Fallback realpath is us → Assuan ERR
: >"$TMP/log"
out="$(PINENTRY_HERDR_FALLBACK="$PINENTRY_HERDR" PINENTRY_HERDR_PROC="$TMP/proc" PATH="$TMP/bin:$PATH" \
  "$PINENTRY_HERDR" --ttyname /dev/pts/no-such-herdr <<<"GETPIN" || true)"
printf '%s\n' "$out" | grep -q '^ERR ' || fail "expected Assuan ERR, got: $out"
grep -q 'curses-ran' "$TMP/log" && fail "must not run curses when falling back to self" || true

# 4. Split fails before pane exists → fallback
: >"$TMP/log"
: >"$TMP/stdin.log"
echo GETPIN | PINENTRY_HERDR_SPLIT_FAIL=1 run_pinentry --ttyname /dev/pts/5 >/dev/null
grep -qx 'fallback-ran' "$TMP/log" || fail "split failure should fallback"
grep -q 'curses-ran' "$TMP/log" && fail "split failure must not run curses" || true
grep -q 'herdr:pane close' "$TMP/log" && fail "no pane to close on split failure" || true

echo "self-test: ok (pinentry-herdr)"
```

- [ ] **Step 2: Run test to verify new cases fail**

Run: `bash bin/tests/test_pinentry_herdr.sh`

Expected: FAIL on test 1 (`mapped tty should run pinentry-curses`) because Task 1 always execs fallback.

- [ ] **Step 3: Implement mapping and pane lifecycle in `bin/pinentry-herdr`**

Replace `bin/pinentry-herdr` with:

```bash
#!/usr/bin/env bash
set -euo pipefail

PROC="${PINENTRY_HERDR_PROC:-/proc}"
PINENTRY="${PINENTRY_HERDR_PINENTRY:-pinentry-curses}"
FALLBACK="${PINENTRY_HERDR_FALLBACK:-pinentry-curses}"
SELF="$(realpath "$0")"
PROMPT_PANE=""

assuan_err() {
  printf 'ERR 1 pinentry-herdr %s\n' "$1"
  exit 1
}

realpath_of() {
  local p
  p="$(command -v "$1" 2>/dev/null)" || return 1
  realpath "$p"
}

requesting_tty() {
  local prev=""
  local arg
  for arg in "$@"; do
    if [[ "$prev" == --ttyname ]]; then
      printf '%s\n' "$arg"
      return 0
    fi
    if [[ "$arg" == --ttyname=* ]]; then
      printf '%s\n' "${arg#--ttyname=}"
      return 0
    fi
    prev="$arg"
  done
  if [[ -n "${GPG_TTY:-}" ]]; then
    printf '%s\n' "$GPG_TTY"
    return 0
  fi
  return 1
}

exec_fallback() {
  trap - EXIT INT TERM
  local resolved
  if ! resolved="$(realpath_of "$FALLBACK")"; then
    assuan_err "fallback unavailable"
  fi
  if [[ "$resolved" == "$SELF" ]]; then
    assuan_err "fallback unavailable"
  fi
  exec "$resolved" "$@"
}

json_get() {
  python3 -c 'import json,sys
path=sys.argv[1].split(".")
d=json.load(sys.stdin)
for p in path:
    if not isinstance(d, dict) or p not in d or d[p] is None:
        sys.exit(1)
    d=d[p]
print(d)' "$1"
}

find_herdr_env() {
  local tty="$1"
  local pid environ socket pane fd
  for pid in "$PROC"/[0-9]*; do
    [[ -d "$pid" ]] || continue
    fd="$(readlink "$pid/fd/0" 2>/dev/null || true)"
    [[ "$fd" == "$tty" ]] || continue
    environ="$(tr '\0' '\n' <"$pid/environ" 2>/dev/null || true)"
    socket="$(printf '%s\n' "$environ" | sed -n 's/^HERDR_SOCKET_PATH=//p' | head -1)"
    pane="$(printf '%s\n' "$environ" | sed -n 's/^HERDR_PANE_ID=//p' | head -1)"
    if [[ -n "$socket" && -n "$pane" ]]; then
      printf '%s %s\n' "$socket" "$pane"
      return 0
    fi
  done
  return 1
}

herdr() {
  command herdr "$@"
}

cleanup_prompt_pane() {
  local pane="$PROMPT_PANE"
  [[ -n "$pane" ]] || return 0
  PROMPT_PANE=""
  herdr pane focus --direction up --pane "$pane" >/dev/null 2>&1 || true
  herdr pane close "$pane" >/dev/null 2>&1 || true
}

curses_argv_without_ttyname() {
  local prev=""
  local arg
  for arg in "$@"; do
    if [[ "$prev" == --ttyname ]]; then
      prev=""
      continue
    fi
    if [[ "$arg" == --ttyname || "$arg" == --ttyname=* ]]; then
      prev="$arg"
      continue
    fi
    prev=""
    printf '%s\n' "$arg"
  done
}

tty="$(requesting_tty "$@" || true)"
[[ -n "$tty" ]] || exec_fallback "$@"

mapped="$(find_herdr_env "$tty" || true)"
[[ -n "$mapped" ]] || exec_fallback "$@"
HERDR_SOCKET_PATH="${mapped%% *}"
HERDR_PANE_ID="${mapped#* }"
export HERDR_SOCKET_PATH

if ! command -v herdr >/dev/null; then
  exec_fallback "$@"
fi

curses_bin="$(realpath_of "$PINENTRY" || true)"
if [[ -z "$curses_bin" || "$curses_bin" == "$SELF" ]]; then
  exec_fallback "$@"
fi

split_json="$(herdr pane split --pane "$HERDR_PANE_ID" --direction down --ratio 0.3 --focus 2>/dev/null || true)"
prompt="$(printf '%s\n' "$split_json" | json_get result.pane.pane_id || true)"
[[ -n "$prompt" ]] || exec_fallback "$@"
PROMPT_PANE="$prompt"
trap cleanup_prompt_pane EXIT INT TERM

shell_pid=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  info="$(herdr pane process-info --pane "$prompt" 2>/dev/null || true)"
  shell_pid="$(printf '%s\n' "$info" | json_get result.process_info.shell_pid || true)"
  [[ -n "$shell_pid" ]] && break
  sleep 0.1
done
if [[ -z "$shell_pid" ]]; then
  exit 1
fi

herdr pane run "$prompt" "exec sleep infinity" >/dev/null
new_tty="$(readlink "$PROC/$shell_pid/fd/0" 2>/dev/null || true)"
if [[ -z "$new_tty" ]]; then
  exit 1
fi

mapfile -t extra < <(curses_argv_without_ttyname "$@")
set +e
"$curses_bin" --ttyname "$new_tty" "${extra[@]}"
status=$?
set -e
exit "$status"
```

`trap` on EXIT runs `cleanup_prompt_pane` after `exit "$status"`, so focus+close still happen. `exec_fallback` clears the trap before exec. After `PROMPT_PANE` is set, failures (`exit 1`) must not fallback.

Note: `herdr pane run` joins remaining args with spaces, so log/argv is `pane run w1:p2 exec sleep infinity` (no extra quotes). The test matches that.

- [ ] **Step 4: Run tests and make sure they pass**

Run: `bash bin/tests/test_pinentry_herdr.sh`

Expected: `self-test: ok (pinentry-herdr)`

If test 1 fails on `curses-argv` quoting, inspect `$TMP/log` by adding a debug `cat` in a throwaway run; do not weaken the `--ttyname /dev/pts/99` assertion.

- [ ] **Step 5: Commit**

```bash
git add bin/pinentry-herdr bin/tests/test_pinentry_herdr.sh
git commit -m "$(cat <<'EOF'
Open a herdr pane for pinentry-curses when GPG_TTY maps to a session.

EOF
)"
```

---

### Task 3: install-bin and README

**Files:**
- Create: `install-bin`
- Create: `README.md`

**Interfaces:**
- Consumes: `bin/pinentry-herdr` from Tasks 1–2
- Produces: `./install-bin [dest]` copies executable files from `bin/` (not `bin/tests`) to dest; README documents `pinentry-program`

- [ ] **Step 1: Write `install-bin`**

```bash
#!/usr/bin/env bash
# Copy PATH utilities from bin/ into ~/bin (or override dest).
#
# Usage: ./install-bin [dest]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat <<'EOF' >&2
Usage: ./install-bin [dest]
  Copy executables from bin/ into dest (default: ~/bin).
EOF
}

if [[ $# -gt 1 ]]; then
    usage
    exit 2
fi

DEST="${1:-$HOME/bin}"
mkdir -p "$DEST"

shopt -s nullglob
for src in "$ROOT/bin"/*; do
    [[ -f "$src" && -x "$src" ]] || continue
    base="$(basename "$src")"
    install -m 755 "$src" "$DEST/$base"
    echo "install $DEST/$base"
done

echo "done -> $DEST"
```

chmod +x `install-bin`.

- [ ] **Step 2: Verify install-bin copies pinentry-herdr and not tests**

Run:

```bash
tmp=$(mktemp -d)
./install-bin "$tmp"
test -x "$tmp/pinentry-herdr"
test ! -e "$tmp/tests"
test ! -e "$tmp/test_pinentry_herdr.sh"
rm -rf "$tmp"
```

Expected: all tests exit 0; stdout includes `install .../pinentry-herdr` and `done ->`.

- [ ] **Step 3: Write `README.md`**

```markdown
# herdr-extras

Companion PATH tools for [herdr](https://herdr.dev).

## Install

```bash
./install-bin
```

Copies executables from `bin/` to `~/bin` (or pass a dest directory). Put that directory on `PATH`.

## pinentry-herdr

gpg `pinentry-program` for agents inside herdr (especially over SSH, where GUI pinentry has no display and curses in the agent pane is unusable).

When the requesting tty (`--ttyname` / `GPG_TTY`) belongs to a herdr pane, it splits a sibling, runs `pinentry-curses` on that pane's tty, then closes it. Otherwise it execs a normal pinentry.

`~/.gnupg/gpg-agent.conf`:

```
pinentry-program /home/<you>/bin/pinentry-herdr
```

Then `gpgconf --reload gpg-agent`. The gpg client needs a real tty (`export GPG_TTY=$(tty)` in the pane, or gpg-agent's `--ttyname`).

Optional env: `PINENTRY_HERDR_FALLBACK`, `PINENTRY_HERDR_PINENTRY`, `PINENTRY_HERDR_PROC`.

## Test

```bash
./bin/tests/test_pinentry_herdr.sh
```
```

- [ ] **Step 4: Re-run the pinentry self-check**

Run: `bash bin/tests/test_pinentry_herdr.sh`

Expected: `self-test: ok (pinentry-herdr)`

- [ ] **Step 5: Commit**

```bash
git add install-bin README.md
git commit -m "$(cat <<'EOF'
Add install-bin and README for pinentry-herdr.

EOF
)"
```
