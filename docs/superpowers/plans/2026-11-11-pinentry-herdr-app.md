# Dual-backend Pinentry Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task inline. Steps use checkbox (`- [ ]`) syntax for tracking. Do not dispatch subagents without user authorization.

**Goal:** Add automatic herdr-app support while retaining the existing legacy backend and shared secure pinentry transport.

**Architecture:** Discover the backend from the requesting tty's processes. Keep legacy commands intact behind backend-specific lifecycle functions; use core facts and app JSON commands for app terminals. Share FIFO setup, Assuan forwarding, and cleanup.

**Tech Stack:** Bash, Python 3 standard library, Linux procfs, installed herdr/herdr-app/herdr-core CLIs, shell regression tests.

## Execution status

- [x] Task 1: App discovery and safe routing, including native and Windows/WSL pane IDs and nested backend environments.
- [x] Task 2: Foreground process-group checks, shared FIFO transport, JSON argv, explicit focus, startup failure cleanup, and termination during split.
- [x] Task 3: README update, inline code review, syntax checks, ShellCheck, and both isolated regression suites.

The task steps below are the original implementation recipe. Implementation was performed inline in the existing checkout, with no commits or installation. A separate read-only integration check resolved the actual Windows/WSL pane and classified its foreground as non-shell; no live prompt or graphical interaction was performed.

## Global Constraints

- Continue supporting Linux and WSL; native Windows pinentry is outside scope.
- Keep the existing executable and configuration knobs.
- Use Python 3's JSON library, already used by the wrapper, for app JSON parsing and argv encoding.
- Backend discovery commands must not consume Assuan stdin or write diagnostics to Assuan stdout.
- Never send passphrases via app commands, command-line arguments, logs, or persisted files. Only the existing FIFO protocol carries pinentry responses.
- Do not restart cores, open the app, change layouts/settings, install binaries, or modify GPG configuration during implementation.
- Source of truth: `docs/superpowers/specs/2026-11-11-pinentry-herdr-app-design.md`.
- Leave changes uncommitted unless the user requests commits.

---

## Files and responsibilities

- Modify `bin/pinentry-herdr`: discovery, backend commands, shared lifecycle. Keep `--pane-child` behavior compatible.
- Create `bin/tests/test_pinentry_herdr_app.sh`: app/core mocks, fake proc fixtures, protocol and cleanup assertions.
- Modify `bin/tests/test_pinentry_herdr.sh`: isolate legacy tests from installed app/core commands and inherited HC variables.
- Modify `README.md`: dual-backend behavior, dependencies, limitations, test commands.
- Preserve the existing single-file installation contract: `install-bin` copies executables, so do not introduce an uninstalled runtime helper.

### Task 1: App discovery and safe routing

**Interfaces:** Add `BACKEND=legacy|app`, `ORIGINAL_PANE`, and discovered core connection variables. `find_herdr_env(tty)` becomes backend-aware but never trusts the wrapper's inherited pane identity. `app_command` invokes the installed app with stdin closed; core invocations use discovered `HC_TERMINAL_SOCKET` and `HC_SCOPE`, not arbitrary inherited values.

- [ ] Establish baseline with `bash bin/tests/test_pinentry_herdr.sh`.
- [ ] Create app tests using the existing fake-pinentry pattern. Mock `herdr-app`, `herdr-core`, and legacy `herdr` in a private PATH directory. Unexpected invocations fail, never delegate to installed binaries. Add a fake process environment containing `HC_TERMINAL_ID=t17`, `HC_TERMINAL_SOCKET=/test/core.sock`, and `HC_SCOPE=test-scope` attached to `/dev/pts/5`.
- [ ] Model the following app/core responses and assert that a non-shell app terminal reaches the split attempt, while an unmapped tty runs fallback:

```json
{"address":"t17","pid":1000,"labels":{"herdr.space":"sp-test","herdr.tab":"tb-test"},"foreground":{"pid":1001,"name":"nvim"}}
```

```json
{"spaces":[{"id":"localhost/sp-test","machine":"localhost","tabs":[{"id":"localhost/tb-test","terminals":[{"terminal":"localhost/t17","pane":"localhost/p-original"}]}]}]}
```

```bash
echo GETPIN | run_pinentry --ttyname /dev/pts/5 >"$TMP/response"
grep -q 'pane.split' "$TMP/log" || fail 'mapped app terminal must split'
```

- [ ] Run the new test and confirm it fails on the missing app split, not fixture/setup errors.
- [ ] Extend tty-process discovery to return backend identity and core connection context. Parse app/core JSON with Python; require nonempty string pane IDs. Match terminal, space, and tab identity together, honoring qualified IDs. Reject multiple matching panes and mismatched terminal PIDs/tty relationships. Never silently strip machine prefixes and pick the first suffix match.
- [ ] Add duplicate `t17` entries in separate spaces/machines, malformed replies, missing commands, stale inherited HC variables, and a legacy process fixture. Assert no split on unresolvable identity, and unchanged legacy selection.
- [ ] Run both test scripts; review the discovery diff for unintended environment or stdout leakage.

### Task 2: Foreground safety and app prompt lifecycle

**Interfaces:** `pane_foreground_all_shell()` dispatches by backend and returns success only for proven shell-only foregrounds. Shared setup creates `WORKDIR`, `in`, `out`, and `ready` before app launch. Cleanup dispatches using `BACKEND`, `PROMPT_PANE`, and `ORIGINAL_PANE`.

- [ ] Add failing cases for a plain shell, a shell sharing its foreground group with an app, unknown proc state, and a process name containing spaces/parentheses. Generate Linux stat fixtures with field 5 = process group, field 7 = controlling tty, field 8 = tty foreground group; parse after the final `)` rather than splitting the complete stat line.
- [ ] Confirm the shell-wrapper case fails under a name-only implementation. Implement checking all processes on the same tty foreground group. Missing/unreadable/inconsistent records must not prove shell-only state. Retain the shell-name list and legacy process-info behavior.
- [ ] Add a mock app split that parses its JSON request, starts the helper fixture using the supplied argv, and returns `{"pane":"localhost/p-prompt","terminal":"localhost/t18"}`. Assert that the original request targets `localhost/p-original`, direction `down`, and that the helper receives no requesting `--ttyname` argument.
- [ ] Encode argv without shell interpolation:

```bash
python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' \
  "$SELF" --pane-child "$in" "$out" "$ready" "$pinentry_bin"
```

Build the actual Bash array by appending the original arguments except both forms of `--ttyname`, preserving empty arguments, embedded newlines, quotes, spaces, and backslashes. Send one JSON object containing `pane`, `direction`, and `argv` to `herdr-app do pane.split`.

- [ ] Move shared FIFO setup before launch and share readiness/output waiting. Preserve the legacy split ratio and shell-startup polling only on the legacy branch. Record created app pane before focusing it. Route app focus/close through explicit JSON pane targets; never use direction-only focus restoration for the app backend.
- [ ] Test split failure, error objects with exit status zero, missing pane IDs, focus failure after creation, helper readiness timeout, normal completion, and TERM. Before-creation failures fall back; after-creation failures close the known created pane and report failure. Assert no unrelated close commands, no duplicate prompt, no surviving relay processes, and removed workdir.
- [ ] Verify Assuan commands and responses pass unchanged except ttyname rewriting. Reuse the existing real `--pane-child` FIFO tests. Do not record real secrets in any test.
- [ ] Run both regression suites with an outer timeout to catch deadlocks:

```bash
timeout 60 bash bin/tests/test_pinentry_herdr.sh
timeout 60 bash bin/tests/test_pinentry_herdr_app.sh
```

### Task 3: Documentation and final verification

**Interfaces:** README documents the same executable, knobs, and routing behavior exercised by both suites.

- [ ] Update the README to describe automatic backend selection, legacy `herdr` versus `herdr-app` plus `herdr-core` dependencies, Python 3, Linux/WSL support, the unchanged GPG configuration, inline shell behavior, conservative sibling prompts, and unavailable/ambiguous app fallback. List both test commands.
- [ ] Run syntax checks:

```bash
bash -n bin/pinentry-herdr bin/tests/test_pinentry_herdr.sh bin/tests/test_pinentry_herdr_app.sh
git diff --check
```

- [ ] Run both timeout-bounded test commands again after all changes. Run `shellcheck` on changed scripts if installed; distinguish pre-existing findings from introduced ones and fix introduced findings.
- [ ] Review all changes against the spec: legacy preservation, machine disambiguation, shell wrappers, explicit focus/cleanup, JSON argv preservation, protected Assuan stdio, and signal termination. Perform this review inline without spawning agents.
- [ ] Report exact verification results and any limitations. A mocked suite does not establish a live graphical test. Do not install the wrapper or open a real passphrase prompt without user approval.
