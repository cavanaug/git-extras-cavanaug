# Shared git-browse and git-url design

## Goal and audience

For maintainers implementing the commands: unify browser opening and URL
printing without losing the existing file-permalink safeguards. Users should
be able to open or print the repository homepage, a directory, or a file with
the same argument syntax.

## Interface

```text
git browse [--print-url] [--fetch] [--remote NAME] [--] [PATH]
git url [--fetch] [--remote NAME] [--] [PATH]
```

- No path: use the plain repository homepage, even from a subdirectory.
- File path: use a file link at the current full HEAD commit SHA.
- Directory path: use a directory link at the current full HEAD commit SHA.
- An explicit `.` means the current directory at HEAD, not the homepage.
- `git browse` opens the URL; `--print-url` prints it without opening anything.
- `git url` selects print mode by default; `--print-url` is also accepted.
- `-h` and `--help` describe both invocation modes and exit successfully.
- `--remote NAME` selects a configured remote. Otherwise use the current
  branch's configured remote, falling back to `origin`.
- Replace the old positional remote/file/line interface with this interface.
  Remote names require `--remote`; line-number arguments are outside this change.

Paths may be absolute or relative. A supplied path determines the repository,
so it can be used from outside that repository. No-path invocations use the
caller's repository and retain bare-repository support. Supplied paths require
a worktree and a HEAD commit; homepage URLs do not require HEAD.

## Shared implementation and installation

Keep one executable implementation in `bin/git-browse`. Replace `bin/git-url`
with a relative symlink to `git-browse`. Select default print mode using the
invoked basename, `${0##*/}`, without resolving the executable symlink first.

The existing installer follows source symlinks when copying executable files.
Installed commands may therefore be two regular copies of the same source;
their invoked names still select the correct mode. No installer redesign is
needed. Test both source-tree and installed invocation modes.

Reuse the current git-url URL normalization, path encoding, remote selection,
and file validation logic. Retain git-browse's browser dispatch for macOS,
Windows Git Bash, Linux, WSL with win-browser, and the xdg-open fallback.

## URLs and path handling

Use HTTPS and strip credentials and the `.git` suffix from configured remote
URLs. Support scp-style SSH, ssh://, HTTP, and HTTPS. Use the first configured
fetch URL without applying transport-only insteadOf rewrites. Never expose a
raw credential-bearing URL in output or diagnostics.

Retain provider layouts: GitHub and enterprise hosts use `/blob/SHA/PATH` for
files and `/tree/SHA/PATH` for directories; GitLab uses `/-/blob/` and `/-/tree/`;
Bitbucket uses `/src/SHA/PATH` for either. Preserve the current GitHub-style
fallback for enterprise hosts not identifiable by hostname. A repository-root
directory link uses the provider's directory view at SHA without a path suffix.

Percent-encode path bytes, preserving path separators. Normalize `.` and `..`
and resolve parent-directory symlinks. Preserve final symlinks as file entries,
including symlinks to directories and dangling symlinks, rather than linking
to their targets. Preserve special characters and trailing newlines in paths.
Use literal Git pathspecs, quoted arguments, and option terminators.

## Warnings, errors, and network behavior

Preserve git-url's file warnings: absent from HEAD, staged or unstaged changes
(including assume-unchanged and skip-worktree files), and HEAD not known to be
pushed through cached remote branch refs. Do not hash directories as blobs.
For a directory, warn if it is absent from HEAD or contains uncommitted changes;
the link always shows committed content. Scope directory checks to that path.
The repository root exists as a tree whenever HEAD exists.

Homepage URLs do not depend on HEAD publication or worktree cleanliness, so
skip content and publication warnings in no-path mode.

Remain offline by default except for launching the requested browser.
`--fetch` explicitly refreshes and prunes the selected remote's branch refs;
fetch failure warns and falls back to cached information. Never commit, push,
or modify the index or worktree. Cached refs do not guarantee server access or
availability, and publication through tags alone is not verified.

Warnings go to stderr and do not prevent best-effort URLs or browser opening.
Print mode emits exactly one URL line to stdout and exits 0 on success.
Invalid arguments exit 2; failures preventing URL construction exit 1 without
printing a URL or launching a browser. Browser-launch failures propagate a
nonzero status. Diagnostics identify the invoked command.

## Verification and documentation

Extend the shell integration tests with isolated repositories and local
transports. Keep existing git-url regressions, updating only expectations for
the intentionally added no-path and directory behavior. Cover homepage URLs
from worktrees, subdirectories, bare repos, and unborn repos; directory and
file URLs; explicit root paths; absolute paths from outside a repo; all
provider layouts; remote overrides; malformed arguments; special characters;
directory warnings; source symlinks; and installed invocation-name dispatch.

Use fake browser commands to verify open mode receives the same URL as print
mode, print mode never opens a browser, invalid inputs never open a browser,
and launcher failures are visible. Tests must not open a real browser or use
public network transports.

Update the README and help with the shared interface, permalink behavior,
directory support, optional remote selection, installation behavior, warnings,
and removal of the old positional remote/file/line syntax. Run Bash syntax
checks, the URL and browser integration tests, the installer tests, and
ShellCheck when available. Keep unrelated files unchanged.
