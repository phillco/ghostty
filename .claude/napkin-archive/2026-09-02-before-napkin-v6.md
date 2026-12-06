# Napkin

## Corrections
| Date | Source | What Went Wrong | What To Do Instead |
|------|--------|----------------|-------------------|
| 2026-03-30 | user | Started feature exploration before switching the repo base to upstream main | Rebase workflow decisions first: move local work back to `origin/main` before implementing new Ghostty features unless the user says to stay on the custom branch |
| 2026-03-30 | self | Used an ambiguous push refspec (`main:main`) when syncing the fork, which matched the stale remote-tracking ref instead of the local branch | When force-syncing a fork branch, use explicit refs like `refs/heads/main:refs/heads/main` and verify with `git ls-remote` |
| 2026-03-30 | self | Tried to run `macos/build.nu` before confirming Nushell was installed, then fumbled the first `osascript` absolute-path quoting | If `nu` is unavailable, mirror the script's `env -i ... xcodebuild` invocation directly; for AppleScript bundle-path tests, use a heredoc with `POSIX file` targeting |
| 2026-03-30 | self | Named new AppleScript commands with the verb `move`, which collides with AppleScript's built-in `move` command and fails at parse time | Avoid reserved AppleScript verbs for custom commands; prefer distinct names like `promote to new window` / `promote to new tab` |
| 2026-03-30 | user | Local Ghostty verification runs stole focus on the active desktop | Do GUI-affecting build/runtime verification on a remote Mac when possible; don’t keep iterating locally once focus disruption is apparent |
| 2026-03-30 | self | Assumed remote AppleScript verification over SSH would behave like a local session | On macOS, AppleEvents sent from SSH can be attributed to `/usr/libexec/sshd-keygen-wrapper` and stall on TCC automation approval even inside an Aqua session; treat headless remote AppleScript verification as a separate permission problem |
| 2026-03-30 | self | Rsynced three changed files to the remote repo root instead of their real `macos/...` paths, so the first rebuild was validating stale sources | When syncing targeted files to another checkout, send each file to its exact destination path or use `rsync --relative`; don’t assume directory structure is preserved automatically |
| 2026-03-30 | self | Tried to force pane promotion through an app-level AppleScript command even though AppleScript naturally dispatched `promote` to the terminal object, leading to misleading compile-vs-runtime behavior | For terminal actions that conceptually act on one terminal, define the command on `terminal` and script it like `promote <terminal> to ...`, mirroring the existing `split <terminal> ...` pattern |
| 2026-03-30 | self | Tried to prove the new Window-menu items through Accessibility even though the live AX menu tree still omitted the rebuilt custom titles | When Ghostty's AX menu enumeration disagrees with the rebuilt nib, verify the underlying action path directly and treat the AX menu dump as inconclusive |
| 2026-04-09 | self | Assumed a new `Justfile` run wrapper could be end-to-end verified immediately, but local `zig build run` already fails here with undefined Darwin symbols while linking Zig's build runner | Treat `just` as a thin wrapper over repo-native commands in this checkout and distinguish wrapper validation from underlying local Zig/Xcode environment failures |
| 2026-04-09 | self | Ported `macos/build.nu` into the repo `Justfile` but initially kept `SYMROOT=macos/build`, which Xcode resolved relative to the `macos/` project dir and nested outputs under `macos/macos/build` | When invoking `xcodebuild -project macos/Ghostty.xcodeproj` from repo root, use `SYMROOT=build` to keep outputs in `macos/build` |

## User Preferences
- Keep progress updates concise and concrete.

## Patterns That Work
- Use `zig build` flows for macOS app changes instead of `xcodebuild`.
- When rebasing this Ghostty branch onto newer upstream, drop the stale pre-upstream AppleScript stack and replay only the later AX fixes; current AppleScript code lives under `macos/Sources/Features/AppleScript/`.
- Ghostty already has split drag/reparent support in `BaseTerminalController`; promoting a pane to its own window can likely reuse `ghosttySurfaceDragEndedNoTarget` / `TerminalController.newWindow(tree:)` rather than inventing a new split primitive.
- On remote Tahoe hosts, Ghostty’s Xcode build can fail until `xcode-select` points at `/Applications/Xcode.app/Contents/Developer`, `xcodebuild -runFirstLaunch` has been run, and `zig-out/share` is present for app resource copying.
- If `nu` is unavailable locally, mirroring `macos/build.nu` with direct `env -i ... xcodebuild` invocation is the right fallback for Ghostty macOS builds in this repo.
- Tab context-menu feature wiring lives in `TerminalWindow.configureTabContextMenuIfNeeded` for item insertion and `TerminalController` for the action/validation behavior; add sibling menu items in both places to keep tab-targeting correct.

## Patterns That Don't Work
- Rebasing the old AppleScript implementation directly onto current `origin/main`; `macos/Ghostty.sdef` and the AppleScript wrapper types have diverged enough that it creates stale conflicts.

## Domain Notes
- Ghostty macOS AppleScript support is defined via `macos/Ghostty.sdef` and Swift AppleScript command/object specifier handlers.

- Added AppleScript enum/property mapping for terminal tab colors (`tab color`) using FourCharCode in `TerminalTabColor` + `ScriptableTerminal`.
- `osacompile` against the installed Ghostty app is not a reliable validation for newly-added dictionary terms in local source changes; validate via `sdef zig-out/Ghostty.app` after `zig build`.
| 2026-03-24 | self | Misquoted mktemp path while launching GUI test app and passed a literal XXXXXX config path | When creating temp config files in shell wrappers, verify the expanded path before launch or print it immediately |
