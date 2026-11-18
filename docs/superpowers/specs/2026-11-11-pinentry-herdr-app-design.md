# Dual-backend pinentry routing

## Goal

Support both the existing `herdr` CLI and the installed `herdr-app` / `herdr-core` CLI without changing the GPG configuration or the existing Assuan transport. The user approved this design in the conversation.

## Routing

Resolve the requesting tty from `--ttyname` or `GPG_TTY`. Inspect processes attached to that tty, not the environment inherited by gpg-agent. Preserve the legacy `HERDR_SOCKET_PATH` / `HERDR_PANE_ID` mapping. Also discover `HC_TERMINAL_ID` and its core connection context (`HC_TERMINAL_SOCKET` and `HC_SCOPE`) from those processes.

For the app backend, use the discovered core context to get the terminal's facts with `herdr-core get`. Resolve its visible pane using `herdr-app ls`. Terminal IDs are core-local: do not equate a bare `t1` with every machine's `t1`. Use the terminal's space/tab labels and the app's qualified addresses to disambiguate, and reject unresolved ambiguity. The installed Windows app exposes WSL terminals under machine-qualified addresses such as `localhost/t17`.

Choose the innermost terminal context when a process carries both legacy and core variables; verify candidates against the requesting tty and live backend facts. Do not select the app's currently focused pane as a substitute for a missing mapping.

## Foreground policy

Plain shell-only foregrounds use normal pinentry inline. Any foreground non-shell, including an app sharing a shell wrapper's foreground process group, uses a sibling pane. Missing or uncertain process information also selects a sibling. Preserve the existing legacy implementation. For core terminals, inspect Linux process-group information rather than relying solely on `foreground.name`, which can report `bash` while OpenCode owns the screen.

## Prompt lifecycle

Reuse `--pane-child`, private FIFO transport, and Assuan ttyname rewriting for both backends. Prepare FIFOs before app launch because `pane.split` can start the helper immediately. Pass the helper and its arguments as a JSON argv array, not a shell command. Target the resolved original pane explicitly with `herdr-app do pane.split`, direction `down`. The app CLI has no split-ratio argument; retain the legacy adaptive ratio only for the legacy backend.

Record the returned prompt pane immediately and install cleanup before launch. Explicitly focus the prompt, then restore the original pane and close only the created prompt pane when it exits or startup fails. Cleanup must not leave FIFO readers/writers running or temporary files behind. Signals terminate the wrapper after cleanup, rather than resuming the prompt flow.

Failures before a prompt is created use the configured normal-pinentry fallback. Failures after creation clean up and report an Assuan error without starting a second, potentially overlapping prompt. A launch that cannot be safely mapped never acts on another terminal.

## Constraints and security

- Continue supporting Linux and WSL; native Windows pinentry is outside scope.
- Keep the existing executable and configuration knobs.
- Use Python 3's JSON library, already used by the wrapper, for app JSON parsing and argv encoding.
- Backend discovery commands must not consume Assuan stdin or write diagnostics to Assuan stdout.
- Never send passphrases via app commands, command-line arguments, logs, or persisted files. Only the existing FIFO protocol carries pinentry responses.
- Do not restart cores, open the app, change layouts/settings, install binaries, or modify GPG configuration during implementation.

## Verification

Keep all legacy regression tests. Add isolated app/core mocks and fake proc fixtures for app routing, Windows/WSL qualified IDs, duplicate terminal IDs, stale inherited environment, plain shells, wrapper-plus-app process groups, unknown foreground state, absent app/core, malformed JSON, split/startup failures, explicit focus restoration, FIFO cleanup, and argument preservation. Tests must never contact the user's running app or core. Document dependencies and both backends in the README.
