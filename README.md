# Localhost Control Center

[![CI](https://github.com/HimanshuKumar17052001/localhost-control-center/actions/workflows/ci.yml/badge.svg)](https://github.com/HimanshuKumar17052001/localhost-control-center/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/HimanshuKumar17052001/localhost-control-center)](https://github.com/HimanshuKumar17052001/localhost-control-center/releases/latest)
[![macOS 13 or later](https://img.shields.io/badge/macOS-13%2B-black)](#install)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

A small native macOS app that lives in the notch and shows what is silently wrong on your machine: ports, containers, clusters and credentials. When a command fails because its port is taken, it says which process holds the port and offers to stop it. When a container dies, it says why. Before a command changes a production cluster, it can ask y/N.

<p align="center">
  <img src="docs/images/panel-top.png" width="400" alt="The open panel, top: Context shows the kubectl cluster prod-eks marked Prod in namespace payments with a Switch menu, and the AWS SSO profile shop-prod with its account, region and 47 minutes left. Ports lists one left-running server, a dev server on :3000 named shop web, Python on :8000 and the macOS System group with AirPlay Receiver. Containers shows Postgres and Redis running with CPU and memory, and a worker stopped by the out-of-memory killer 12 minutes ago.">
  <img src="docs/images/panel-end.png" width="400" alt="The same panel scrolled to the end: Commands lists a failed pytest with exit 1, npm test after 2 minutes 14 seconds, docker compose up after 14 seconds, and a kubectl rollout restart on prod-eks that was confirmed in the terminal, with a Prod badge.">
</p>

The open panel with demo data, at its top and scrolled to the end. It opens when the pointer reaches the notch.

It is free and open source under the MIT License, written in Swift with AppKit and SwiftUI, with no third-party dependencies. Nothing about you leaves your Mac. The only network request is a check for a newer version on GitHub, which you can turn off ([Updates](#updates)), and there are no analytics.

## Install

macOS 13 Ventura or later, on Apple silicon or Intel. A notch is optional: without one, the app draws a pill at the top of the screen.

### Homebrew

```sh
brew install --cask HimanshuKumar17052001/tap/localhost-control-center
```

Then open **Localhost Control Center** from Applications; the first launch needs one extra step, described [below](#opening-an-app-that-is-not-notarized). The app has no Dock icon: it lives in the notch, with a network icon in the menu bar for its settings and **Launch at Login**. Update it with `brew upgrade --cask localhost-control-center`.

### Download

Download `LocalhostControlCenter-<version>.dmg` from the [latest release](https://github.com/HimanshuKumar17052001/localhost-control-center/releases/latest), open it and drag the app to Applications. The release also has a `.zip` of the app and `SHA256SUMS`.

### Opening an app that is not notarized

Releases are signed ad hoc, not with an Apple Developer ID, so Apple has not notarized them. macOS therefore stops the first launch of a downloaded copy, from Homebrew or the DMG, with "Apple could not verify…". To open it anyway, once:

- **macOS 15 Sequoia and later**: open the app once and close the warning. Then go to **System Settings > Privacy & Security**, scroll down to **Security**, click **Open Anyway** next to the app's name and confirm.
- **macOS 13 and 14**: Control-click the app in Applications, choose **Open**, then **Open** again.
- **Terminal**: `xattr -dr com.apple.quarantine /Applications/LocalhostControlCenter.app` removes the quarantine flag that triggers the check.

Homebrew quarantines what it installs and leaves this check to macOS, so a Homebrew install needs the same step. Whichever way you open it, you are trusting this build. Each release is built from its tag by the [Release workflow](.github/workflows/release.yml) on GitHub's runners, which also publishes a build provenance attestation, so you can check where a download came from:

```sh
gh attestation verify LocalhostControlCenter-0.3.0.dmg --repo HimanshuKumar17052001/localhost-control-center
```

To run only code you built yourself, see [Build and run](#build-and-run).

### Updates

The app checks for a newer release a minute after it starts and every 6 hours. When one is out:

- a toast says so once per version, with **Update**;
- **Update to 0.x.y…** appears at the top of the menu bar item's menu;
- a line at the top of the panel says so too.

Nothing installs until you click **Update**:

- **Homebrew install:** Update runs `brew upgrade --cask localhost-control-center` in a Terminal window you can watch, then opens the new version. Homebrew checks the download against the checksum pinned in the tap. Since the app isn't notarized, macOS asks once to open the new version (see above).
- **DMG install:** Update opens the release page to download it.

**Check for Updates…** in the menu checks now. **Check for Updates Automatically** turns the regular check off (or `defaults write dev.localhostcontrolcenter.app checkForUpdates -bool NO`).

The check is one HTTPS request: `GET https://api.github.com/repos/HimanshuKumar17052001/localhost-control-center/releases/latest`, with `LocalhostControlCenter/<version>` as its User-Agent. GitHub sees your IP address, as with any request. Nothing else is sent.

### Optional: the zsh hook

Toasts for long and failed commands, the port-taken toast and the production check need one line in `~/.zshrc`. See [zsh hook setup](#zsh-hook-setup).

## What it shows

- **Ports**: every TCP port in the LISTEN state, the program that owns it, a `LAN` badge when it is bound to all interfaces, and one-click **Kill** (SIGTERM) with **Force kill** (SIGKILL) offered if the process ignores it. Stop and Force kill recheck the listener, its owner and its process start time before sending a signal. A failed scan labels retained rows **Showing last known ports**. A row is titled with the program's name (the last part of its executable path, so Claude Code shows as `claude`, not as its version-named binary `2.1.341`), with what it was started with (its arguments, after the version) as its detail; the full command line is in its tooltip. An app is named in full, spaces included (**Wispr Flow**). A program that holds two or more ports is one row, **claude · 11 ports**, that opens to list them; ports from 32768 up (ephemeral) and ports bound to loopback only sort below the others. When a Docker/OrbStack port forwarder listens for a container's published port, its row shows the container name and **Stop container** (docker stop) instead. Forwarders are never offered for killing, and a native process that happens to share the port number (Homebrew Postgres on `127.0.0.1:5432` next to a compose `db` on `*:5432`) keeps its own Kill. A row shows its action (Kill, Stop container, Restart, Start) only while the pointer is over it, as a small button with a colored glyph and a white label on a neutral fill, so nothing destructive sits on every row at rest. macOS system services are grouped into one collapsed **System · N ports** row with a lock instead of an action, for example ControlCenter on :5000 and :7000, which is AirPlay Receiver (turn it off in System Settings > General > AirDrop & Handoff). `LAN` means the port is bound to all interfaces, so other devices on your network can reach it (hover it for the addresses). In that group, AirPlay Receiver's ports are one row, **Ports 5000 and 7000, used by macOS, not your app**, with **Open Settings**.
- **Port taken**: when a command fails because another process already holds its port, the toast says who: `Port 3000 is in use` / `next-server, running 2 days` / **Stop next-server**. Stop sends SIGTERM, but only after checking that the same process (same pid and start time) still holds the port; the toast then says `Stopped next-server` / `Port 3000 is free. Run your command again.`, or `Could not stop next-server` if it is still running after 3 seconds, and the Ports row then offers Force kill. When the port is published by a container the button is **Stop db** (docker stop). After Docker confirms the stop, the toast checks the host port. It suggests a retry when the port is free, names a remaining listener, or says the port could not be checked. AirPlay Receiver on :5000 gets `Port 5000 is AirPlay Receiver` and **Open System Settings** instead, a macOS service gets no button, and so does a process owned by another user. The port comes from the command (`--port 3000`, `-p 3000`, `PORT=3000`, `docker run -p 8080:80`, `kubectl port-forward svc/api 8080:80`, Django's `runserver 8001`), from the package.json script that `npm run dev` runs, or from the usual port of the dev server it starts (Flask 5000, Rails 3000, Django and uvicorn 8000, Next.js 3000, Angular 4200, Spring Boot 8080); a default port says `Port 5000 may be why this failed`. Servers that move to the next free port on their own (Vite, Astro, Nuxt, Hugo, serve) cannot fail on a clash and get no port toast, except Vite with `strictPort` (on the command line or in `vite.config.*`). Clients that connect to a port (`psql -p 5432`, `redis-cli -p 6379`, `ssh -p 2222`) never do. The holder must have been running before the command started, so a server the command itself started is never blamed. Without a holder the failure gets its usual toast.
- **Containers**: Docker Desktop, OrbStack, Colima or Rancher Desktop containers with a status dot, compose project/service, image, CPU %, memory used/limit and published ports. Each row has these buttons:

  - **Stop** and **Restart** for a running container, **Start** for a stopped one.
  - An **(i)** button that opens the container's details below the row: state with health and uptime (or why and when it stopped), image, command, CPU, memory, network and disk I/O, processes, ports, restarts with the restart policy, when it was created, and its ID. The details refresh every 5 seconds while open.

  A click elsewhere on the row opens the app that runs the engine: Docker Desktop, OrbStack or Rancher Desktop. Colima has no app. Neither Docker Desktop nor OrbStack can open at a single container, so the app opens at its main window.

  A toast appears below the notch when a running container exits, turns unhealthy or crash loops under a restart policy. It says why, from Docker's own inspect answer (asked with a 1 second limit): `Out of memory (reported by Docker)` only when Docker set its OOM flag, otherwise the exit code in words (`137: stopped by a kill signal`, `143: asked to stop`, `139: crashed (segmentation fault)`, `Exit 1: the app crashed`), and a restart loop reads as `api restarted 4 times` from 3 restarts. Without an answer in time it falls back to the bare exit code. A stopped container's row in the panel says the same, with how long ago.
- **Agents**: the sessions of the coding agents you connect — Claude Code, Codex, Kiro and Gemini CLI — at the top of the panel, each with its project and state:
  - working;
  - waiting for you;
  - needs approval;
  - paused (Ctrl-Z);
  - finished;
  - failed (with the reason, such as a rate limit);
  - interrupted;
  - ended;
  - ended abruptly (the process went away without saying so: a crash, `kill -9` or a closed terminal).

  A toast says when a session needs approval or input, fails or ends abruptly, and when a turn of 30 seconds or more finishes. With **Toast Details** hidden, a toast names only the agent and what it needs.

  **Permission prompts from Claude Code, Codex and Kiro can be answered in the notch.**
  - **In the toast:** each prompt gets one: what the agent wants (for example *Claude Code wants to run a command*), the command, and **Deny** and **Allow**. With **Toast Details** hidden, the toast shows only the program (`npm …`) or the file name.
  - **In the panel:** if the toast goes before you answer, the prompt waits in Agents. A card there shows the tool and its command, with **Allow**, **Deny**, **Allow for this session** (only when the agent itself offers it for the session) and **Answer in Terminal**.
  - **Answered anywhere:** a prompt leaves both the toast and the panel the moment it's settled anywhere. That covers the notch, the terminal (the tool ran), Esc, a new message to the agent, the end of the turn, or the agent's process ending.

  Safety rules:
  - Nothing is ever allowed without your click on that card.
  - Allow and Deny respond only after the card has been shown for a second, so a click meant for something else can't land on it.
  - With no click within 60 seconds (`LCC_AGENT_WAIT`), the agent asks in its terminal as usual. **Answer in Terminal** hands over at once.
  - Gemini CLI's hooks can't allow, so its prompts stay in the terminal.

  See [Coding agents](#coding-agents).
- **Commands**: a zsh hook reports commands that ran longer than 10 seconds, and failed commands (non-zero exit) that ran longer than 2 seconds. When one finishes, a toast hangs below the notch with the command, its duration (or `exit 1` in red) and its directory. A failure also has a different glyph shape (an octagon instead of a circle), so it reads without color. The toast is sized to its text and stays below the menu bar: while it shows, the wing counters fade and the strip narrows to the notch, so the menus beside the notch are never covered. It stays 4 seconds (8 for a failure, 10 for one with a button), the time stops while the pointer is on it (a toast with a button keeps at least 2 seconds after the pointer leaves), and a click opens the panel at Commands. A toast's one button has its own click, which never opens the panel; after it, the toast's text changes in place to the result for 4 seconds. VoiceOver reads each toast as it appears and can press its button. **Toast Details** in the menu bar item is **Hide** by default: a command toast then names only the program (`npm failed`, `exit 1`, `after 43s`), and toasts leave out folders, AWS profiles and account IDs and cluster names, so a shared screen does not show them. Ports, process and container names stay. **Show** adds the full command, the folder and the names. The panel always shows everything. The last 25 commands are listed with exit status, duration, directory and time. Hover a row to copy the command or see the exact time. Most rows also offer Re-run in a new terminal window. A `kubectl`, `oc` or `helm` command that may change a cluster (see Production check) offers Copy only, so you can check the target in your terminal first. Commands stopped with Ctrl-C (exit 130) are listed as interrupted without a toast or sound. The hook setup note in that section disappears as soon as the hook reports anything, which a configured shell does at its first prompt, so a new terminal tab is enough. The empty row then says `Hook reported at 17:02`, or after an app restart `No shell has reported since launch` until a shell reports again (a new tab reports at once; shells already open report with their next command or change of `AWS_PROFILE` or `KUBECONFIG`). Its (i) button opens the setup note again (click again, or close the panel, to hide it). The menu bar item's menu says the same on its **Shell events** line.
- **Bookmarks**: commands you run often, such as a port-forward or a dev server, saved below Commands. Hover a command row and click the bookmark (or choose **Bookmark** from its actions) to save it with the folder it ran in; the form opens with both filled in, and you can add a name. **Add** in the section header (or on the row shown while the list is empty) opens the same form to type one: the command, an optional name, and an optional folder such as `~/code/shop`. Hover a bookmark to copy it or run it in a new terminal window in its folder, the same way as Re-run. A command that may change a cluster (see Production check) offers Copy only, so you can check the target in your terminal first. A bookmark whose folder is gone does not run; the section says so. The **⋯** on a row edits, moves up or down, or deletes it (no confirmation). The **⋯** in the section header imports or exports the list as JSON: import adds the file's bookmarks after yours and skips ones you already have. Bookmarks are kept in `~/Library/Application Support/LocalhostControlCenter/bookmarks.json`, readable by your user only. If that file cannot be read, the app keeps it as `bookmarks.json.corrupt-<date>`, starts an empty list and says so, so it is never overwritten.
- **Context**: the panel's first section shows the kubectl cluster by its short name (`prod-eks` for `arn:aws:eks:…:cluster/prod-eks`, GKE `gke_project_zone_cluster` and Teleport `proxy.example.com-cluster` names are cut the same way; hover for the full name), its namespace, and a labeled **Switch** menu (runs `kubectl config use-context`). **Mark prod** on the row (or **Production Contexts** in the menu bar item) marks a context as production: it then shows a red `Prod` badge in the panel and a red dot in the collapsed notch (grey otherwise). The active AWS profile shows its account ID and region; for long-lived keys the account is decoded offline from the access key ID, and the key itself is not kept. SSO sessions and assumed roles also count down to their expiry, amber under 10 minutes and red under 2; a toast appears at 5 minutes and again when they expire, and the right wing shows the minutes left from 10 minutes. Long-lived keys show no countdown. The first time the current context is marked production, the section offers once to *Also ask y/N in the terminal before changes* to it: **Turn on** or **Not now** (see [Production check](#production-check)); **Production Check in Terminal** in the menu bar item turns it on or off later.
- **Tunnels**: `kubectl port-forward` and `ssh -L` processes get their own rows. When one dies without you pressing Ctrl-C, a toast appears and the row offers **Restart**, which runs the exact same command line again in a new terminal window in its old directory.
- **Named ports**: hover a port and click the tag to name it (`3000 → shop frontend`). The app also remembers who last held each port, so "address already in use" after a crash can be traced back: **Recently freed** lists the last holder, its project folder and when.
- **Left running**: dev servers that kept running after the terminal that started them closed (`nohup npm run dev &`, then the tab was closed) are grouped at the top of Ports as **Left running · 3** (*Servers whose terminal is gone*), closed by default. Each row names the project folder, what runs and for how long (`next dev, 2 days, terminal is gone`) and its ports. Hover a row for **Stop** (SIGTERM; **Force kill** appears if it is still running 3 seconds later) or **Keep** (the eye), which takes it out of the group until it restarts, across app restarts. A server counts as left running when it is node, Python, Ruby, Bun, Deno, Java, PHP or a `go run` binary, has no terminal, and every parent up to launchd has none either, with the first one a dev tool or a shell working in a project folder. A server in an open terminal, a Homebrew or launchd service (they run in `/`), an app's or an editor's helpers and anything else never enter it. No toast, wing or dot comes with it.
- **Disk almost full**: when the startup disk's free space (as Finder counts it, purgeable space included) falls under 10%, one toast says `Disk is almost full` / `12 GB left. Click to see what is big.` with `8% free`, and the right wing shows the disk and its percent in amber. It does not repeat until free space has been over 15% and falls again, an app restart included. While it lasts, the panel's last section, **Disk** (with its own jump link and amber dot), lists the five largest developer folders over 1 GB by space on disk (not file length, so a sparse disk image counts what it takes): Xcode DerivedData, iOS simulators, package caches (npm, Yarn, pnpm, pip, Homebrew, CocoaPods, Gradle, Go, Cargo), the node_modules of projects where your commands ran or servers listened, and what Docker says its images, containers and volumes take (`GET /system/df`). Hover a row for **Reveal in Finder**; nothing is ever deleted or moved. Folders are sized only while the panel is open and the disk is low, starting once the open motion is over, and the result is kept for 5 minutes; closing the panel stops a scan. Folders in Desktop, Documents, Downloads, iCloud Drive and other volumes, and everything in ~/Library outside the folders above, are never read, so no permission prompt appears (the section says how many it skipped). **Hide for today** on the section hides the section, the link and the wing until midnight. **Warn When Disk Is Almost Full** in the menu bar item turns it off. Free space itself is read once a minute.

<p align="center">
  <img src="docs/images/port-in-use.png" width="400" alt="A toast below the notch: Port 4917 is in use. Python, running 3 s. A button: Stop Python.">
  <img src="docs/images/port-freed.png" width="400" alt="The same toast after the click: Stopped Python. Port 4917 is free. Run your command again.">
</p>

<p align="center">
  <img src="docs/images/port-container.png" width="400" alt="A toast: Port 4920 is in use. Docker container db. A button: Stop db.">
  <img src="docs/images/port-airplay.png" width="400" alt="A toast: Port 5000 is AirPlay Receiver. Not your app. Turn it off in System Settings. A button: Open System Settings.">
</p>

<p align="center">
  <img src="docs/images/strip-disk.png" width="409" alt="The collapsed strip: on the left a grey kubectl dot and a box with 0/0 containers, on the right an amber disk glyph with 10%.">
</p>

Collapsed, the app is a slim black strip that curves out of the notch, with a 52pt wing on each side. Every number has a glyph: on the left the kubectl dot, a box and the containers as running of all (`0/1`, the same figure as the panel's Containers header; the box turns into a red triangle when a container needs attention), on the right a radio-waves glyph and the listening ports (`14`) or, when temporary AWS credentials run out within 10 minutes, a key and the minutes left. The counts are the last known ones (kept across launches), so the strip never shows an empty or placeholder value; the notch appears once the first data is in. Hover over it (or click it) to open the panel; move the cursor away, press Esc or click elsewhere to close it.

The panel is the notch growing downward: a neck exactly as wide as the collapsed strip hangs from the notch, and just below the menu bar its sides curve out into the panel body. Only the strip is inside the menu bar, so the frontmost app's menus beside it stay readable while the panel is open. The panel is centered on the physical notch (measured: 735.5pt on a 179pt notch centered at 735.5pt). Its body is the dark HUD material (`NSVisualEffectView`, `.hudWindow`) under a 76% black tint, with a hairline border at 10% white and a shadow. All sections are stacked in one scroll view; the links at the top (Agents, Context, Ports, Containers, Commands, Bookmarks) jump to them. A link shows a count only when its section needs you, in the status color (**Agents 2** in amber while a prompt waits); the counts are in the section headers. Bookmarks has a link once you save one; when the links are short of space it shows as a bookmark glyph, or is left out. Rows are 36pt, with 13pt titles and 11pt details, and a status dot (green, amber, red) is the one way a row shows how something is doing. The visible part always ends at a row edge, the edges fade when there is more above or below, and a footer says how many rows are below and scrolls there. On displays without a notch a "fake notch" pill is drawn at the top center of the screen instead.

The strip, the toast and the panel are one outline in one window, drawn at three sizes; nothing cross-fades, and the outline is solid in every frame. Opening animates it with springs (response 0.38, damping 0.75) in stages: the body grows out of the neck and widens first, then drops (from 25% of the stage time), and the content fades in last (from 60%), so no frame shows the full panel at partial opacity. Closing is one motion back into the notch: the content fades out, then the whole shape retracts on critically damped springs. The body's step past the neck shrinks in proportion to its depth, so the shape keeps its proportions and is as narrow as the neck when it reaches the menu bar; then the notch's own round-cornered shape slides up into it. Nothing stops halfway, and no band or ledge is left under the menu bar. The wing counters stay visible in every frame of a close, and the drop shadow fades in with the drop and out from the first frame of a close. At 60 Hz an open takes 617ms and a close 350ms.

The motion runs on the render server, not on the main thread. When the target changes, the app samples the springs ahead of time at the display's frame interval and hands the whole trajectory to Core Animation as keyframe animations of the outline (`CAShapeLayer.path`, an explicit `shadowPath`, the masks and opacities), asking for 80-120 fps while it plays (`CAFrameRateRange`; a 60 Hz display runs it at 60). The three content views (wing counters, toast, panel) are separate SwiftUI views laid out once at their final size; the motion only clips and fades them, so SwiftUI does no work per frame. A new target in the middle of a motion starts from the frame on screen, in either direction. Port, Docker, kubeconfig and AWS polls run off the main thread and publish only what changed.

**VoiceOver**: each row of the panel is one element that reads its status and details, and lists the actions the pointer would reveal by hovering in the Actions menu (VO-Command-Space): Copy command, Bookmark and Re-run, a bookmark's Run, Edit, Move up, Move down and Delete, Kill with SIGTERM or Force kill with SIGKILL, Stop container, Name this port, Mute alerts, Restart container, Mark as production. Harmless actions come first, and those that stop, kill, restart, run, re-run, delete or switch something come last. Nothing runs when a row is merely selected or activated; each action has to be picked by name, and an action appears only when its button would (Force kill only after SIGTERM failed, Re-run only for commands that cannot change a cluster).

**Keyboard** (macOS 14 and later): press **Control-Option-Command-L** from any app, or choose **Open Panel** in the menu bar item, and press Tab. Each row is one stop; the focused row lights up and shows its buttons, as it does under the pointer, and the panel scrolls to show it. **Return** or **Space** opens the row's actions in a small menu below it, by the names VoiceOver uses. Harmless actions such as Copy command and Name this port come first; Kill, Stop, Restart, Re-run, Run, Delete and Switch come last, below a divider, because in an open menu Tab and the down arrow highlight the first item and Return chooses it. A row whose actions are all of that kind starts with **Copy details**, which copies the row's name. Arrow keys move through the menu, Return chooses and Esc closes it, and the panel keeps the keyboard afterwards. Command-C copies the focused command. Moving focus or opening a menu never runs anything. Esc closes the panel and hands the keyboard back to the app you were typing in. Moving the pointer returns to hover, so the focus the panel takes when the pointer enters it never lights a row.

**When the menu bar is full**: on a MacBook with a notch, macOS hides menu bar items that do not fit, and the app's globe can end up behind the notch. Two ways stay open. Control-Option-Command-L opens and closes the panel from any app, with the keyboard in it (a Carbon hot key, so no Accessibility permission; `defaults write dev.localhostcontrolcenter.app panelHotKey -bool NO` turns it off, and Open Panel shows it only while it is on). The **⋯** button at the top right of the panel opens the same menu as the globe: Open Panel, hook setup, sounds, Launch at Login, the production check and Quit.

**Reduce Motion** replaces the springs with a 150ms cross-fade: nothing moves, the old shape fades out and the new one fades in. **Reduce Transparency** replaces the HUD material with an opaque body (#1C1C1F). Both follow System Settings > Accessibility > Display as soon as they change. To try either without changing the system setting, turn it on for this app only: `defaults write dev.localhostcontrolcenter.app reduceMotion -bool YES` (or `reduceTransparency`), and `defaults delete` it again.

To measure the motion, `defaults write dev.localhostcontrolcenter.app motionLog -bool YES`: while a motion plays, a display link records each display frame (`timestamp`, `targetTimestamp` and when its callback ran), and one JSON line per motion is appended to `~/Library/Application Support/LocalhostControlCenter/motion.log`. Since the motion itself runs on the render server, a late callback there means the main thread was busy, not that the motion dropped a frame; screen recordings and the Instruments Animation Hitches template show what reached the screen. The log also gets a `key-on` or `key-off` line when the notch window takes or gives up the keyboard, and `disk-scan`, `disk-scan-done` or `disk-scan-stopped` when the Disk section sizes folders. Nothing is recorded while the setting is off.

To try the disk warning on a disk that is not full, raise its thresholds (fractions of the disk) and restart the app: `defaults write dev.localhostcontrolcenter.app diskWarnBelow -float 0.95` and `diskRearmAbove -float 0.97`. Afterwards quit the app, `defaults delete` both keys and `diskWatch` (the saved dip), and start it again.

The keyboard stays with the app you are typing in. The panel takes it only while it is open and the pointer has moved into it (or it was opened with Control-Option-Command-L or from the menu bar item), so Esc and renaming a port work, and gives it back when it closes, however it closes. The strip and the toasts never take it: a click on a toast or its button acts without moving the keyboard.

Contrast was measured on screen. The panel body's lightest background is #323333 over the light Silver desktop picture (#2F2F2F over a pure white window, #1E1E1F over the dark Space Gray picture); hovered rows add 6% white (#3E3F3F). Against those, primary text is 11.4:1 (9.5:1 on a hovered row), secondary text 6.8:1 (5.9:1), red 5.8:1 (4.8:1), orange 7.6:1 (6.3:1), green 8.1:1 (6.7:1) and blue 7.1:1 (5.9:1). Buttons keep a white label on a neutral fill (at least 5.1:1), with the color on the glyph only, and badges are outlined, because colored text on a fill of its own color falls below 4.5:1. **Allow** on an agent's prompt is the one light button, with dark text.

## Requirements

- macOS 13 Ventura or later, on Apple silicon or Intel. A notch is optional.
- To build it: Xcode or the Command Line Tools with Swift 5.10 or later (`swift --version`).
- Optional: Docker Desktop, OrbStack, Colima or Rancher Desktop for the Containers tab.
- Optional: zsh (the macOS default shell) for the Commands tab.

## Build and run

```sh
git clone https://github.com/HimanshuKumar17052001/localhost-control-center.git
cd localhost-control-center

./scripts/build-app.sh                # builds and signs build/LocalhostControlCenter.app
open build/LocalhostControlCenter.app

./scripts/build-app.sh --install      # also copies it to ~/Applications and launches it
```

`--install` quits a running copy first (`pkill -x LocalhostControlCenter`), replaces `~/Applications/LocalhostControlCenter.app` and opens it. Quit a copy installed with Homebrew or from a DMG before you run your own build: only one copy can receive the zsh hook's events. `--universal` builds one binary for Apple silicon and Intel, and `--adhoc` signs ad hoc even when you created the development identity described [below](#why-it-is-not-sandboxed-or-on-the-app-store). `./scripts/package-release.sh` does both and writes the DMG, the zip and `SHA256SUMS` of a release to `build/release/`. The app has no Dock icon; use the network icon in the menu bar to open the panel, copy the zsh hook setup, toggle sounds, Toast Details, the disk warning, Launch at Login, production contexts or the production check, see which Docker socket is in use, or quit.

Development loop:

```sh
swift build
swift run LocalhostControlCenter      # runs unbundled; Launch at Login is disabled in this mode
swift test
```

`swift build`, `swift run` and `swift test` accept `--disable-sandbox`. You only need it when the shell itself already runs inside a sandbox (some CI runners and coding agents), where SwiftPM's own sandbox cannot start. The build script always passes it.

## Coding agents

**Connect Agents** in the menu bar item lists the agents found on this Mac (their config folder exists). **Connect** shows exactly what changes before anything does:

- **Claude Code:** hooks merged into `~/.claude/settings.json`. Its other settings stay; the file is rewritten in sorted key order.
- **Codex:** hooks merged into `~/.codex/hooks.json`. Codex runs new hooks only after you trust them once: in Codex, type `/hooks`.
- **Kiro:** a file of the app's own, `~/.kiro/hooks/localhost-control-center.json`.
- **Gemini CLI:** hooks merged into `~/.gemini/settings.json`. Status only.

Before a change, a copy of the file is saved as `<file>.lcc-backup-<date>` (mode 0600). The app's entries are never added twice, a file that isn't valid JSON is never overwritten, and **Disconnect** takes out only the app's entries. Every hook runs the app's helper, `~/Library/Application Support/LocalhostControlCenter/lcc-agent.zsh`, which passes the hook's JSON to the app over a socket only your user can open (`agents.sock`, mode 0600). When the app isn't running, the helper exits at once and prints nothing, so the agent goes on as usual.

Cursor's command-line agent is listed when it runs, but isn't connected: its hooks are only partly supported yet.

Agents connected with 0.3.0 lack the hook that clears a prompt answered in the terminal (`PostToolUse`). The Agents section and the menu then offer **Update hooks**, which connects again with the same dialog.

## zsh hook setup

On every launch the app copies its hook to `~/Library/Application Support/LocalhostControlCenter/lcc.zsh`. `~/.zshrc` needs one line that loads it.

The simplest way: choose **Set Up zsh Hook…** in the menu bar item (or **Add to ~/.zshrc…** in the Commands section). The app shows the line, and only after you click **Add Line** does it:

- save a copy of the file as `~/.zshrc.lcc-backup-<date>` (readable only by you);
- add a comment and the line at the end.

It never adds the line twice. A `~/.zshrc` that links into a dotfiles repository stays a link; the change goes to the file it points to. **Remove zsh Hook from ~/.zshrc…** takes out the comment and the line, nothing else, again after a copy.

The app leaves `~/.zshrc` alone, and says why, if:

- the file already has a line that mentions the hook in another form, such as one pasted with curly quotes. Here it offers to replace that line, after showing it.
- a line adds text to `~/.zshrc` itself each time a terminal starts, which can repeat without end;
- the file is larger than 1 MB, or is not text;
- `~/.zshenv` sets `ZDOTDIR`, so zsh reads a `.zshrc` elsewhere.

Or add the line yourself (**Copy zsh Hook Setup** puts it on the clipboard). Paste it into an editor, not through a chat app, which may turn its straight quotes into curly ones:

```sh
[[ -r "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh" ]] && source "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh"
```

Open a new terminal and try it:

```sh
sleep 11        # a toast appears when it finishes
```

The hook uses zsh's `preexec` / `precmd` hooks and the built-in `zsh/net/socket` module. Each report is sent from a disowned background subshell, so the prompt never waits for the app and nothing is printed if the app is not running. `$?` is preserved. Settings, as environment or shell variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `LCC_MIN_SECONDS` | `10` | Only report commands that ran at least this many seconds. |
| `LCC_MIN_FAIL_SECONDS` | `2` | Report failed commands (non-zero exit, except Ctrl-C) that ran at least this many seconds, so typos raise no toast. A port clash fails faster, so a quicker failure is sent too when the command names a port or starts a dev server, marked `"quick":true`: the app shows it only if that port is held by another process, and otherwise neither shows nor lists it. |
| `LCC_IGNORE` | `(vim nvim vi nano less more man top htop btop ssh mosh tmux screen watch tail fzf lazygit)` | Commands that are never reported. The first word is checked after `VAR=value` prefixes and the precommand words `sudo`, `time`, `nohup`, `env`, `command`, `builtin`, `noglob` and `exec` (plus their options), so `sudo -E vim` counts as `vim`. |
| `LCC_SOCKET` | `$HOME/Library/Application Support/LocalhostControlCenter/events.sock` | Where the app listens. |
| `LCC_PROD_CHECK` | | `off` turns the production check off in this shell. |
| `LCC_PROD_FILE` | `$HOME/Library/Application Support/LocalhostControlCenter/prod-check` | The production contexts the app writes while the check is on. |

Example: `export LCC_MIN_SECONDS=30` and `LCC_IGNORE+=(k9s)` in `~/.zshrc` after the source line.

What gets reported:

- **Command history stays on your Mac.** The hook sends events to the app over a local Unix socket (mode 0600, current user only). The app keeps the last 25 commands in memory until you clear them or quit.
- Command lines are shown with anything that looks like a secret replaced by `•••`: values of `--password`, `--token`, `--api-key` and similar options, `PASSWORD=`/`TOKEN=`/`SECRET=` assignments, `Authorization:` headers, `user:password@` in URLs, `mysql -p...`, and known token formats (AWS access keys, GitHub, GitLab, Slack and OpenAI tokens, JWTs). Copy places the original text on the clipboard. Re-run writes the original text into a temporary launcher file that only your user can access. Bookmarks follow the same rules on screen. `bookmarks.json` and exported files keep commands as typed, tokens included, with mode 0600 in a folder only your user can open. A bookmark form that opens with a command that looks like it holds a secret shows it hidden until you click **Show to edit**.
- On each prompt where `AWS_PROFILE` or `KUBECONFIG` changed (and on a shell's first prompt), the hook also sends their values, so the app knows which profile and kubeconfig the newest shell uses.

- The full command line is sent to the app and shown in the notch and the Commands tab, and it stays on screen during screen sharing. Start a command with a space to keep it private: commands typed with a leading space are never reported. This is the same convention as zsh's `setopt histignorespace`, which keeps them out of history.
- Jobs suspended with Ctrl-Z (exit 146) are not reported. Resuming one with `fg` reports `fg` when it finishes.
- Commands stopped with Ctrl-C (exit 130) are listed as interrupted but raise no toast or sound. So are commands whose server you stopped with Stop or Kill in the panel or a toast (`you stopped it`, usually exit 143): the app notes the stopped process and the shell above it, and a report from that shell within 15 seconds is put down to the stop. A failure in another shell, such as the command that found the port taken, is still a failure.

### Production check

Off until you turn it on (the Context section's offer, or **Production Check in Terminal** in the menu bar item). Then Enter on a line with a `kubectl`, `oc` or `helm` command that may change a cluster, whose context you marked production, asks first:

```
$ kubectl delete pod api-7f9c -n payments
LCC: this changes production (context: prod-eks).
Run it? [y/N]
```

`y` runs it. Enter or `n` does not (`Not run.`), and any other key puts the command back on the line to edit.

Only reads never ask: `kubectl` and `oc` `get`, `describe`, `logs`, `top`, `events`, `explain`, `diff`, `wait`, `version`, `cluster-info`, `api-resources`, `port-forward`, `proxy`, `config`, `rollout status` and `history`, `auth can-i`; `helm` `list`, `status`, `history`, `get`, `show`, `template`, `lint`, `diff`, and the commands for local charts and repositories (`repo`, `dependency`, `package`, `pull`, `create`). Every other subcommand asks, including `create`, `replace`, `edit`, `set`, `label`, `cordon`, `taint`, `exec`, `rollout undo` and plugins, and `helm install`, `rollback`, `delete` and `test`. Each command of the line is checked: after `&&`, `;` or `|`, behind your aliases (`k delete`), behind `sudo`, `env`, `xargs`, `watch`, `microk8s` or Teleport's `tsh kubectl`, and inside `if` or `while`. The hook reads the line both with aliases expanded and as typed, so an alias such as `kubectl='tsh kubectl'` never hides a change. Shell functions and scripts are not looked into.

For each command, the hook first checks for an explicit `--context` or Helm’s `--kube-context`. If the command names a file with `--kubeconfig`, the hook reads its `current-context`. Otherwise it uses the first file that sets a context in a `KUBECONFIG=…` prefix on the command, then in `KUBECONFIG`, or `~/.kube/config` when that variable is empty. While the check is on, the app keeps `prod-check` in its Application Support folder (`on`, then one production context per line), so the check works with the app closed; it is removed when the check is turned off. The widget reads it with zsh builtins (about 0.2 ms) and lets the command run when anything is missing or unreadable, or when the check takes over 50 ms. Scripts and `zsh -c` are never affected: only the interactive line editor's Enter is wrapped, keeping any `accept-line` another plugin defined. A confirmed command is reported whatever its duration and listed in Commands with a red `Prod` badge (`exit 0, 3s, ran on prod-eks, you confirmed`), without a toast. Command history offers **Copy** instead of **Re-run** for a confirmed production change and for every command that may change a cluster by the rules above, even when the production check is off: a re-run would use whatever context is current and skip this question. Paste it in a terminal to check the active cluster first. Read-only commands such as `kubectl get pods` still offer **Re-run**. `export LCC_PROD_CHECK=off` turns it off in one shell.

### Sending a test event by hand

The app listens on a Unix socket (mode 0600, current user only) for newline-delimited JSON:

```sh
printf '{"type":"command_finished","command":"npm test","exit_code":0,"duration":134,"cwd":"%s","finished_at":%s}\n' \
  "$PWD" "$(date +%s)" | nc -U "$HOME/Library/Application Support/LocalhostControlCenter/events.sock"
```

Use a non-zero `exit_code` to see the failure style (`130` is shown as interrupted and raises no toast). Optional fields are `cwd`, `term_program`, `shell_pid`, `finished_at` (Unix seconds) and `quick` (see `LCC_MIN_FAIL_SECONDS`). To see the port toast, start something on a port and send a failure that names it:

```sh
python3 -m http.server 4917 --bind 127.0.0.1 &
python3 -m http.server 4917 --bind 127.0.0.1    # fails at once: a "Port 4917 is in use" toast with Stop
```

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

The container list is polled every 3 seconds while the panel is open and every 5 seconds while it is closed (10 on battery), so alerts still work. CPU and memory are sampled only while the panel is open.

Where a listener cannot be told apart from a VM's port forwarder (no command line, or a bare `ssh` such as older Colima/Lima forwards) and a container publishes the same port, the row offers the safe action, **Stop** (the container), not Kill. If Docker is not running, the Containers tab says so and lists the paths it tried. Alert rules:

- A running container that exits or dies raises an alert one poll (about 3 seconds) later, and only if it still exists and is still down. `docker compose down` stops and then removes each container, so it normally raises nothing. A container that is started again within that poll (`docker restart` from a terminal) raises nothing either.
- Stops from a terminal (`docker stop`, `docker compose stop`) do raise an alert. Exit codes 0 and 143 (SIGTERM) are shown as information with the Glass sound; other codes, including 137 (SIGKILL after the stop timeout, or the OOM killer), are errors with the Basso sound.
- A crash under a restart policy (`running` to `Restarting (1)`) or a health check that turns unhealthy raises an alert right away. Repeats for the same container back off: the next one after 5 minutes, then 15, then every 60. The count starts over once the container has been running and healthy for 10 minutes.
- Click a toast (it opens the panel) to acknowledge it, or press the bell button on the container's row: that container raises no more alerts and stops turning the notch red until it has been healthy for 10 minutes.
- The red state is held for two polls after the last bad one, so a restart loop reads as one sustained problem instead of flickering between red and green.
- Containers you restart, stop or start from the app raise no alerts for 15 seconds.

## Polling and battery

| What | Panel open | Closed, on power | Closed, on battery |
| --- | --- | --- | --- |
| Ports (`lsof`) | 3s | 15s | 30s |
| Containers (Docker socket) | 3s | 5s | 10s |
| kubeconfig (file modification time only) | 5s | 5s | 15s |
| AWS files | 30s | 30s | 30s |

Ports are also re-scanned right after an app launches or quits. Opening the panel scans ports and containers at once; closing it only slows the schedule down. `lsof`, `ps`, the Docker requests and the file reads all run off the main thread, and a poll that finds nothing new changes nothing on screen.

## kubectl and AWS

kubectl: the app reads `current-context` and `contexts` from `KUBECONFIG` of the newest shell, or `~/.kube/config`. It never reads or keeps cluster credentials. Production contexts are marked with **Mark prod** on the Context row or under **Production Contexts** in the menu bar item, and stored in `defaults read dev.localhostcontrolcenter.app productionKubeContexts`.

AWS: the profile is `AWS_PROFILE` of the newest shell, else `default`. The app reads `~/.aws/config`, `~/.aws/credentials`, `~/.aws/sso/cache/*.json` and `~/.aws/cli/cache/*.json`, and keeps only profile names, start URLs, role ARNs, account IDs, regions and expiry times. Access keys and tokens are dropped while parsing; for long-lived keys the 12-digit account ID is first decoded from the access key ID (an offline calculation, no AWS call). SSO profiles count down to the SSO token's expiry and `role_arn` profiles to the cached role credentials; long-lived keys have no expiry and show no countdown.

Re-run and Restart write the original command to a temporary file in `~/Library/Application Support/LocalhostControlCenter/run/`. The app opens it with your default handler for `.command` files, usually Terminal. The file deletes itself as soon as it starts. If the handler accepts the file but never starts it, the app removes it after one hour, or the next time you open the app if that hour has already passed.

Both actions use the recorded working directory. If that folder has moved, was deleted, or can no longer be entered, the app or terminal reports the problem and stops before running the command. A tunnel with no recorded directory starts in your home folder.

## Diagnostics

```sh
/Applications/LocalhostControlCenter.app/Contents/MacOS/LocalhostControlCenter --diagnose
```

(or `build/LocalhostControlCenter.app/…` for your own build) prints a text report and exits without opening any window: the app's version, each screen with its frame, safe area, auxiliary areas, the computed notch rectangle, the one notch window, the collapsed strip and the panel body (with the panel's offset from the notch center), the listening ports lsof reports, every Docker socket candidate and the result of listing containers, the kubeconfig and AWS profiles, the event socket path and whether the hook is installed and sourced from `~/.zshrc`. Each check reports its error instead of failing, so the report is useful over ssh or inside a sandbox too.

To open or close the panel of a running copy (screenshots, demos), post a distributed notification, optionally naming a section to scroll to (`context`, `ports`, `containers` or `commands`):

```sh
swift -e 'import Foundation; DistributedNotificationCenter.default().postNotificationName(.init("dev.localhostcontrolcenter.app.openPanel"), object: "ports", userInfo: nil, deliverImmediately: true)'
```

`dev.localhostcontrolcenter.app.closePanel` closes it. `--open-panel` on the command line, or `defaults write dev.localhostcontrolcenter.app openPanelOnLaunch -bool YES` before the next launch, opens it once at startup.

## Why it is not sandboxed or on the App Store

The app needs to run `lsof` and `ps`, send signals to your processes and connect to the Docker socket in your home directory. None of that is possible inside the App Sandbox, so the app is unsandboxed and distributed outside the App Store: as source, and as builds signed ad hoc on GitHub Releases (see [Install](#install)).

`scripts/build-app.sh` signs the bundle ad hoc (`codesign --sign -`) unless you created a local development identity. That is enough to run a build you made on your own Mac, but macOS ties permissions (Accessibility, Automation) to the signature, and an ad hoc signature changes with every build, so every rebuild loses them. To keep them across rebuilds:

```sh
./scripts/dev-signing.sh            # once: a self-signed code signing certificate, in its own keychain
./scripts/build-app.sh --install    # now signs with "Localhost Control Center Development"
./scripts/dev-signing.sh --remove   # deletes the certificate and its keychain again
```

The certificate lives in `~/Library/Developer/LocalhostControlCenter/dev-signing.keychain-db` (not your login keychain), is trusted for code signing only, and is valid on this Mac only. It is not a Developer ID: other Macs still see an unidentified developer.

If you copy the .app from another machine or download it, Gatekeeper quarantines it: see [Opening an app that is not notarized](#opening-an-app-that-is-not-notarized).

The app does not need Accessibility or Screen Recording permission. Hover detection uses mouse-move event monitors, which macOS allows without extra permissions.

## Architecture

The package has two targets plus tests:

- **LCCCore** (library, Foundation/Darwin/CoreGraphics only): everything that can be tested without a GUI. lsof and ps parsing, kill policy, the Force kill decision and port-to-container matching, the ports a failed command wanted and who holds them, left-running servers, a small HTTP/1.1 client over Unix sockets, Docker socket selection and the Docker models, CPU/memory math, container alert diffing and tracking between polls, why a container stopped, free disk space and the developer folders that fill it, the event socket server and decoder, the notch outline and its motion, toast text and formatting.
- **LocalhostControlCenter** (executable, AppKit + SwiftUI): the notch panel, hover handling, the menu bar item, `ObservableObject` stores that poll LCCCore on background tasks, the SwiftUI views and `--diagnose`.

```
Package.swift
Sources/
  LCCCore/
    Alerts/      FlashAlert (panel sections, toast text, sounds)
    AWS/         AWSSession (config/credentials/cache parsing, expiry), AWSAccount
    Commands/    CommandEvent (and the shell's AWS_PROFILE/KUBECONFIG event),
                 EventSocketServer, ShellCommand (splits a command line into words),
                 Bookmarks (saved commands), BookmarkFile (bookmarks.json)
    Disk/        DiskSpace (free space, one warning per dip), DiskScan (sizes
                 developer folders on demand)
    Docker/      UnixHTTPClient, HTTPResponseParser, DockerClient, DockerModels,
                 DockerSocketLocator, ContainerStats, ContainerStatus,
                 ContainerAlertDetector, ContainerAlertTracker, ContainerExit (why
                 a container stopped)
    Kube/        KubeConfig (kubeconfig parsing, short cluster names, production marks)
    Notch/       NotchGeometry, NotchSilhouette (the outline path),
                 SilhouetteParams (collapsed, toast and open targets),
                 SilhouetteAnimator (staged springs between them, sampled into
                 trajectories; the Reduce Motion cross-fade)
    Ports/       ListeningPort, LsofParser, PortScanner, ProcessControl, PortAction,
                 PortListing (titles, sorting, grouping by program), Tunnel, PortBook,
                 PortHints (the ports a command wanted), PortClashFinder (who holds
                 them), LeftRunning (servers whose terminal is gone)
    Support/     AppPaths, Formatting, HookSetup, Redactor, ProtectedFolders (where
                 reading would raise a permission prompt)
  LocalhostControlCenter/
    main.swift, AppDelegate.swift, Diagnose.swift, HookInstaller.swift
    Models/      NotchState, AlertCenter, PortsStore, ContainersStore, CommandsStore,
                 BookmarksStore, KubeStore, AWSStore, DiskStore, Power, SystemSettings, TerminalLauncher
    Notch/       NotchPanel (the one window), NotchWindowController, NotchSurface (the
                 outline's Core Animation layers and keyframe playback), NotchMotion
                 (samples the springs, Reduce Motion, the motion log), HoverMonitor,
                 ScreenGeometry
    Views/       CollapsedView, FlashView (the toast), PanelView,
                 ContextSection, PortsSection, ContainersSection, CommandsSection,
                 BookmarksSection, DiskSection, NotchStyle (colors, fonts, the row and action grammar)
Tests/LCCCoreTests/   XCTest suites for LCCCore and the zsh hook
Tests/LocalhostControlCenterTests/   App store integration tests with loopback listeners
shell/lcc.zsh         the zsh hook
Resources/Info.plist  bundle metadata (LSUIElement, bundle id dev.localhostcontrolcenter.app)
scripts/build-app.sh  release build, .app assembly and signing
scripts/package-release.sh  the release DMG, zip and checksums
scripts/dev-signing.sh  the local development signing identity
.github/workflows/    CI on every push and pull request; the release build on v* tags
```

There are no third-party dependencies.

## Roadmap

- Signing with an Apple Developer ID and notarization, so downloads open without the Gatekeeper warning, then Sparkle for updates outside Homebrew. Both need a paid Apple Developer account.
- Out of scope on purpose: agent status (many apps already do it), and image or volume management (OrbStack and Docker Desktop do that; the notch stays glanceable).

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers the setup, where code goes, the rules the code keeps and how releases are made. Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md). Please report security problems privately, as [SECURITY.md](SECURITY.md) describes, and see [CHANGELOG.md](CHANGELOG.md) for what changed in each release.

## License

[MIT](LICENSE). Copyright © 2026 Himanshu Kumar.
