# Architecture

How Localhost Control Center is built, for contributors. To set up and send a change, see [CONTRIBUTING.md](../CONTRIBUTING.md).

## Layout

A Swift package with two targets, plus tests. There are no third-party dependencies.

- **LCCCore** (library; Foundation, Darwin and CoreGraphics only) is everything that can be tested without a window:
  - parsing `lsof` and `ps`, the kill policy, and matching ports to containers;
  - the ports a failed command wanted, and who holds them; left-running servers;
  - a small HTTP client over Unix sockets, the Docker models and alerts;
  - kubeconfig and AWS parsing, the event and agent sockets;
  - the notch outline and its motion, and toast text.
- **LocalhostControlCenter** (the app; AppKit and SwiftUI) is the notch window, hover handling, the menu bar item, the stores that poll LCCCore on background tasks, the views and `--diagnose`.

```
Sources/
  LCCCore/
    Agents/    agent hooks: events, sessions, the socket server, connecting agents
    Alerts/    toast text, sounds and the section a toast opens
    AWS/       config, credentials and cache parsing, expiry
    Commands/  command events, the event socket, bookmarks, the run box's shell
    Disk/      free space, and the folders that fill it
    Docker/    Unix-socket HTTP client, socket discovery, models, stats, alerts
    Kube/      kubeconfig parsing, short cluster names, production marks
    Notch/     notch geometry, the outline path, the springs between its shapes,
               and the widget's places at the screen's edges
    Ports/     lsof and netstat parsing, scanning, process control, grouping, tunnels,
               port clashes, left-running servers
    Support/   paths, formatting, redaction, the zsh hook and ~/.zshrc editor
    Updates/   the GitHub release check, and the steps of an update
    Worktrees/ running git, the worktree list and status, the rules for removing one
  LocalhostControlCenter/
    AppDelegate.swift, Diagnose.swift, …
    Models/    observable stores: ports, containers, commands, agents, bookmarks, …
    Notch/     the one window, its layers and motion, hover, dragging
    Views/     the strip, toasts, the panel and its sections; NotchStyle
               (colors, type, rows, buttons)
Tests/         XCTest suites for LCCCore, the zsh scripts and the stores
shell/         lcc.zsh (the command hook), lcc-agent.zsh (the agent helper),
               lcc-guard.zsh (stand-ins for kubectl and the like)
scripts/       build-app.sh, package-release.sh, dev-signing.sh
```

## The notch

The strip, the toast and the panel are one outline in one window, drawn at three sizes; nothing cross-fades.

- **Opening** animates it with springs in stages: the body grows out of the notch, widens, then drops, and the content fades in last.
- **Closing** is one motion back into the notch.
- **Speed:** at 60 Hz, an open takes about 600 ms and a close 350 ms.

The motion runs on the render server, not the main thread. When the target changes, the app samples the springs ahead of time at the display's frame rate. It hands the whole path to Core Animation as keyframes (`CAShapeLayer.path`, the shadow path, masks and opacities), at up to 120 fps. The SwiftUI views inside are laid out once at their final size; the motion only clips and fades them, so SwiftUI does no work per frame.

The polls (`lsof`, Docker, kubeconfig, AWS) run off the main thread and publish only what changed, so a quiet poll redraws nothing.

**Away from the notch** (`DockLayout`) the same window, views and springs draw a rounded rectangle that is held by the side at the screen's edge: a pill, a toast or the panel. The window stands so that all three fit in it, so it moves only while the widget is dragged (`WidgetMover`) or slides to its place (`WindowFlight`).

## Git and the run box

**Git** runs as a separate program, with a fixed environment (`GitTool`):

- **Never in the way:** `GIT_OPTIONAL_LOCKS=0`, so a status check can't make a commit fail, and `core.fsmonitor=false`, so reading a repository starts no program its config names.
- **Never `/usr/bin/git`:** on a Mac without the developer tools, that opens Apple's install dialog.
- **Removing a worktree** (`WorktreeRemoval`) checks every rule, asks, checks again, moves the folder to the Trash, and only then has git forget it, without `--force`.
- **Merged** (`WorktreeMergeCheck`) means the branch is an ancestor of main, or its files are the same there. Before a removal the app also tries the merge itself, writing git's objects to a temporary folder.

**The run box** starts `zsh -lic` in a session of its own (`CommandRun`), with a terminal device for its output only. Programs print line by line, and one that asks for input fails instead of waiting. Before the command runs, the hook's own check (`_lcc_prod_changes`) reads it with the shell's aliases; without that check, nothing runs.

- **Several lines** run one by one in the same shell: lines are added up until zsh can parse them (`functions[name]=…` fails on half a loop), and the first part that fails ends the run. Text with a here-document can't be split that way and runs under `err_exit`.
- **Cluster changes** are caught twice. The text is read first, as a whole and line by line, since a quote in a comment would hide what follows it. Then stand-ins for `kubectl`, `helm`, `tsh` and the like (`shell/lcc-guard.zsh`, installed by `ClusterGuard` in `~/Library/Caches`) come first on that shell's `PATH`, and again after each `cd`, where mise or direnv may change it. They read the real arguments and either run the real tool or refuse, however it was called: from a function, through a variable, by `command`, `env` or `xargs`, or in a script. The terminal windows the app opens have them too, but there they let scripts through.
- **The folder afterwards** comes from the shell, in a marker after the output. The marker holds a key that is new for every run, so nothing a command prints can pass for one.

## Updates

`AppUpdater` downloads, checks and unpacks; `UpdatesStore` runs the steps and shows them.

- **When:** an update nobody asked for is prepared at once and then waits in `UpdatesStore.waitForQuiet` until `AppDelegate.isQuiet`. A version that failed or did not start is remembered (`skippedUpdate`) and waits for a click.
- **What carries over:** `Handover`, a file beside the old version, with the lists that are otherwise only in memory.
- **Swapping** is one `renamex_np(RENAME_SWAP)`, so there is never a moment without an app or with half of one.
- **Restarting:** an app can't start its own replacement after it has quit. So the old version's program runs once more, without any UI, as `--finish-update` (`UpdateRelaunch`): it waits for the app to quit and opens the new version, which leaves a file beside the old one once it has run for five seconds (or is quit before). If it ends without doing so, the two change places again.
- **In a debug build**, `-updateFeedURL file:///…/latest.json` takes the release, the cask (`cask.rb`) and the disk image from that folder, to try an update on a copy. `Tests/update/run.zsh` does that with nobody at the Mac, also in CI.

## Look

`Views/NotchStyle.swift` holds the panel's grammar:

- **Type:** three sizes (13 pt titles, 12 pt code and section labels, 11 pt details) and two weights.
- **Rows:** 36 pt rows with a 16 pt leading column.
- **Status:** one status dot (green, amber, red).
- **Buttons:** small rounded rectangles on a neutral fill, with color on the glyph only. **Allow** on an agent's prompt is the one light button.

It came from a review against [unslop](https://github.com/heydamir/unslop)'s checklist.

The body is the dark HUD material under a 76% black tint, with a hairline border. Contrast was measured on screen, over the lightest background a bright wallpaper gives (#323333):

| Text | Contrast |
| --- | --- |
| Primary | 11.4:1 |
| Secondary | 6.8:1 |
| Red | 5.8:1 |
| Orange | 7.6:1 |
| Green | 8.1:1 |
| Blue | 7.1:1 |

Buttons keep a white label (at least 5.1:1), because colored text on a fill of its own color falls below 4.5:1.

## Why it is not sandboxed

The app runs `lsof` and `ps`, sends signals to your processes and connects to the Docker socket in your home folder, none of which the App Sandbox allows. So it is unsandboxed and distributed outside the App Store.

It needs no Accessibility or Screen Recording permission: hover detection uses mouse-move event monitors, and the keyboard shortcut is a Carbon hot key.

`scripts/build-app.sh` signs ad hoc unless you created a local development identity. An ad hoc signature changes with every build, so macOS forgets permissions tied to it. To keep them across rebuilds:

```sh
./scripts/dev-signing.sh            # once: a self-signed signing certificate in its own keychain
./scripts/build-app.sh --install    # now signs with "Localhost Control Center Development"
./scripts/dev-signing.sh --remove   # deletes it again
```

The certificate lives in `~/Library/Developer/LocalhostControlCenter/`, not in your login keychain, and is trusted on this Mac only.

## Building

- **Development loop:** `swift build`, `swift run LocalhostControlCenter` (unbundled; Launch at Login is off in this mode) and `swift test`. They accept `--disable-sandbox` when the shell itself runs in a sandbox.
- **Build options:** `./scripts/build-app.sh` builds and signs `build/LocalhostControlCenter.app`. `--install` replaces `~/Applications/LocalhostControlCenter.app` and opens it, `--universal` builds for Apple silicon and Intel, and `--adhoc` signs ad hoc.
- **Releases:** `./scripts/package-release.sh` writes a release's DMG, zip and `SHA256SUMS` to `build/release/`. Releases are made by the Release workflow from a tag (see CONTRIBUTING).


**The app icon** is drawn in code: `scripts/make-icon.swift` draws it (a dark square with a green border, "LCC", the notch with its status dot, and an outline pointer), and `./scripts/make-icon.sh` packs it into `Resources/AppIcon.icns`, which `build-app.sh` puts in the app, and writes `docs/images/icon.png` for the README. Change the drawing, run the script, and commit both files.
## Screenshots

The README's pictures come from the real app with made-up data only, so they never show the ports, folders or clusters of the Mac they were taken on.

**The data:**

- **A demo home:** run a debug build with `CFFIXED_USER_HOME` set to a demo folder, holding a `.kube/config`, an `.aws/config` and SSO cache, and `bookmarks.json`.
- **A fake Docker engine:** a stand-in for the Engine API on a socket, named with `-dockerSocketPath`.
- **Commands and agents:** events sent to the demo's sockets.

**Three launch arguments**, all in debug builds only (release builds don't contain them):

- **`-demoPortsFile <file.json>`:** lists made-up listeners in place of the `lsof` scan (see `Models/DemoPorts.swift`). Killing one still checks the real process first, so it refuses.
- **`-demoKeepsPanelOpen YES`:** keeps the panel open while the pointer is elsewhere.
- **`-demoNeverKey YES`:** never takes the keyboard, so typing elsewhere doesn't end up in the demo.

Capture only the app's window, `screencapture -o -l<window id>`, so nothing else on the screen gets in.

Give the demo copy a bundle identifier of its own (`CFBundleIdentifier` in its `Info.plist`, then sign it again). With the app's own one it would share the installed copy's settings.

## Developer settings

- **`motionLog -bool YES`:** appends one JSON line per motion, with each display frame's timing, to `motion.log` in the app's support folder.
- **`diskWarnBelow -float 0.95` and `diskRearmAbove -float 0.97`:** try the disk warning on a disk that isn't full. Delete them, and `diskWatch`, afterwards.
- **Opening the panel of a running copy:** post the distributed notification `dev.localhostcontrolcenter.app.openPanel`, optionally naming a section (`ports`, `containers`, …). `…closePanel` closes it. This reaches every running copy.
