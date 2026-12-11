# Localhost Control Center

A small native macOS utility that lives in the notch and shows what is running on your machine:

- **Ports**: every TCP port in the LISTEN state, the process that owns it (name, pid, full command line), a `LAN` badge when it is bound to all interfaces, and one-click **Kill** (SIGTERM) with **Force Kill** (SIGKILL) offered if the process ignores it. When a Docker/OrbStack port forwarder listens for a container's published port, its row shows the container name and a **Stop Container** button instead. Forwarders are never offered for killing, and a native process that happens to share the port number (Homebrew Postgres on `127.0.0.1:5432` next to a compose `db` on `*:5432`) keeps its own Kill button. macOS system services are labeled instead of killable, for example ControlCenter on :5000 and :7000, which is AirPlay Receiver (turn it off in System Settings > General > AirDrop & Handoff).
- **Containers**: Docker Desktop, OrbStack, Colima or Rancher Desktop containers with a status dot, compose project/service, image, CPU %, memory used/limit, published ports and **Restart** / **Start** buttons. The notch flashes when a running container exits, turns unhealthy or crash loops under a restart policy.
- **Commands**: a zsh hook reports commands that ran longer than 10 seconds. The notch flashes `✓ npm test · 2m 14s` or `✗ exit 1 · terraform apply` when they finish, and the last 25 are listed with exit status, duration, directory and time. Commands stopped with Ctrl-C (exit 130) are listed as interrupted without a flash or sound.

Collapsed, the app is a slim black strip that curves out of the notch, with a status icon on the left and the listening port count on the right (`:5`). Hover over it (or click it) to open the panel with the Ports / Containers / Commands tabs; move the cursor away to close it. On displays without a notch a "fake notch" pill is drawn at the top center of the screen instead.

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
| `LCC_IGNORE` | `(vim nvim vi nano less more man top htop btop ssh mosh tmux screen watch tail fzf lazygit)` | Commands that are never reported. The first word is checked after `VAR=value` prefixes and the precommand words `sudo`, `time`, `nohup`, `env`, `command`, `builtin`, `noglob` and `exec` (plus their options), so `sudo -E vim` counts as `vim`. |
| `LCC_SOCKET` | `$HOME/Library/Application Support/LocalhostControlCenter/events.sock` | Where the app listens. |

Example: `export LCC_MIN_SECONDS=30` and `LCC_IGNORE+=(k9s)` in `~/.zshrc` after the source line.

What gets reported:

- The full command line is sent to the app and shown in the notch and the Commands tab, and it stays on screen during screen sharing. Start a command with a space to keep it private: commands typed with a leading space are never reported. This is the same convention as zsh's `setopt histignorespace`, which keeps them out of history.
- Jobs suspended with Ctrl-Z (exit 146) are not reported. Resuming one with `fg` reports `fg` when it finishes.
- Commands stopped with Ctrl-C (exit 130) are listed as interrupted but do not flash or play a sound.

### Sending a test event by hand

The app listens on a Unix socket (mode 0600, current user only) for newline-delimited JSON:

```sh
printf '{"type":"command_finished","command":"npm test","exit_code":0,"duration":134,"cwd":"%s","finished_at":%s}\n' \
  "$PWD" "$(date +%s)" | nc -U "$HOME/Library/Application Support/LocalhostControlCenter/events.sock"
```

Use a non-zero `exit_code` to see the failure style (`130` is shown as interrupted and does not flash). Optional fields are `cwd`, `term_program`, `shell_pid` and `finished_at` (Unix seconds).

## Docker and OrbStack

The app talks to the Docker Engine API over its Unix socket. It tries these in order and uses the first one that answers:

1. The `dockerSocketPath` override (see below)
2. `DOCKER_HOST`, if it is a `unix://` URL (only when the app is started from a shell that has it set)
3. `~/.orbstack/run/docker.sock` (OrbStack)
4. `~/.docker/run/docker.sock` (Docker Desktop)
5. `~/.colima/default/docker.sock` (Colima)
6. `~/.rd/docker.sock` (Rancher Desktop)
7. `/var/run/docker.sock`

A socket file can stay on disk after its runtime stops. Paths that are missing, refuse the connection or are not accessible are skipped, so a leftover OrbStack socket does not hide a running Docker Desktop. A socket that accepts the connection but then times out or returns an error is reported instead of skipped.

To use another socket:

```sh
defaults write dev.localhostcontrolcenter.app dockerSocketPath /path/to/docker.sock
defaults delete dev.localhostcontrolcenter.app dockerSocketPath   # back to auto-detection
```

The override is tried first. If nothing answers there, auto-detection continues with the list above.

The container list is polled every 3 seconds, so alerts work while the panel is closed. CPU and memory are sampled only while the panel is open. If Docker is not running, the Containers tab says so and lists the paths it tried. Alert rules:

- A running container that exits or dies raises an alert one poll (about 3 seconds) later, and only if it still exists and is still down. `docker compose down` stops and then removes each container, so it normally raises nothing. A container that is started again within that poll (`docker restart` from a terminal) raises nothing either.
- Stops from a terminal (`docker stop`, `docker compose stop`) do raise an alert. Exit codes 0 and 143 (SIGTERM) are shown as information with the Glass sound; other codes, including 137 (SIGKILL after the stop timeout, or the OOM killer), are errors with the Basso sound.
- A crash under a restart policy (`running` to `Restarting (1)`) raises an alert at most once every 5 minutes per container, and the collapsed notch turns red while a container is restarting.
- A health check that turns unhealthy raises an alert right away.
- Containers you restart, stop or start from the app raise no alerts for 15 seconds.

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

- **LCCCore** (library, Foundation/Darwin/CoreGraphics only): everything that can be tested without a GUI. lsof and ps parsing, kill policy, the Force Kill decision and port-to-container matching, a small HTTP/1.1 client over Unix sockets, Docker socket selection and the Docker models, CPU/memory math, container alert diffing and tracking between polls, the event socket server and decoder, notch geometry, flash alert text and formatting.
- **LocalhostControlCenter** (executable, AppKit + SwiftUI): the notch panel, hover handling, the menu bar item, `ObservableObject` stores that poll LCCCore on background tasks, the SwiftUI views and `--diagnose`.

```
Package.swift
Sources/
  LCCCore/
    Alerts/      FlashAlert (panel tabs, flash text, sounds)
    Commands/    CommandEvent, EventSocketServer
    Docker/      UnixHTTPClient, HTTPResponseParser, DockerClient, DockerModels,
                 DockerSocketLocator, ContainerStats, ContainerStatus,
                 ContainerAlertDetector, ContainerAlertTracker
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
