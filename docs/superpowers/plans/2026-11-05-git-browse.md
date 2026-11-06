# Shared git-browse and git-url Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Use inline execution unless the user explicitly chooses subagents.

**Goal:** Open or print repository, directory, and file URLs through one implementation while preserving existing permalink safeguards.

**Architecture:** Move the existing git-url implementation into git-browse, add explicit output-mode selection, and replace git-url with a relative symlink. Extend path resolution and provider URL construction to directories and no-path invocations. Keep content and publication checks separate from URL output and browser dispatch.

**Tech Stack:** Bash, Git, standard Unix utilities, shell integration tests with real local Git repositories and fake browser launchers.

## Global Constraints

- Approved spec: `docs/superpowers/specs/2026-11-05-git-browse-design.md`.
- No path: use the plain repository homepage, even from a subdirectory.
- File path: use a file link at the current full HEAD commit SHA.
- Directory path: use a directory link at the current full HEAD commit SHA.
- An explicit `.` means the current directory at HEAD, not the homepage.
- Use literal Git pathspecs, quoted arguments, and option terminators.
- Preserve special characters and trailing newlines in paths.
- Never expose a raw credential-bearing URL in output or diagnostics.
- Homepage URLs do not depend on HEAD publication or worktree cleanliness, so skip content and publication warnings in no-path mode.
- Remain offline by default except for launching the requested browser.
- Never commit, push, or modify the index or worktree during command execution.
- Tests must not open a real browser or use public network transports.
- Keep unrelated files unchanged.
- Do not install into the user's PATH, create commits, or push automatically. Commit checkpoints below are review checkpoints unless the user requests commits.
- During agent verification, set `TMPDIR=/tmp/opencode`; tests themselves retain portable `${TMPDIR:-/tmp}` defaults.

## File responsibilities

| File | Responsibility |
| --- | --- |
| `bin/git-browse` | Single Bash implementation: arguments, repository discovery, URL construction, warnings, print/open dispatch. |
| `bin/git-url` | Relative symlink to `git-browse`; no second implementation. |
| `bin/tests/test_git_url.sh` | Existing permalink regressions plus homepage, directory, and provider URL assertions. |
| `bin/tests/test_git_browse.sh` | Browser stubs and open/print equivalence, launch failures, and platform dispatch. |
| `bin/tests/test_install_bin.sh` | Source symlink and installed invocation-name behavior. |
| `README.md` | Shared CLI usage, migration notes, warnings, and test commands. |

Keep `install-bin` unchanged unless its integration test demonstrates that source-symlink copying does not satisfy the approved contract.

## Task 1: Share file URL generation and browser dispatch

**Files:** Modify `bin/git-browse`, replace `bin/git-url` with a symlink, create `bin/tests/test_git_browse.sh`.

**Interfaces:**
- Consumes existing git-url helpers `encode_path()`, `web_url()`, `worktree_blob()`, and `git_repo()`.
- Produces `git-browse [--print-url] [--fetch] [--remote NAME] [--] FILE` and equivalent printing through `git-url`.
- Preserve all current file-mode warnings and argument/error exit codes.

- [x] **Step 1: Add browser integration tests before changing implementation.**

Use a standalone test harness following the existing URL test's isolated HOME, Git configuration, identity, hooks, temporary-directory cleanup, and local bare transport setup. Create a repository containing `docs/file.md`, configure `https://github.example/owner/repo.git`, publish HEAD through the local transport, and record `head=$(git rev-parse HEAD)`.

Put stubs for `xdg-open`, `open`, `start`, and `win-browser` in a temporary directory at the front of PATH. Each stub records its arguments and exits with a controllable status:

```bash
#!/usr/bin/env bash
printf '%s\n' "${0##*/}" >"$BROWSER_LOG"
printf '%s\0' "$@" >>"$BROWSER_LOG"
exit "${BROWSER_STATUS:-0}"
```

Export `BROWSER_LOG` to a path within the temporary fixture. A helper must assert exactly one launcher argument, byte-for-byte equal to the expected URL. Check that a clean file opens once, `--print-url` prints one line without a launcher call, symlink-invoked git-url never launches, errors do not launch, and launcher status 17 is returned as failure.

Core assertions:

```bash
"$ROOT/bin/git-browse" --print-url docs/file.md >"$TMP/out" 2>"$TMP/err"
[[ $(cat "$TMP/out") == "https://github.example/owner/repo/blob/$head/docs/file.md" ]]
[[ ! -e $BROWSER_LOG ]]
[[ -L $ROOT/bin/git-url ]]
[[ $(readlink "$ROOT/bin/git-url") == git-browse ]]
```

- [x] **Step 2: Run the focused browser suite and record the expected red result.**

```bash
TMPDIR=/tmp/opencode bash bin/tests/test_git_browse.sh
```

The original git-browse should reject `--print-url` as a remote or fail the source symlink assertion. Never let a failing assertion continue into a real browser invocation; install the stubs before every CLI invocation.

- [x] **Step 3: Move the existing git-url logic into git-browse and add mode selection.**

Preserve the existing file logic rather than rewriting it. At startup select the command name and mode:

```bash
command_name=${0##*/}
print_url=false
[[ $command_name != git-url ]] || print_url=true
```

Add the parser case `--print-url) print_url=true; shift ;;`. Update `die`, `warn`, and `usage_error` to use `command_name` rather than a hard-coded git-url prefix. Update usage for both names. Preserve Bash strict mode and all existing fetch, credential handling, encoding, symlink hashing, remote-ref, and literal-pathspec protections.

At the final dispatch:

```bash
if $print_url; then
    printf '%s\n' "$url"
else
    open_url "$url"
fi
```

Define `open_url()` by retaining the existing git-browse OSTYPE case, including Linux's Microsoft-kernel plus available-win-browser check. Pass the URL as one quoted argument. Do not catch and convert browser failure into success.

Replace only `bin/git-url` with a relative `git-browse` symlink. Use a targeted file deletion and `ln -s git-browse bin/git-url`; do not touch other files. Ensure git-browse and the new test are executable.

- [x] **Step 4: Re-run the file regressions and browser suite.**

```bash
TMPDIR=/tmp/opencode bash bin/tests/test_git_url.sh
TMPDIR=/tmp/opencode bash bin/tests/test_git_browse.sh
```

All existing file cases should pass before broadening accepted inputs. Add an explicit warning-through-open assertion to prove a warning still allows browser dispatch.

- [x] **Step 5: Review checkpoint.** Inspect the focused diff for dropped checks and unintended legacy code. If commits are requested, group this as `refactor: share git browse and git url implementation`.

## Task 2: Add homepage and directory URLs without weakening checks

**Files:** Modify `bin/git-browse`, `bin/tests/test_git_url.sh`, and `bin/tests/test_git_browse.sh`.

**Interfaces:**
- Consumes Task 1's shared print/open dispatch.
- Produces the complete approved `[PATH]` interface, including bare/unborn homepage support, directory views, and existing provider layouts.
- `kind` is one of `homepage`, `file`, or `directory`; `path` is repository-relative, with an empty directory path denoting the root. `head` is required only outside homepage mode.

- [x] **Step 1: Add URL regressions that initially fail.**

Extend the URL harness with a helper asserting an entire expected URL rather than hard-coding `/blob/`. Retain `success_url()` for the existing file cases. Update `test_directory()` from an error expectation to a `/tree/` URL assertion, and remove only the no-argument usage-error expectation from `test_usage()`.

```bash
test_homepage() {
    run_cli
    [[ $status == 0 && $(cat "$TMP/out") == https://github.example/owner/repo ]] || fail 'homepage URL'
    empty "$TMP/err"
}
test_directory() {
    run_cli docs
    [[ $status == 0 && $(cat "$TMP/out") == "https://github.example/owner/repo/tree/$head/docs" ]] || fail 'directory URL'
    empty "$TMP/err"
}
test_explicit_root() {
    run_cli .
    [[ $status == 0 && $(cat "$TMP/out") == "https://github.example/owner/repo/tree/$head" ]] || fail 'root tree URL'
    empty "$TMP/err"
}
```

Register every new case in the harness's case list. Add cases for homepage from `docs`, bare and unborn repositories with configured remotes, outside-repo failure, a homepage with dirty/unpushed content but no warnings, absolute directories from outside the repository, `docs/`, `docs/../docs`, root `/` normalization, paths with spaces/Unicode/newlines, and explicit empty-path rejection.

Add directory warning cases: staged and unstaged descendants, untracked descendants, absent/empty directory, unrelated dirty file outside the requested directory, and assume-unchanged/skip-worktree descendants. Add a directory symlink test asserting its own `/blob/` entry, not a target `/tree/` URL.

Add provider fixtures using gitlab.example and bitbucket.example URLs with matching local insteadOf rewrites. Assert GitLab `/-/blob/` and `/-/tree/`, Bitbucket `/src/`, and unchanged enterprise GitHub fallback. Test files, directories, and root trees for each.

- [x] **Step 2: Run the new focused cases to confirm the missing behavior.**

```bash
TMPDIR=/tmp/opencode bash bin/tests/test_git_url.sh homepage directory explicit_root
```

Expected: failure because Task 1 still requires one file. Keep legacy malformed arguments, missing remotes, credential leaks, and no-HEAD file tests as errors.

- [x] **Step 3: Generalize argument and repository discovery.**

Accept zero or one positional path; reject more than one and an explicitly empty string. Start with `kind=homepage` and `directory=.` for zero paths. Validate the repository with `rev-parse --git-dir` in homepage mode, not `--is-inside-work-tree`, so bare repositories work. Do not require HEAD there.

For a path, normalize redundant trailing separators without turning `/` into an empty string. Check `-L` before `-d`: final symlinks are file entries. Otherwise accept files and directories, reject missing paths and special device/FIFO entries. For files resolve the parent physically and preserve the final filename. For directories resolve the directory physically, obtain its repository prefix, and remove the one separator added by Git when forming `path`.

Capture `pwd`, worktree root, and `rev-parse --show-prefix` with the existing sentinel technique; plain command substitution can discard valid trailing newline bytes. Require a worktree and HEAD only for supplied paths. Finally set `directory` to the worktree root so every subsequent literal pathspec is repository-relative.

Retain the existing branch-remote selection and first configured fetch URL logic for every mode. Run an explicitly requested fetch in every mode, but skip content/publication checks for homepage mode.

- [x] **Step 4: Build provider-aware directory and file URLs.**

Select provider from the normalized web host, not from arbitrary text elsewhere in the remote URL. Preserve enterprise-host substring recognition for GitLab/Bitbucket and otherwise use GitHub layouts. Construct URLs without a trailing slash for an empty root path:

```bash
view=blob
[[ $kind != directory ]] || view=tree
case "$provider" in
    gitlab) suffix="/-/$view/$head" ;;
    bitbucket) suffix="/src/$head" ;;
    github) suffix="/$view/$head" ;;
esac
url=$base$suffix
[[ -z $path ]] || url+="/$(encode_path "$path")"
```

Homepage mode uses only `url=$base` and bypasses this block. Keep the current strict remote parser and credential stripping. If preserving GitLab nested namespaces requires allowing more than two path components, limit that relaxation to GitLab and validate each component, rejecting empty, `.` and `..` components, query strings, and fragments.

- [x] **Step 5: Separate file and directory warnings.**

Keep the existing file diff and `worktree_blob()` checks intact. For directories, use `git cat-file -t "$head:$path"` to check for a tree; an empty root path refers to HEAD's root tree. Warn for an absent/non-tree entry. Use the same literal scoped diff checks with `.` as the root pathspec.

Find untracked descendants with NUL-delimited `git_repo ls-files --others --exclude-standard -z -- "$scope"`. An ignored-only directory absent from HEAD still produces an absent-directory warning; ignored content within an existing directory does not by itself imply uncommitted content to publish.

To cover hidden index flags, enumerate tracked descendants with `git_repo ls-files --cached -z -- "$scope"` and compare existing file/symlink content to its HEAD blob using `worktree_blob()`. Save and restore the shared `path` variable for each descendant because hashing currently uses it for Git clean/EOL filters. Use `IFS= read -r -d ''` loops, not newline splitting. Detect read/command errors explicitly; do not let process-substitution errors disappear silently. Do not hash directories or gitlink entries as ordinary files. A sparse missing skip-worktree file is not automatically evidence of a content change; leave publication semantics based on HEAD.

Run the existing publication check once for either file or directory mode. A homepage does not need it. All warnings remain on stderr and permit the best-effort result.

- [x] **Step 6: Run the complete URL and browser suites.** Extend browser assertions to no-path, directory, root tree, and explicit-remote invocations; ensure they receive the same URL as print mode. Cover no-path with `--fetch`, fetch failure, and malformed path-plus-extra-argument input.

```bash
TMPDIR=/tmp/opencode bash bin/tests/test_git_url.sh
TMPDIR=/tmp/opencode bash bin/tests/test_git_browse.sh
```

- [x] **Step 7: Review checkpoint.** Check each spec warning against a test, especially homepage silence, directory-only scoping, credential stripping, final symlinks, and trailing newlines. If requested, commit as `feat: browse repository files and directories with optional URL output`.

## Task 3: Verify installation and document the shared CLI

**Files:** Modify `bin/tests/test_install_bin.sh`, `bin/tests/test_git_browse.sh`, and `README.md`.

**Interfaces:**
- Consumes the complete shared CLI from Task 2.
- Installed `git-url` prints by invocation name even if the installer materializes a regular file; installed `git-browse` opens by default.
- Public help and README describe identical argument semantics.

- [x] **Step 1: Extend installation and platform tests.**

After installing into the fixture's temporary output directory, assert both tools exist and invoke installed git-url with no path in an isolated repository. Verify the repository URL is the only stdout line, diagnostics are empty, and no browser stub ran. Invoke installed git-browse with `--print-url` and assert identical output. Invoke installed git-browse without the flag and assert the stub receives the same URL.

In the browser suite, add a PATH-based Git subcommand invocation rather than only direct executable calls:

```bash
PATH="$TMP/installed:$TMP/stubs:$PATH" git url docs/file.md >"$TMP/out" 2>"$TMP/err"
[[ $(cat "$TMP/out") == "https://github.example/owner/repo/blob/$head/docs/file.md" ]]
[[ ! -e $BROWSER_LOG ]]
```

Set OSTYPE per child invocation and provide a fake `uname` to exercise macOS/open, msys/start, Linux/xdg-open, Microsoft-kernel/win-browser, and unknown-platform/xdg-open. To test WSL fallback, use a stub search path without win-browser; do not depend on the developer machine's browser programs.

- [x] **Step 2: Run integration checks before changing the installer.**

```bash
TMPDIR=/tmp/opencode bash bin/tests/test_install_bin.sh
TMPDIR=/tmp/opencode bash bin/tests/test_git_browse.sh
```

The current install-bin should pass by dereferencing the source symlink. Only fix the installer if the observed behavior violates the invocation-name contract; do not add unnecessary symlink installation machinery.

- [x] **Step 3: Update README and command help.**

Replace the separate browse/url descriptions with the shared interface, but retain both names in the tool list. Add the browser test command to the test section. Include these examples and state that file/directory URLs always refer to committed HEAD, while no path means the repository homepage:

```bash
git browse
git browse docs
git browse docs/file.md
git browse --print-url docs/file.md
git url
git url docs
git url /absolute/path/to/repo/docs/file.md
git browse --remote upstream docs/file.md
git url --fetch docs/file.md
git browse -- -file.md
```

Explain that remote is optional, paths select their own repository, `.` links to the directory at HEAD, `git-url` shares the implementation, and old positional remote/file/line syntax has been removed. Preserve the existing cached-ref, warnings, credentials, encoding, dependencies, and explicit-fetch limitations. Update provider claims to include GitLab and Bitbucket rather than claiming GitHub-only layouts. Describe 0 for printing/opening success (including warnings), 1 for construction errors, 2 for usage errors, and nonzero browser launch failures.

- [x] **Step 4: Final verification checkpoint.**

```bash
bash -n bin/git-browse bin/git-url bin/tests/test_git_url.sh bin/tests/test_git_browse.sh bin/tests/test_install_bin.sh
TMPDIR=/tmp/opencode bash bin/tests/test_git_url.sh
TMPDIR=/tmp/opencode bash bin/tests/test_git_browse.sh
TMPDIR=/tmp/opencode bash bin/tests/test_install_bin.sh
git diff --check
git status --short
```

If ShellCheck is available, check the shared source and changed tests. Preserve the repository's contribution-workflow requirement to obtain user confirmation before running build/test commands; request permission for this exact local-only verification set at execution time. Do not fetch any user remote or install outside temporary fixtures. Review the source-symlink Git mode and every changed file. Report actual verification output or explicitly state which checks were not run. If requested, group final documentation and integration changes as `docs: describe shared git browse and git url behavior`.

## Plan self-review

- Task 1 covers one implementation, invocation-name behavior, existing file safeguards, browser dispatch, and exit propagation.
- Task 2 covers no-path/bare/unborn cases, directory paths and warnings, provider layouts, special paths, remote behavior, and scoped checks.
- Task 3 covers installed copies, Git subcommands, platform stubs, public migration documentation, and final verification.
- No public-network tests, automatic user installation, commits, or unrelated edits are required.

## Execution and verification record

- User selected inline execution and a feature branch in the current checkout.
  Work is on `feature/shared-git-browse`; no commits or user installation made.
- Baseline: all 50 original URL cases and the original installer check passed.
- Observed red: browser tests failed because the old command treated
  `--print-url` as a remote; homepage tests failed because a file was required.
- After consolidation, all 50 original URL cases and six initial browser
  cases passed before adding homepage/directory support.
- A FIFO regression timed out before the fix: directory checks could hash a
  tracked file replaced by a special file. Hashing now accepts only regular
  files and symlinks; the focused regression passes.
- Final `TMPDIR=/tmp/opencode bash bin/tests/test_git_url.sh`: 87 cases passed.
- Final `TMPDIR=/tmp/opencode bash bin/tests/test_git_browse.sh`: 22 cases passed,
  including platform stubs, installed copies, and PATH-based Git subcommands.
- Final `TMPDIR=/tmp/opencode bash bin/tests/test_install_bin.sh`: passed;
  `install-bin` is unchanged.
- Bash syntax checks, ShellCheck, and `git diff --check`: passed.
- `git diff --summary` confirms `bin/git-url` changed from executable mode
  `100755` to symlink mode `120000`.
- All fetches used isolated local transports; all browser invocations used
  stubs. No user remote was fetched, no real browser was opened, and no tests
  outside the focused URL/browser/installer suites were run.
- Implementation detail: `worktree_blob` now takes the repository-relative
  path explicitly as its second argument, avoiding shared-path mutation while
  scanning directory descendants. One NUL-delimited tagged `ls-files` stream
  supplies both tracked and untracked paths, with a success sentinel to detect
  producer errors.
