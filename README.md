<p align="center">
  <img src="docs/images/icon.png" width="128" alt="The app icon: LCC in green on a dark rounded square with a green border, a notch with a green dot at the top, and an outline mouse pointer hovering over the letters.">
</p>

# Localhost Control Center

[![CI](https://github.com/HimanshuKumar17052001/localhost-control-center/actions/workflows/ci.yml/badge.svg)](https://github.com/HimanshuKumar17052001/localhost-control-center/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/HimanshuKumar17052001/localhost-control-center)](https://github.com/HimanshuKumar17052001/localhost-control-center/releases/latest)
[![macOS 13 or later](https://img.shields.io/badge/macOS-13%2B-black)](#install)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Your Mac's notch, turned into a control center for local development. See what's running and what's wrong (ports, containers, coding agents, worktrees, commands, your cluster and cloud session) and fix it in one click.

<p align="center">
  <img src="docs/images/panel-top.png" width="380" alt="The open panel. Agents: Claude Code wants to run npm run db:migrate in shop, with Deny and Allow; Codex is working in api. Context: the kubectl cluster prod-eks, marked Prod, in namespace payments, and the AWS SSO profile shop-prod with 48 minutes left. Ports: a port-forward to svc/api on 8080, bun on 5173, OrbStack's two ports and shop web on 3000.">
  <img src="docs/images/panel-end.png" width="380" alt="The same panel scrolled down. Containers: shop-redis-1 at 20% CPU, and worker, which ran out of memory 12 minutes ago. Commands: pytest failed with exit 1; npm run build, docker compose up and kubectl rollout status succeeded. Bookmarks: three saved commands and a plus to add one.">
</p>

Free and open source (MIT), native Swift, no dependencies, no analytics. Nothing about you leaves your Mac.

## What it does

- **Ports**: every listening port and the program behind it, servers started with `sudo` included. Stop one of yours in a click. When a command fails because its port is taken, a toast names the holder and offers to stop it.
- **Coding agents**: Claude Code, Codex, Kiro and Gemini CLI sessions at a glance. Allow or deny an agent's permission prompt right from the notch, and click an agent's toast to jump to its terminal tab or editor.
- **Worktrees**: your git worktrees with what's uncommitted, what's merged, and which ports and agents run in each. Open one in your editor, make one with its `.env` files, or remove one safely.
- **Containers**: Docker Desktop, OrbStack, Colima or Rancher Desktop. Start, stop and restart, see CPU and memory, and find out why one stopped.
- **Commands**: a toast when a long command finishes or one fails. Re-run, copy or bookmark it.
- **Bookmarks**: the commands you run often, one click away.
- **Run commands**: type, paste or pick one and read its output right in the notch. Run several at once, go to any folder, and bookmark the ones worth keeping.
- **Yours to place**: it starts in the notch. Drag it to any edge of any screen, and it stays there.
- **Context**: your kubectl cluster and AWS session, with an optional y/N check before a command changes production.
- **Disk**: a warning when the disk is almost full, with the biggest developer folders to look at.

<p align="center">
  <img src="docs/images/toast-approval.png" width="300" alt="A toast below the notch: Claude Code wants to run a command, npm run db:migrate, in shop, with Deny and Allow.">
  <img src="docs/images/toast-port.png" width="317" alt="A toast below the notch: Port 4917 is in use, exit 1. Python, running 2 s. A button: Stop Python.">
</p>

<p align="center">
  <img src="docs/images/edge-pill.png" width="42" alt="The widget at the right edge of the screen: an upright pill with 2 of 3 containers and 3 ports.">
  <img src="docs/images/edge-panel.png" width="300" alt="The panel opened from the edge, with a grabber at its top. Ports: nginx on 80, run by root; shop web on 3000; postgres on 5432. Containers: two running, and worker, which ran out of memory.">
</p>

<p align="center">
  <img src="docs/images/worktrees.png" width="300" alt="The Worktrees section. fix/login in shop has 2 uncommitted files and Codex working in it; feat/checkout serves port 3000; feat/search is merged into main. Below the list: 2 folders are gone, with Clean Up.">
  <img src="docs/images/run.png" width="300" alt="The run box at the top of the panel, in ~/code/shop. npm install and npm test ran one after the other and are done, with their output below; npm run dev is still running and is bookmarked.">
</p>

## Install

macOS 13 or later, on Apple silicon or Intel. No notch? The app draws one at the top of the screen.

**Homebrew** (recommended):

```sh
brew install --cask HimanshuKumar17052001/tap/localhost-control-center
```

**Or download** the DMG from the [latest release](https://github.com/HimanshuKumar17052001/localhost-control-center/releases/latest), open it and drag the app to Applications.

### First launch

Releases are not yet notarized by Apple, so macOS asks once before the app opens:

- **macOS 15 or later**: open the app and close the warning. Then go to **System Settings › Privacy & Security** and click **Open Anyway**.
- **macOS 13 or 14**: Control-click the app in Applications, choose **Open**, then **Open** again.

Every release is built on GitHub from its tag, with a build attestation you can check:

```sh
gh attestation verify LocalhostControlCenter-0.9.0.dmg --repo HimanshuKumar17052001/localhost-control-center
```

Or [build it yourself](#build-from-source).

**Windows?** A [preview for Windows 10 and 11](windows/README.md) has the bar, ports, containers and the run box.

## Get started

The app lives in the notch and has no Dock icon. Point at the notch to open the panel. Its settings are under the network icon in the menu bar.

The first time it opens, the panel shows these steps with a button each. Steps that change a file show the change first, and the menu has them too:

1. **Start with your Mac**: choose **Launch at Login**.
2. **Command toasts**: choose **Set Up zsh Hook…**. The app shows the one line it adds to `~/.zshrc`, and saves a copy of the file first.
3. **Coding agents**: under **Connect Agents**, connect the ones you use. In Codex, type `/hooks` once to trust them.

Docker, kubectl and AWS are found on their own. **Control-Option-Command-L** opens the panel from any app; Tab moves through the rows.

## Updates

The app updates itself. When a new version is out, it downloads it, compares it with its published checksum, and restarts in a moment when you're not using it. No click, no terminal, no password. Your lists stay as they were, and if a new version doesn't start, the old one comes back.

Rather decide yourself? Turn off **Install Updates Automatically** in the menu, and a toast with an **Update** button tells you instead. **Check for Updates Automatically** turns off the check as well.

Coming from 0.6.1 or older? Those versions still need your click one last time.

## Privacy and safety

- **Stays on your Mac.** The app only contacts GitHub: to ask for the newest version, and to download it. Nothing about you or your Mac is sent.
- **Nothing is stopped or removed without a click.** Before stopping a process, the app checks that it's still the same one. A worktree is never removed while work in it could be lost, and its folder goes to the Trash.
- **Agents ask you first.** A prompt is never allowed without your click on **Allow**. If you don't answer within 60 seconds, the agent asks in its terminal as usual.
- **Secrets stay hidden.** Tokens and passwords in commands are shown as `•••`.
- **No special permissions.** No Accessibility, Screen Recording or admin rights. Only when you jump to an agent in Terminal or iTerm2 does macOS ask once whether the app may select its tab.

## Uninstall

1. In the menu: **Remove zsh Hook from ~/.zshrc…**, and **Disconnect** each agent under **Connect Agents**.
2. `brew uninstall --zap --cask localhost-control-center` removes the app, its settings and its files.

   Without Homebrew, drag the app to the Trash and delete `~/Library/Application Support/LocalhostControlCenter` and `~/Library/Caches/dev.localhostcontrolcenter.app`.

## Learn more

- [User guide](docs/guide.md): every feature, setting and limit.
- [Architecture](docs/architecture.md): how it works inside.
- [Changelog](CHANGELOG.md): what changed in each release.

## Build from source

Needs Xcode or the Command Line Tools, with Swift 5.10 or later.

```sh
git clone https://github.com/HimanshuKumar17052001/localhost-control-center.git
cd localhost-control-center
./scripts/build-app.sh --install   # builds, installs to ~/Applications and opens it
swift test                         # runs the tests
```

Quit any other copy first: only one copy can receive the zsh hook's events.

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and follow the [Code of Conduct](CODE_OF_CONDUCT.md). Issues labeled [good first issue](https://github.com/HimanshuKumar17052001/localhost-control-center/labels/good%20first%20issue) are small and say where to look; the [development plan](docs/development-plan.md) says what comes next. Please report security problems privately, as [SECURITY.md](SECURITY.md) describes.

## License

[MIT](LICENSE). Copyright © 2026 Himanshu Kumar.
