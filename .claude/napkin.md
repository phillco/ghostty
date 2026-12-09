# Napkin Runbook

## Curation Rules
- Keep recurring guidance, ordered by importance; at most ten entries per category.
- Each entry records a date and a concrete Do instead action.

## Execution & Validation
1. **[2026-10-31] Preserve the active desktop and app.**
   Do instead: keep rebases and builds in isolated worktrees; do not launch, install, restart, or edit live config when Phil forbids affecting the running instance. GhosttyTests has a TEST_HOST and launches Ghostty; use standalone pure Swift tests until app testing is authorized.
2. **[2026-10-31] Match upstream Zig exactly.**
   Do instead: inspect build.zig.zon before building; use an isolated matching toolchain during validation, or upgrade the global compiler when explicitly requested. Phil authorized the Homebrew upgrade to 0.17.0; zsh and Fish both resolve it. The port uses mutex lockUncancelable(global.io()) / unlock(global.io()).
3. **[2026-10-31] Follow macos/AGENTS.md for app builds.**
   Do instead: rebuild the core with zig build -Demit-macos-app=false after core changes, then use macos/build.nu; if Nushell is absent, mirror its env -i xcodebuild invocation with an absolute SYMROOT (or SYMROOT=build from repo root).
4. **[2026-03-30] Bound AppleScript build verification.**
   Do instead: inspect sdef on the built bundle; installed dictionaries can be stale. Treat remote AppleEvents over SSH as a separate TCC permission problem, and inconclusive AX menu dumps as inconclusive.

5. **[2026-11-06] Build and install the fork only with `ghostty-rebuild`.**
   Do instead: `ghostty-rebuild build` (m5-studio, ReleaseFast core, Developer ID signing locally), then Phil runs `ghostty-rebuild install` from another terminal app. Never copy over a running `~/Applications/Ghostty Phil.app` (broke accessibility), and never build the core without `-Doptimize=ReleaseFast` (a Debug core produced a 63 MB slow build).

6. **[2026-11-07] Zig test runs are heavy compute, even filtered.**
   Do instead: brief agents to run `zig build test` on m5-studio (isolated Zig at ~/src/buildbox/ghostty-msgjump-tools/zig) or locally only as `nice -n 15 … -j2 -Dtest-filter=…`; a first local test build took the laptop to load 32.
7. **[2026-11-07] Launch test apps with a clean environment.**
   Do instead: `env -i HOME=… USER=… PATH=/usr/bin:/bin open -g -a APP`. `open` hands the caller's env to the app, and CLAUDECODE makes zsh skip Fish. Remote AppleEvents over SSH hang on a TCC prompt; have the app quit itself from its own shell instead.

6. **[2026-11-07] Local zig builds/tests overload the laptop (load 30+).**
   Do instead: run Zig tests on m5-studio (rsync to ~/Library/Caches/offload/, isolated Zig 0.17.0 under ~/src/buildbox/ghostty-msgjump-tools/zig) or locally with `nice -n 15 zig build test -j2 -Dtest-filter=...`; never a full local `zig build`; let `ghostty-rebuild build` prove the core compiles. Run the filtered test binary from .zig-cache/o/*/ghostty-test to see pass counts (cached runs print none).

7. **[2026-11-07] Unfiltered `zig build test` also runs `xcodebuild test` (app-hosted).**
   Do instead: always pass -Dtest-filter, or run the built .zig-cache/o/*/ghostty-test binary directly for the whole Zig suite.

8. **[2026-11-07] Never start `ghostty-rebuild install` with `launchctl submit`.**
   Do instead: build and stage, then ask Phil to run `ghostty-rebuild install` (agents may not quit, relaunch or install over a terminal app; the tool refuses under agent env vars). `-t` is still allowed. `launchctl submit` jobs are KeepAlive, so launchd re-ran the install eight times, restarting Ghostty Phil each time; split layouts were lost.

9. **[2026-11-07] Other sessions edit this thread's session-log issue.**
   Do instead: fetch the current body (`gh-agent issue view N --json body`) and merge it before every `issue edit -F`; editing from a local copy erased another session's entries.

10. **[2026-11-14] Restoration logs: `version not supported: expected=1` is the quick terminal, not a window.**
   Do instead: count `restoreWindowWithIdentifier` lines for windows; terminal windows log `expected=5`. Ghostty's own `saved terminal state` lines are debug-level and not persisted by default. Test WindowSnapshot only on the second launch after install (the old binary's quit writes no snapshot).

11. **[2026-12-02] VerticalTabs Swift tests: bedroom-mini, not studio, and no dSYM.**
   Do instead: copy a GhosttyKit.xcframework + zig-out/share built on studio (`zig build -Demit-macos-app=false`, isolated Zig) to bedroom-mini and run `xcodebuild test -only-testing:GhosttyTests/VerticalTabs*` with `DEBUG_INFORMATION_FORMAT=dwarf`. Studio's XCTest runner hung under load; bedroom-mini's disk runs ~2 GB free, and the dSYM step filled it. Script: `~/.local/share/ghostty-e2e/vtabs-proj/harness/` (nas GUI) README.
   [2026-12-06] Studio ran all 15 VerticalTabs* classes (429 tests) in ~2m, no hang: stage with rsync, GhosttyKit from `zig build -Demit-macos-app=false` (Zig at `~/src/buildbox/ghostty-msgjump-tools/zig/bin`), xcodebuild with `-only-testing:GhosttyTests/<Class>` per class (recipe: `~/.local/share/ghostty-e2e/vt-drag-and-groups/rt.sh`). Rebuild GhosttyKit whenever `include/ghostty.h` changed (md5 it against the staged one).

12. **[2026-12-07] `apprt.action.CValue` has a comptime size guard (now 32 bytes on 64-bit).**
   Do instead: pass big action payloads by pointer via a wrapper struct with `pub const C = *const T` + `cval()` (`@hasDecl` rejects bare pointer types); bump the guard deliberately and keep ghostty.h field order identical.

13. **[2026-12-08] Update UI and idle auto-restart are testable without a feed or a staged build.**
   Do instead: Debug builds take `defaults write <bundle> GhosttyUpdateSimulator staged|stagedPaused|stagedDirty|stagedFailed|autoUpdate|autoUpdatePaused`; `autoUpdate`'s restart calls `NSApp.terminate`, so with `auto-update-idle-relaunch = true` and `auto-update-idle-minutes = 1` the real idle gate runs on nas. Harness: `~/.local/share/ghostty-e2e/auto-update/harness/` (scenario.sh; cap.sh takes extra width because popovers overhang the window). `proc_pidinfo(PROC_PIDTBSDINFO)` can't read root processes (`login`, `sudo`); use `sysctl(KERN_PROC_ALL)` for tty process scans.
   [2026-12-08] Update Swift tests on studio in ~3m: reuse a staged `GhosttyKit.xcframework` whose `include/ghostty.h` md5 matches (`~/Library/Caches/offload/*/src`), `cp -Rc` it into a fresh offload dir, then `xcodebuild test -only-testing:GhosttyTests/IdleRestartTabGuardTests …` (recipe shape: vt-drag-and-groups/rt.sh with H=studio). `ag` hosts are children of `agent-spawner`, not of the tty's `ag`, so the lone-`ag` tty check holds while a turn runs.
   [2026-12-08] Titlebar pill screenshots without input: `~/.local/share/ghostty-e2e/pill-color/` (nas-shot.sh SIM NAME, sheet.py crops the titlebar into a contact sheet; studio GhosttyKit reuse in rt.sh). The `slowDownload`/`happyPath` sims stop at Update Available until clicked. Talon captures are P3, so sRGB fills read shifted (~8% darker).

14. **[2026-12-08] OSC 133 behaviour differs per shell; test against real bytes.**
   Do instead: record a PTY transcript per keystroke (python `pty.fork`, answer `ESC[c`/`ESC[6n`, `TERM=xterm-256color` for zsh or it drops RPROMPT, `fish_history=…` so fish history stays clean) and replay it through `t.vtStream()` in a Zig test (see `promptState` fish/zsh/bash tests). Fish 4.x re-sends 133;B after redrawing its prompt; bash/zsh PS2 send `P;k=s`+B; unmarked right prompts land in `.input` cells and read as typed input (fail closed); only `P;k=r`-marked ones count as prompt [2026-12-08]. Ghostty's shell integration doesn't mark right prompts yet. Live check: nas `~/tmp/autoupdate-e2e/fishe2e.sh` (fish 4.9.2 copy in `bin/`, config in `xdg-fish/`); key codes come out in nas's layout, and stray system dialogs can sit mid-window, so click the window's left edge to focus.

15. **[2026-12-08] Darwin `AF_UNIX` datagram sockets deliver no `SO_TIMESTAMP(_MONOTONIC)` cmsg; zsh doesn't word-split `$var`.**
   Do instead: stamp receipt on a private reader queue before hopping to main (`TabNavSocket`); pass test class lists to `rt.sh` as an array (`"${classes[@]}"`). Bench harness for the nav socket/scrub: `~/.local/share/ghostty-e2e/tabswitch-fix-20261208/harness/` (measure.py runs in Talon on nas).
16. **[2026-12-08] Talon's `mouse_click(button=2)` and `key("cmd-[")` never reached Ghostty on nas; History needs a 2 s dwell.**
   Do instead: post real CGEvents from a tiny Swift helper run by the Talon harness (`midclick`, `cmdkey` in `~/.local/share/ghostty-e2e/tabswitch-fix-20261208/harness/`). Let a base tab sit >2 s (`tab-history-visit-dwell`) before testing Back. SwiftUI's `accessibilityHitTest` nodes answer AX getters only by selector (`perform`), not via `as? NSAccessibilityProtocol`. Studio has no zig: build the xcframework locally and rsync it (stage.sh excludes it).

17. **[2026-12-08] Drawer hover/timing checks on nas: run the whole sequence inside one Talon script.**
   Do instead: `~/.local/share/ghostty-e2e/vtabs-sent/harness/scen.sh STEPS` (move/sleep/cap/click/scroll/key in-process; `DEBUGN=150` forces the Inbox badge in Debug, `LIMIT=3` makes the drawer scroll). Talon captures take ~150ms, so compare warm against a cold control; never report a capture time as latency.
   [2026-12-08] Fork per job: `~/.local/share/ghostty-e2e/vtabs-drawer-polish/` (rt.sh/deploy.sh to nas `~/tmp/vdp`, start.sh `FONT=15 FOLDERS=1`, fake agentd sends `lastReply`, scen step `capscreen NAME` for menus past the window). nas sits the window at the screen's foot: drawer menus must open upward.
18. **[2026-12-08] Resume work: test Fish `-C` snippets in a real PTY, and Swift records with `\r\n` in mind.**
   Do instead: `~/.local/share/ghostty-e2e/issue7-resume/rt.sh zig fish|swift <Classes>` on studio (reuses gi8's GhosttyKit + zig-out/share; never run two at once, they share one rsync target). Zig's filtered binary rejects `--test-filter`; run it bare. Swift `split(separator: "\n")` misses `\r\n` (one Character): split on `\.isNewline`. A `lazy.compactMap` closure is escaping and can't capture `inout`.

18. **[2026-12-08] Never move tab-group windows from a selection/main/key/new-tab callback (GH #8).**
   Do instead: request native reorders via `VerticalTabsGroupHost`'s `DeferredReorder` (next main-queue turn, recomputed from the live group); `removeWindow` of the selected window inside `selectedWindow`'s setter throws 'expected no items'. Pins never repro it (the selected tab stays put); a 3-member manual group with ⌘1 selected does. Harness: `~/.local/share/ghostty-e2e/ghostty-issue-8/harness/` (setup_group.sh, burst.sh, nativetabs.py reads native order with vertical tabs off). Uncaught exceptions leave no .ips: `log show --predicate "processID == PID"`.

19. **[2026-12-08] `NSString.resolvingSymlinksInPath` strips `/private`; FSEvents reports `/private/var/…`.**
   Do instead: match FSEvents paths against `realpath(3)` spellings (`VerticalTabsProjectIconStore.realPath`). Project-icon store tests run on studio via `~/.local/share/ghostty-e2e/ghostty-icons/rt.sh N test <Class…>` (GhosttyKit reused from issue6); the store takes `home:`/`environment:` so tests use temp XDG dirs.

## Rebase & Repository Workflow
1. **[2026-10-31] Replay fork behavior onto current upstream.**
   Do instead: preserve dirty work and a backup branch, replay ordinary local commits individually, drop merge-only commits, and retain upstream safe AppKit presentation and selection-notification paths.
2. **[2026-03-30] Old AppleScript stacks diverged.**
   Do instead: use upstream macos/Sources/Features/AppleScript wrappers and replay later AX/customization work rather than reviving pre-upstream AppleScript code.
3. **[2026-03-30] Use explicit refs when synchronizing the fork.**
   Do instead: push refs/heads/main:refs/heads/main and verify git ls-remote; ambiguous main:main can match stale tracking refs.
4. **[2026-03-30] Preserve paths in remote source sync.**
   Do instead: rsync --relative or send each file to its exact macos/... destination before rebuilding.

## macOS Feature Guardrails
1. **[2026-10-31] Background tabs must skip every foreground presentation path.**
   Do instead: attach an empty promotion destination first, then detach and transfer the live pane. Skip showWindow/makeKeyAndOrderFront/NSApp.activate and pending focus for background destinations; never orderOut an attached tab. Use registerDeferredUndo to register reciprocal history synchronously while deferring native closes.
2. **[2026-03-30] Reuse split trees when promoting panes.**
   Do instead: reuse detach/reparent and TerminalController.newWindow(tree:) so surface identity and processes survive; reject unsupported states before detaching.
3. **[2026-03-30] AppleScript verbs and dispatch matter.**
   Do instead: avoid reserved move commands; define terminal actions on terminal and mirror split <terminal> syntax for promote commands.
4. **[2026-03-30] Native tab context menus target the clicked tab.**
   Do instead: wire insertion in TerminalWindow.configureTabContextMenuIfNeeded and targeting/validation in TerminalController together.
5. **[2026-12-06] `model.state.confirm()` on a `@Published` enum is an in-place mutation: the new value isn't stored until the method returns.**
   Do instead: any side effect that reads the model back (e.g. `NSApp.terminate` → `applicationShouldTerminate`) must be deferred with `DispatchQueue.main.async`. Debug builds can drive the update UI with `defaults write <bundle-id> GhosttyUpdateSimulator autoUpdate`.

## From the message-jump-search job (2026-11-02)

1. **[2026-11-02] Isolate application verification**
   Do instead: run targeted core tests and app builds without app-host or UI test targets; those targets launch an application.
2. **[2026-11-02] Use the required compiler**
   Do instead: verify Zig 0.17.0 before building and use dedicated caches for heavyweight validation.
3. **[2026-11-02] Search result ordering differs by region**
   Do instead: account for active results in forward order and history results in reverse order when selecting the newest match.

## Bedroom-mini GUI E2E
1. **[2026-11-23] A copied Test.app shares `io.phillip.ghostty-phil.link-test.debug` with the installed `~/Applications/Ghostty Phil Test.app`.**
   Do instead: re-bundle the copy (`PlistBuddy Set :CFBundleIdentifier io.phillip.ghostty-phil.<job>-e2e`, `codesign --force --deep -s -`); otherwise `ocu` targeting the bundle ID launches/drives the installed app (it restores 13 old tabs) and clicks land there.
2. **[2026-11-23] Every build reads the shared `~/Library/Application Support/io.phillip.ghostty-phil.link-test.debug/config.ghostty` (`title = Ghostty Phil Test`, `window-save-state = always`), whatever its bundle ID.**
   Do instead: don't edit it; add `config-file = <override>` to your XDG config with `title =` and `window-save-state = never`. Harness: `~/.local/share/ghostty-e2e/vtabs-autotitles/harness/` (fake agentd over `GHOSTTY_AGENTD_SOCKET`, `ocu` helpers).
3. **[2026-11-23] Hover over ssh: `CGEvent.post` is silently dropped (ssh isn't AX-trusted) and `ocu` clicks post to the pid without moving the cursor.**
   Do instead: `CGWarpMouseCursorPosition` (no rights needed), then nudge `VerticalTabsWidth` ±1 and post `<bundle>.vertical-tabs.reload-prefs` so tracking re-evaluates; `ocu click x y` then clicks under it. Harness: `~/.local/share/ghostty-e2e/vtabs-group-polish/harness/` (`warp`, `nudge.sh`, `full.sh`).
4. **[2026-11-23] SwiftUI `Menu` (borderlessButton) is an AppKit view: `.onHover` on it never fires and it exposes no pressed/open state.**
   Do instead: a SwiftUI `Button` popping `NSHostingMenu(rootView:)` (macOS 14.4+) from an anchor view; see `VerticalTabsGroupMenuButton`.
5. **[2026-11-29] ocu x/y clicks can AX-press the wrong control (closed the window); ocu screenshots shrink to stray app windows.**
   Do instead: on nas, post real CGEvents and capture from Talon (`~/.local/share/ghostty-e2e/artifact-popover/harness/`: m.sh, cap.sh, winpos.sh). Ghostty's Edit › Copy has no ⌘C; test ⌘ keys with Talon `actions.key`. studio now has the isolated Zig, so `ghostty-rebuild -H phillco@studio` works when m5-studio is down.
5. **[2026-12-06] Sidebar drag-and-drop can be GUI-tested on nas with held CGEvent drags.**
   Do instead: `~/.local/share/ghostty-e2e/vt-drag-and-groups/harness/dragcap.sh` (down / dragto / up via Talon, captures mid-drag). SwiftUI `onDrag`/`onDrop` fire from posted events; layouts shift after each drop, so re-capture before picking the next coordinates.
7. **[2026-12-08] Frame-capture checks must read the window's real origin; fixed rects silently measure another app.**
   Do instead: query the window rect (Talon `ui.apps()` → `active_window.rect`) per build before capturing; builds differ in window placement. Name cases so the style suffix parses (`visf-N`, not `vis-N2`), stop old instances before `open -n`, and use CGEvent click state 2 for double-clicks. Harness (bench matrix, `flashtest.sh` blank-frame counter, drag/rename helpers): `~/.local/share/ghostty-e2e/cmdt-fix-20261208/harness/`. The one-frame blank sidebar on Cmd+N tab switches predates the cmdt fixes (5/21 switches on the base build).
8. **[2026-12-08] nas's console is shared: Talon keys land in whatever app is frontmost, including another job's benchmark.**
   Do instead: before any input, `ssh-bash nas -c 'ps -Ao etime,command | grep -i "GPT.app\|case.sh"'`, then `agent-send` the owner (from `agent-tasks`) and wait for the all-clear. Re-read the window origin (`winpos.sh`) before every click; `open -a <app>` brings the test app back to the front. Inbox harness (fake agentd with live `state.json` patches): `~/.local/share/ghostty-e2e/vtabs-inbox/harness/`.
6. **[2026-12-06] Config-file GUI tests: isolate App Support with `CFFIXED_USER_HOME`, run on nas.**
   Do instead: launch with `env -i … CFFIXED_USER_HOME=<fake home> XDG_CONFIG_HOME=<fixture> open -n APP` (core and Swift then use `<fake home>/Library/Application Support`); `open -g` gave no window. Studio's console is often locked (no windows to capture). Harness: `~/.local/share/ghostty-e2e/xdg-phil/harness/` (fx.sh fixture, step.sh mutate+log+capture, toggle.sh drives the sidebar `⋯` menu via Talon AX). `Ghostty.logger` interpolations log `<private>` unless marked `privacy: .public`; read with `log show --info`.
   [2026-12-08] Toasts/panels on nas can sit under another job's window, so captures come out blank: read toast text via Talon AX (`AXStaticText` walk) instead. Fork: `~/.local/share/ghostty-e2e/issue6/harness/` (rt.sh runs xcodebuild tests on studio reusing a GhosttyKit with the same ghostty.h md5; deploy.sh → nas; `scen.sh`/`failax.sh FIXTURE` with plain|override|shared).

18. **[2026-12-08] `security add-generic-password` items always prompt Ghostty Phil, even with `-A`/`-T`.**
   Do instead: read app secrets from a 0600 file (CrashUploader's `crash-upload-token`), or have the app create the Keychain item itself. The CLI sets partition list `apple-tool:`; `kSecUseAuthenticationUISkip` and `LAContext.interactionNotAllowed` still prompt, only `SecKeychainSetUserInteractionAllowed(false)` fails closed. Probe Keychain/TCC behaviour from a `launchctl bootstrap gui/$UID` one-shot job on studio (ssh sessions can't reach the login keychain or show UI).
