# Localhost Control Center

A small native macOS utility that lives in the notch and shows what is running on your machine:

- **Ports**: every TCP port in the LISTEN state, the process that owns it (name, pid, full command line), a `LAN` badge when it is bound to all interfaces, and one-click **Kill** (SIGTERM) with **Force Kill** (SIGKILL) offered if the process ignores it. Ports published by a Docker container show the container name and a **Stop Container** button instead, and Docker/OrbStack port forwarders are never offered for killing.
- **Containers**: Docker Desktop, OrbStack, Colima or Rancher Desktop containers with a status dot, compose project/service, image, CPU %, memory used/limit, published ports and **Restart** / **Start** buttons. The notch flashes when a running container exits or turns unhealthy.
- **Commands**: a zsh hook reports commands that ran longer than 10 seconds. The notch flashes `✓ npm test · 2m 14s` or `✗ exit 1 · terraform apply` when they finish, and the last 25 are listed with exit status, duration, directory and time.

Collapsed, the app is a black strip around the notch with a status icon on the left and the listening port count on the right (`:5`). Hover over it (or click it) to open the panel with the Ports / Containers / Commands tabs; move the cursor away to close it. On displays without a notch a "fake notch" pill is drawn at the top center of the screen instead.

## Requirements

- macOS 13 Ventura or later. A notch is optional.
- Xcode or the Command Line Tools with Swift 5.10 or later (`swift --version`).
- Optional: Docker Desktop, OrbStack, Colima or Rancher Desktop for the Containers tab.
- Optional: zsh (the macOS default shell) for the Commands tab.

## Build and run

```sh
./scripts/build-app.sh                # builds and ad-hoc signs build/LocalhostControlCenter.app
open build/LocalhostControlCenter.app

./scripts/build-app.sh --install      # also copies it to ~/Applications and launches it
```

`--install` quits a running copy first (`pkill -x LocalhostControlCenter`), replaces `~/Applications/LocalhostControlCenter.app` and opens it. The app has no Dock icon; use the network icon in the menu bar to open the panel, copy the zsh hook setup, toggle sounds or Launch at Login, see which Docker socket is in use, or quit.

Development loop:

```sh
swift build
swift run LocalhostControlCenter      # runs unbundled; Launch at Login is disabled in this mode
swift test
```

`swift build`, `swift run` and `swift test` accept `--disable-sandbox`. You only need it when the shell itself already runs inside a sandbox (some CI runners and coding agents), where SwiftPM's own sandbox cannot start. The build script always passes it.

## zsh hook setup

On every launch the app copies its hook to `~/Library/Application Support/LocalhostControlCenter/lcc.zsh`. It never edits `~/.zshrc` for you. Add this line to `~/.zshrc` (the menu bar item **Copy zsh Hook Setup** puts it on the clipboard):

```sh
[[ -r "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh" ]] && source "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh"
```

Open a new terminal and try it:

```sh
sleep 11        # the notch flashes when it finishes
```

The hook uses zsh's `preexec` / `precmd` hooks and the built-in `zsh/net/socket` module. Each report is sent from a disowned background subshell, so the prompt never waits for the app and nothing is printed if the app is not running. `$?` is preserved. Settings, as environment or shell variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `LCC_MIN_SECONDS` | `10` | Only report commands that ran at least this many seconds. |
| `LCC_IGNORE` | `(vim nvim vi nano less more man top htop btop ssh mosh tmux screen watch tail fzf lazygit)` | Commands (first word) that are never reported. |
| `LCC_SOCKET` | `$HOME/Library/Application Support/LocalhostControlCenter/events.sock` | Where the app listens. |

Example: `export LCC_MIN_SECONDS=30` and `LCC_IGNORE+=(k9s)` in `~/.zshrc` after the source line.

### Sending a test event by hand

The app listens on a Unix socket (mode 0600, current user only) for newline-delimited JSON:

```sh
printf '{"type":"command_finished","command":"npm test","exit_code":0,"duration":134,"cwd":"%s","finished_at":%s}\n' \
  "$PWD" "$(date +%s)" | nc -U "$HOME/Library/Application Support/LocalhostControlCenter/events.sock"
```

Use a non-zero `exit_code` to see the failure style. Optional fields are `cwd`, `term_program`, `shell_pid` and `finished_at` (Unix seconds).

## Docker and OrbStack

The app talks to the Docker Engine API over its Unix socket and uses the first of these that exists:

1. The `dockerSocketPath` override (see below)
2. `DOCKER_HOST`, if it is a `unix://` URL (only when the app is started from a shell that has it set)
3. `~/.orbstack/run/docker.sock` (OrbStack)
4. `~/.docker/run/docker.sock` (Docker Desktop)
5. `~/.colima/default/docker.sock` (Colima)
6. `~/.rd/docker.sock` (Rancher Desktop)
7. `/var/run/docker.sock`

To use another socket:

```sh
defaults write dev.localhostcontrolcenter.app dockerSocketPath /path/to/docker.sock
defaults delete dev.localhostcontrolcenter.app dockerSocketPath   # back to auto-detection
```

The container list is polled every 3 seconds, so alerts work while the panel is closed. CPU and memory are sampled only while the panel is open. Containers you restart or stop from the app do not raise alerts for 15 seconds, and removing containers (`docker compose down`) never raises one. If Docker is not running, the Containers tab says so and lists the paths it tried.

## Diagnostics

```sh
build/LocalhostControlCenter.app/Contents/MacOS/LocalhostControlCenter --diagnose
```

prints a text report and exits without opening any window: each screen with its frame, safe area, auxiliary areas and the computed notch rectangle, the listening ports lsof reports, every Docker socket candidate and the result of listing containers, the event socket path and whether the hook is installed and sourced from `~/.zshrc`. Each check reports its error instead of failing, so the report is useful over ssh or inside a sandbox too.

## Why it is not sandboxed or on the App Store

The app needs to run `lsof` and `ps`, send signals to your processes and connect to the Docker socket in your home directory. None of that is possible inside the App Sandbox, so the app is unsandboxed and distributed as source you build yourself.

`scripts/build-app.sh` signs the bundle ad hoc (`codesign --sign -`). That is enough to run a build you made on your own Mac. If you copy the .app from another machine or download it, Gatekeeper quarantines it; after checking where it came from you can clear the flag with:

```sh
xattr -dr com.apple.quarantine /path/to/LocalhostControlCenter.app
```

The app does not need Accessibility or Screen Recording permission. Hover detection uses mouse-move event monitors, which macOS allows without extra permissions.

## Architecture

The package has two targets plus tests:

- **LCCCore** (library, Foundation/Darwin/CoreGraphics only): everything that can be tested without a GUI. lsof and ps parsing, kill policy and port-to-container matching, a small HTTP/1.1 client over Unix sockets and the Docker models, CPU/memory math, container alert diffing, the event socket server and decoder, notch geometry, flash alert text and formatting.
- **LocalhostControlCenter** (executable, AppKit + SwiftUI): the notch panel, hover handling, the menu bar item, `ObservableObject` stores that poll LCCCore on background tasks, the SwiftUI views and `--diagnose`.

```
Package.swift
Sources/
  LCCCore/
    Alerts/      FlashAlert (panel tabs, flash text, sounds)
    Commands/    CommandEvent, EventSocketServer
    Docker/      UnixHTTPClient, HTTPResponseParser, DockerClient, DockerModels,
                 DockerSocketLocator, ContainerStats, ContainerStatus, ContainerAlertDetector
    Notch/       NotchGeometry
    Ports/       ListeningPort, LsofParser, PortScanner, ProcessControl, PortAction
    Support/     AppPaths, Formatting, HookSetup
  LocalhostControlCenter/
    main.swift, AppDelegate.swift, Diagnose.swift, HookInstaller.swift
    Models/      NotchState, AlertCenter, PortsStore, ContainersStore, CommandsStore
    Notch/       NotchPanel, NotchWindowController, HoverMonitor, ScreenGeometry
    Views/       NotchRootView, NotchShape, CollapsedView, FlashView, ExpandedView,
                 PortsTab, ContainersTab, CommandsTab, NotchStyle
Tests/LCCCoreTests/   XCTest suites for LCCCore and the zsh hook
shell/lcc.zsh         the zsh hook
Resources/Info.plist  bundle metadata (LSUIElement, bundle id dev.localhostcontrolcenter.app)
scripts/build-app.sh  release build, .app assembly and ad-hoc signing
```

There are no third-party dependencies.

## Roadmap

- Agent status (for example coding agents running in your terminals) is planned as a later plugin.
