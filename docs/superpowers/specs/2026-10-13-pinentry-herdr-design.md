# pinentry-herdr

A gpg `pinentry-program` for agents running inside herdr, especially over SSH where GUI pinentry is unavailable and `pinentry-curses` in the agent's pane is unusable.

Date: 2026-10-13

## Problem

gpg-agent launches pinentry as its own child. The requesting tty is the agent's herdr pane. `pinentry-curses` / `pinentry-tty` on that tty fight the agent. A GUI pinentry works locally but not on a remote herdr attach with no usable display.

## Goals

- When the requesting tty belongs to a herdr pane, open a sibling pane, run `pinentry-tty` as that pane's foreground process, focus it so a human can type, then restore focus and close the pane.
- When the tty does not map to herdr, exec a normal pinentry so this binary can be the global `pinentry-program`.
- Do not implement GETPIN/CONFIRM. Assuan stays between gpg-agent and a real pinentry.

## Non-goals

- Herdr plugin or in-pane custom UI.
- Assuan parser / proxy (no reading gpg-agent stdio except by the child pinentry).
- macOS/Windows tty discovery. v1 is Linux `/proc` (including WSL).
- Writing password bytes into herdr scrollback.
- Auto-editing `gpg-agent.conf`.

## Architecture

`pinentry-herdr` is a PATH binary. gpg-agent invokes it with Assuan on stdin/stdout.

It does not read Assuan. Requesting tty comes from argv `--ttyname`, else `GPG_TTY`. gpg-agent normally passes `--ttyname` when the client has a tty. If both are missing, fall through.

Map that tty to a herdr session by scanning `/proc` for a process whose fd 0 is that pts and whose environ contains both `HERDR_SOCKET_PATH` and `HERDR_PANE_ID`. Export `HERDR_SOCKET_PATH` so the `herdr` CLI targets that session.

Then either:

1. Split a sibling of `HERDR_PANE_ID`, exec `pinentry-tty` as that pane's foreground process with Assuan on two fifos (stdio cannot be the PTY), then restore focus and close; or
2. Exec a fallback pinentry with the original stdio and argv.

`--ttyname` on our argv is the requesting pane. The value passed to `pinentry-tty` is the prompt pane. Other argv (`--display`, `--ttytype`, …) is forwarded unchanged except `--ttyname` is replaced.

## Components

hg-extras-style layout:

| Path | Role |
|---|---|
| `bin/pinentry-herdr` | pinentry-program |
| `install-bin` | copy `bin/*` to `~/bin` (or dest arg) |
| `README.md` | `pinentry-program` one-liner + reload |
| `bin/tests/test_pinentry_herdr.sh` | self-check with fake `herdr` / `pinentry-tty` / `/proc` |

No config file. Optional env:

- `PINENTRY_HERDR_FALLBACK` — pinentry to exec when not using herdr
- `PINENTRY_HERDR_PINENTRY` — pinentry for the herdr path (default `pinentry-tty`)
- `PINENTRY_HERDR_PROC` — proc root (default `/proc`); tests point this at a fake tree

## Data flow

```
gpg-agent
    │  Assuan (stdio)
    ▼
pinentry-herdr
    │  --ttyname / GPG_TTY
    ▼
/proc: fd0 == pts → HERDR_SOCKET_PATH, HERDR_PANE_ID
    │
    ├─ no mapping → exec fallback pinentry (same stdio/argv)
    │
    └─ mapping
         resolve pinentry-tty (must exist, must not be us)
         herdr pane split --pane $HERDR_PANE_ID --direction down --ratio 0.8 --focus
         new pane id from JSON `.result.pane.pane_id`
         wait until process-info has shell_pid
         two fifos splice gpg-agent stdin and stdout
         herdr pane run: exec pinentry-herdr --pane-child <in> <out> <ready> pinentry-tty
         pane-child execs pinentry-tty with those fifos on stdin/stdout
         --ttyname $(tty) so the prompt uses the pane (stdio is the fifo, not a tty)
         user types in the focused pane
         pinentry-tty exits
         herdr pane focus --direction up --pane <prompt>
         herdr pane close <prompt>
         exit with pinentry-tty status
```

Herdr's `process-info.tty` is currently always null; do not depend on it. Herdr's CLI has no focus-by-id (`herdr pane focus` is directional only). Always split `down`, then restore with `--direction up --pane <prompt>` before close.

## Fallback

Exec (no pane) when, *before* the prompt pane exists: no `--ttyname`/`GPG_TTY`, no proc hit with both herdr env vars, `herdr` missing or not talking to that socket, pinentry-tty missing or is us, or split/process-info/tty resolve failed.

Once the prompt pane exists, do not fall back. A pinentry-tty failure is a failed pinentry so gpg-agent does not double-prompt.

Fallback binary: `PINENTRY_HERDR_FALLBACK` if set, else `pinentry-curses`. Never exec a binary whose realpath is us. If the fallback is missing or is us, write a short Assuan `ERR` to stdout and exit 1.

## Error handling

`trap` on `EXIT`/`INT`/`TERM`: if we created a pane, `herdr pane focus --direction up --pane <prompt>`, then `herdr pane close <prompt>`. Ignore herdr errors in the trap. Exit status is `pinentry-tty`'s status, not the trap's.

`herdr pane run` / JSON parse failures: fallback if no pane yet; trap-cleanup + fail if a pane exists.

## Testing

`bin/tests/test_pinentry_herdr.sh` — no gpg-agent, no live herdr. Fake `herdr` and `pinentry-tty` on `PATH`, fake `/proc` (fd0 → a pts, environ with the two herdr vars).

Assert:

1. Mapped tty → split, run `pinentry-tty` in the new pane, then focus original + close; Assuan stdio reaches the fake pinentry.
2. Unknown tty → exec fallback, no `herdr pane split`.
3. Fallback realpath is us → Assuan `ERR`, no recurse.
4. Split fails before the pane exists → fallback, not a hard fail.

Manual (not automated): inside herdr, `gpg -d` a test ciphertext and confirm the prompt pane opens, takes focus, closes, and restores the agent pane.

## Install

```
./install-bin
```

`~/.gnupg/gpg-agent.conf`:

```
pinentry-program /home/<user>/bin/pinentry-herdr
```

Then `gpgconf --reload gpg-agent`. Agents need a real tty (`GPG_TTY` or gpg-agent's `--ttyname`).
