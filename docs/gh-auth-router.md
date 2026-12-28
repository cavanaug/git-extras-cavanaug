# gh-auth-router

`gh-auth-router` is a **Git HTTPS credential helper**, backed by GitHub CLI (`gh`).
It selects credentials without changing the active `gh` account every time you
switch repositories. It replaces the personal script formerly named `gh-auth-hpi`.

There are two independent levels of selection:

1. **Profile:** `GH_CONFIG_DIR` selects a directory containing `gh` configuration,
   for example `~/.config/gh-work` or `~/.config/gh-self`.
2. **Account within that profile:** a username ending in `_<suffix>` handles
   repository owners beginning with `<suffix>-`. Otherwise, the host's active
   account is used.

Separate profiles are the simplest choice for unrelated work and personal
accounts. Suffix routing is useful when one profile contains multiple accounts
whose usernames and organizations follow that convention. You can use either
approach, or combine them.

## Install and configure Git

Requires Bash, Git, GitHub CLI with multi-account support (`gh auth token --user`),
and a `yq` accepting `yq -r EXPR FILE`, such as **mikefarah/yq v4** or Python
`yq` with `jq`. Other programs named `yq` may not be compatible.

From this project's root:

```bash
./install-bin
export PATH="$HOME/.local/bin:$PATH" # Add to your shell startup file if needed.
gh-auth-router --help
```

Configure these sections in `~/.config/git/config` (or `~/.gitconfig` if that is
your global config):

```gitconfig
[credential "https://github.com"]
    helper =
    helper = "!\"$HOME/.local/bin/gh-auth-router\" git-credential"
    useHttpPath = true

[credential "https://gist.github.com"]
    helper =
    helper = "!\"$HOME/.local/bin/gh-auth-router\" git-credential"
```

The empty `helper` resets earlier helpers, so a cached credential or
`osxkeychain` does not answer before this helper runs. `useHttpPath = true`
makes Git send `OWNER/REPO.git`; **suffix routing cannot work without it**.
Gist credentials use the `github.com` account configuration.

Add an equivalent host-specific section for each GitHub Enterprise host you use.
Do not configure this helper for unrelated Git services.

Git appends `get`, `store` or `erase` to the command. Only `get` returns
credentials; `store` and `erase` do nothing because `gh` manages token storage.
Running `git-credential` without an operation also means `get`.

**Migrating the old name:** replace every `gh-auth-hpi` helper reference,
including overrides in `config-self` / `config-work` or other included files.
Those later sections can override your global settings. Install the new command
before deleting the old script. `gh auth setup-git` can replace helper settings
with the stock `gh` helper; recheck your configuration after using it.

## Separate work and self profiles

Each directory has its own `hosts.yml`, active accounts and `gh` settings.
Authenticate separately, choosing the correct browser account each time:

```bash
GH_CONFIG_DIR="$HOME/.config/gh-self" gh auth login --hostname github.com --git-protocol https
GH_CONFIG_DIR="$HOME/.config/gh-work" gh auth login --hostname github.com --git-protocol https

GH_CONFIG_DIR="$HOME/.config/gh-self" gh auth status
GH_CONFIG_DIR="$HOME/.config/gh-work" gh auth status
```

Let `gh auth login` manage the files and tokens; do not copy tokens into YAML.
The helper supports both tokens in `hosts.yml` and normal OS credential-store
tokens, using `gh auth token --hostname HOST --user ACCOUNT` when necessary.
Profiles separate configuration, not OS security boundaries: the same host/user
may share an OS credential-store entry.

### Select a profile for one command

The environment variable must reach **the command doing authentication**:

```bash
GH_CONFIG_DIR="$HOME/.config/gh-work" git clone https://github.com/acme-tools/project.git
GH_CONFIG_DIR="$HOME/.config/gh-work" git fetch
GH_CONFIG_DIR="$HOME/.config/gh-work" gh pr list
GH_CONFIG_DIR="$HOME/.config/gh-work" gh-auth-router whoami
```

`GH_CONFIG_DIR=... gh auth login` affects only that login invocation. It does
not select the profile for later commands.

### Select a profile for a shell or directory

```bash
export GH_CONFIG_DIR="$HOME/.config/gh-work"
# Subsequent git, gh, lazygit, and gh-auth-router processes inherit this profile.
```

For directory-based selection, set the same variable through your existing
environment manager. For example, use a direnv `.envrc` in your work tree:

```bash
export GH_CONFIG_DIR="$HOME/.config/gh-work"
```

Run `direnv allow` after reviewing that file and enable direnv's shell hook.
Use `gh-self` in your personal tree. With mise, the equivalent entry in an
active, trusted `mise.toml` is:

```toml
[env]
GH_CONFIG_DIR = "{{env.HOME}}/.config/gh-work"
```

Your environment manager must be active in the shell launching Git or `gh`;
an IDE or GUI launched elsewhere may not inherit this variable.

Optional Bash/Zsh convenience functions select profiles just for `gh`:

```bash
gh-work() { GH_CONFIG_DIR="$HOME/.config/gh-work" gh "$@"; }
gh-self() { GH_CONFIG_DIR="$HOME/.config/gh-self" gh "$@"; }
```

These do **not** select the profile for a subsequent `git fetch`.

### Git includeIf is separate from shell environment selection

Use Git's `includeIf` to choose commit name/email/signing settings by checkout
directory. It does not export `GH_CONFIG_DIR` and cannot change how standalone
`gh` commands authenticate.

For example, in your global Git config, load personal defaults first and work
overrides second:

```gitconfig
[include]
    path = ~/.config/git/config-self
[includeIf "gitdir:~/src/work/"]
    path = ~/.config/git/config-work
```

Put the appropriate `[user]` name/email/signing settings in each included file.
The condition applies inside existing repositories, not to an initial clone.
Use the one-command environment assignment when cloning.

If you want Git-only profile selection without an environment manager, put a
profile-specific helper in your existing work or self include:

```gitconfig
# ~/.config/git/config-work, included for repositories under your work directory:
[credential "https://github.com"]
    helper =
    helper = "!GH_CONFIG_DIR=\"$HOME/.config/gh-work\" \"$HOME/.local/bin/gh-auth-router\" git-credential"
    useHttpPath = true
```

Use `gh-self` in the personal include. This fixed helper assignment overrides
any inherited `GH_CONFIG_DIR` **for Git only**. Still select `GH_CONFIG_DIR`
separately for `gh`. Prefer one clear selection strategy to conflicting
shell and Git-only overrides.

## Suffix routing within one profile

Log in with each actual GitHub account in the same profile, then select the
default account:

```bash
export GH_CONFIG_DIR="$HOME/.config/gh-work"
gh auth login --hostname github.com --git-protocol https  # e.g. developer
gh auth login --hostname github.com --git-protocol https  # e.g. developer_acme
gh auth switch --hostname github.com --user developer
```

With those example usernames:

| HTTPS repository path | Selected account |
| --- | --- |
| `acme-tools/project.git` | `developer_acme` |
| `acme-platform/service.git` | `developer_acme` |
| `developer/dotfiles.git` | active account (`developer`) |
| `other-org/project.git` | active account (`developer`) |
| no path supplied | active account (`developer`) |

The suffix is everything after the username's **last underscore**. Matching is
case-sensitive and starts at the beginning of the repository path: `acme/`
does not match `acme-`. Account names are real GitHub usernames, not arbitrary
profile aliases. No mapping between `work` / `self` directory names and
organization names is implied.

Avoid multiple accounts with the same matching suffix. If that happens the
helper warns on stderr and uses the first matching account returned by `yq`.
Switching the active account changes the fallback, not suffix matches.

This routing affects **Git HTTPS authentication only**. It does not reroute
`gh pr`, `gh api`, or other `gh` commands by organization. For those, select an
appropriate profile or use `gh auth switch` within that profile.

## Environment and precedence

- `GH_CONFIG_DIR`: profile directory for both `gh` and this helper.
- Without it: `${XDG_CONFIG_HOME}/gh`, or `~/.config/gh` if XDG is unset.
- `GH_TOKEN`, then `GITHUB_TOKEN`: override stored accounts for `github.com`
  (including Gists) and `*.ghe.com`.
- `GH_ENTERPRISE_TOKEN`, then `GITHUB_ENTERPRISE_TOKEN`: corresponding overrides
  for other GitHub Enterprise hosts.
- `GH_USER` is **not** a selector supported by this helper or `gh`.
- `GH_HOST` can select a host for some `gh` commands; this helper uses the host
  supplied by Git, or by the remote/argument for `whoami`.

When an applicable token variable is set, the helper delegates to `gh` instead
of suffix routing. A token is a credential, not a work/self profile name.
Unset applicable token overrides when configuring profiles or when you expect
stored-account routing. Never commit tokens or real `hosts.yml` files.

If account discovery or token lookup fails (including missing/incompatible
`yq`), credential requests fall back to `gh auth git-credential get`.
**Fallback may use the active account rather than the suffix-selected account.**
The helper does not perform a network check to verify a token is valid or
authorized for a repository.

## Diagnose selection safely

```bash
gh-auth-router whoami                      # Uses remote.origin.url
gh-auth-router whoami github.com           # Host default; ignores the repo path
GH_CONFIG_DIR="$HOME/.config/gh-work" gh-auth-router whoami
git config --show-origin --get-all credential.https://github.com.helper
git config --get-urlmatch credential https://github.com/acme-tools/project.git
```

`whoami` prints the host and selected username, never a token. Without a
supported origin URL it reports the default `github.com` account. It recognizes
HTTPS, `git@host:owner/repo.git` and `ssh://git@host/owner/repo.git` origins.
An SSH origin can be inspected, but **SSH pushes/fetches use SSH keys, not this
credential helper**.

With an environment-token override, `whoami` reports the variable's name rather
than guessing its account. A `(no valid token)` result means no token could be
retrieved locally, not that an API validation was attempted.

`whoami` describes this helper's routing, not earlier credential caches, Git
configuration overrides, or the eventual fallback identity. Actual
`git-credential` / `git credential fill` output contains a password/token:
do not paste it into logs or issues.

`gh-auth-router token` prints the credential helper's selected token to stdout,
using the origin's host and path just like `whoami`. Use `gh-auth-router token
github.com` to select the host default without path routing. Environment-token
overrides and fallback to `gh` follow the credential helper's behavior. The
command exits nonzero if no token is returned. Treat its output as a secret.

Git commit identity (`user.name`, `user.email`, signing keys) is independent of
authentication and must be configured separately.

Reference: [GitHub CLI environment](https://cli.github.com/manual/gh_help_environment),
[login](https://cli.github.com/manual/gh_auth_login),
[switch](https://cli.github.com/manual/gh_auth_switch),
and [token lookup](https://cli.github.com/manual/gh_auth_token).
