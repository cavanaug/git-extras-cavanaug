# git-extras

Git hooks and PATH utilities.

## Layout

```text
git-extras/
  install-hooks             # hooks → ~/.config/git/hooks (or dest)
  install-bin               # utilities → ~/.local/bin (or dest)
  install                   # stub pointing at the two above
  bin/                      # PATH utilities (gh-auth-router, git-browse, git-colorize, git-url, lg)
  hooks/                    # user hooks (prepare-commit-msg, pre-push)
```

Git runs `git-*` on `PATH` as subcommands (`git browse`, `git colorize`). Hooks install **user-wide** via `core.hooksPath`, not per-repo.

## Install

Install utilities to `~/.local/bin` by default, or choose another directory:

```bash
./install-bin
./install-bin /other/dir
```

Ensure `~/.local/bin` is on `PATH`. After `./install-bin`, remove or replace the `~/bin` originals of `git-browse`, `git-colorize`, and `lg`, **or** ensure `~/.local/bin` precedes `~/bin` on `PATH` — otherwise the shell keeps resolving the stale copies.

Install hooks to `git config --global core.hooksPath`, or `~/.config/git/hooks` if that is unset (and set `core.hooksPath` in that case):

```bash
./install-hooks
./install-hooks /other/hooks
```

Passing an explicit destination copies files only; it does not change `core.hooksPath`.

## Test

```bash
./bin/tests/test_install_bin.sh
./bin/tests/test_gh_auth_router.sh
./bin/tests/test_git_url.sh
./bin/tests/test_git_browse.sh
./hooks/tests/test_install_hooks.sh
./hooks/tests/test_prepare_commit_msg.sh
```

## Tools

- **gh-auth-router** — Git HTTPS credential helper backed by `gh`, with `GH_CONFIG_DIR` work/self profiles and organization-prefix account routing. See [setup and usage](docs/gh-auth-router.md).
- **lg** — wrap lazygit, caching git auth for the current repo (or recent lazygit projects) first. `--cache-only` skips launching lazygit.
- **git browse** — open the repository homepage, or a file/directory permalink. Use `--print-url` to print instead. Supports GitHub/enterprise, GitLab, and Bitbucket; homepage mode also works in bare repos.
- **git colorize** — run a git command (or filter a pipe) and color errors/warnings/success lines.
- **git url** — print the same URL without opening a browser; shares the `git browse` implementation.
- **prepare-commit-msg** — generate an AI commit message with `llm` unless `AICOMMIT=false` or the message was passed with `-m`.
- **pre-push** — refuse pushes of `sandbox/*` branches.

### git browse and git url

Requires Bash, Git, and standard Unix utilities (including `readlink`). After
installing with `./install-bin`, use `git browse` / `git-browse` to open a URL
or `git url` / `git-url` to print it. Before installation, use `./bin/git-browse`
or `./bin/git-url` directly. The source `git-url` is a relative symlink to
`git-browse`; the installer copies the shared implementation under both names.
The invoked name selects the default output mode.

```bash
git browse                          # Repository homepage
git browse docs                     # Directory at HEAD
git browse docs/file.md              # File at HEAD
git browse --print-url docs/file.md  # Print instead of opening
git url                             # Print the homepage URL
git url docs                        # Print a directory permalink
git url /absolute/path/to/repo/docs/file.md
git url --fetch docs/file.md
git browse --remote upstream docs/file.md
git browse -- -file.md
```

With **no path**, use the caller's repository homepage, even when called from a
subdirectory. This mode also works in bare repositories and repositories with
no commits. An explicit `.` instead links to the current directory at HEAD.

A file or directory's location determines the repository, so you can supply an
absolute or relative path from any directory. Path links require a worktree
with a HEAD commit and use the full commit SHA, not a moving branch. A final
symlink links to its own Git entry, not its target; directory symlinks are also
treated as file entries. SSH and HTTP(S) remote URLs become HTTPS links without
embedded credentials. Spaces and URL metacharacters in paths are percent-encoded.

The selected remote defaults to the current branch's configured remote, falling
back to `origin`. Most invocations need no remote option. Use `--remote NAME`
to select another hosted copy, such as the original project rather than a fork.
The first configured fetch URL is used for the web link, ignoring transport-only
`url.*.insteadOf` rewrites. GitHub and enterprise hosts use `/blob/` for files
and `/tree/` for directories; GitLab uses `/-/blob/` and `/-/tree/`; Bitbucket
uses `/src/` for both. Hosts not identifiable as GitLab or Bitbucket use the
GitHub layout.

**Migration:** the old `git browse REMOTE FILE LINE...` positional syntax is
removed. The optional positional argument is now always a path. Use
`git browse --remote NAME PATH`; line-number arguments are no longer accepted.

The URL alone goes to **stdout**, making it easy to capture:

```bash
url=$(git url docs/file.md)
# Equivalent: url=$(git browse --print-url docs/file.md)
```

Warnings go to **stderr** if the requested file or directory has uncommitted
changes, is absent from HEAD (untracked or newly added), or HEAD is not known to
be pushed to the selected remote. Directory checks include untracked descendants
but exclude unrelated changes elsewhere in the repository and ignored-only
content in existing directories. The URL always points to committed content,
not changes on disk. For paths absent from HEAD, the best-effort URL will not
resolve. Warnings do not prevent printing the URL or opening the browser.

Even an unrelated unpushed commit requires a warning: this exact commit
permalink needs HEAD published, not just an older version of the path.
**Homepage URLs skip these checks** because they do not refer to a specific
commit or path.

**Offline by default:** push checks use cached remote-tracking branch refs,
which may be stale. `--fetch` refreshes and prunes the selected remote's branch
refs before checking. A failed fetch warns and falls back to cached information.
Publication through tags alone, web permissions, and server availability are
not verified. No invocation commits or pushes changes, and only `--fetch`
contacts the Git remote. Opening a browser naturally loads the requested web page.

Exit status is **0** when the URL is printed or the browser launcher succeeds,
including warnings, **1** when an error prevents URL construction, and **2** for
invalid arguments. A browser-launch failure returns the launcher's nonzero status.

Maintainer notes: [shared CLI design](docs/superpowers/specs/2026-11-05-git-browse-design.md)
and [implementation plan](docs/superpowers/plans/2026-11-05-git-browse.md).
