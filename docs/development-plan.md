# Development plan

Where Localhost Control Center stands, what comes next, and where help is welcome. What shipped in each release is in the [changelog](../CHANGELOG.md).

Every change keeps the same rules: nothing destructive runs without a deliberate click, nothing on a cluster changes without the production check, the user's shell and agent configs change only after they saw the change and clicked, and nothing about the user leaves their computer.

## Where it stands

**Mac, 0.9.0.** Ports, containers, coding agents (with approvals from the notch), git worktrees, commands and their toasts, bookmarks that run in the app, a run box, kubectl and AWS context, and a disk warning. The widget sits in the notch or at any edge of any screen; on a screen without a notch the app draws one. The app updates itself when nobody is using it. A new install opens with a short welcome.

**Windows, preview 0.3.0.** What the Mac does, but approving an agent's requests: the bar at any edge of any screen, ports with tunnels and names, containers with alerts, the run box and bookmarks that run in it, commands from PowerShell with toasts, kubectl and AWS context with Switch, worktrees to make and remove, coding agents (status only), a disk warning and a welcome. It updates itself too.

## Next

### Mac

Done in 0.9.0:

- [x] **Bookmarks run in the app:** Run starts a bookmark in the run box, where it goes on in the background, with Stop on the bookmark. Only a program that needs a real terminal opens one.

Done in 0.8.0:

- [x] **A welcome on first launch** with the setup steps, each with its own button.
- [x] **Commands that outlived the app** (a force quit, a crash) come back at the top of the panel with Stop and Keep.
- [x] **Agents started before the app**, or without hooks, are found by watching processes.
- [x] **To the exact pane:** an agent's toast goes to its tmux or WezTerm pane.

Next:

- [ ] **Ghostty and kitty:** go to the agent's own tab or window, as in Terminal and iTerm2.

### Windows

Done in preview 0.3.0:

- [x] Bookmarks that run in the app, with Stop on the bookmark, as on the Mac.
- [x] Commands from PowerShell windows, with toasts, through a line in the profile that the app adds after a click.
- [x] Creating, removing (to the Recycle Bin), locking and cleaning up worktrees; squash merges count as merged.
- [x] Containers with Compose, CPU and memory, details and alerts.
- [x] Ports grouped by program, tunnels with Restart, named ports, recently freed, port taken.
- [x] Switch for the kubectl context, AWS expiry toasts, Show for agents, the disk warning, a welcome, Ctrl+Alt+Shift+L and `--diagnose`.

Done in preview 0.2.0:

- [x] kubectl and AWS context, read from their files.
- [x] Git worktrees of the repositories the run box used.
- [x] Toasts for long and failed run-box commands.
- [x] Coding agents, status only, by watching processes.

Next:

- [ ] Tests with several screens and with scaling above 100%.
- [ ] Approving an agent's request from the bar, and its state, through hooks as on the Mac.
- [ ] The production check in PowerShell.

## Later

- **Type from the notch:** send a line to an agent's session in iTerm2, Ghostty or tmux, after a click on Send.
- **Which project is this?** A project name on rows that all say "node" or "python", from the folder, a name the user gave, or Compose.
- **Background cost:** measure idle wakeups and CPU with Docker off, with Docker on, and with a large Compose project, and keep them small.

## Decisions

- **Signing.** The apps are not signed by Apple or Microsoft, which needs paid developer accounts. Until then the first start asks once (see the README's [First launch](../README.md#first-launch)), and every release carries a GitHub build attestation that anyone can check.
- **Out of scope:** managing images and volumes (Docker Desktop and OrbStack do that well), and anything that changes a cluster from the app.

## Help wanted

- Issues labeled [good first issue](https://github.com/HimanshuKumar17052001/localhost-control-center/labels/good%20first%20issue) are small and come with the files to look at and how to test.
- Issues labeled [help wanted](https://github.com/HimanshuKumar17052001/localhost-control-center/labels/help%20wanted) are larger.
- Ideas from your own day are welcome too: open an issue that says what went wrong without you noticing, and how the app could say it in one line.

Start with [CONTRIBUTING.md](../CONTRIBUTING.md). Parser and rule changes come with tests in `Tests/LCCCoreTests` (or `windows/tests/Core.Tests`); a change on screen comes with a screenshot in the pull request.
