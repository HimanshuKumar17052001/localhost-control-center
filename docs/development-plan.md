# Development plan

Where Localhost Control Center stands, what comes next, and where help is welcome. What shipped in each release is in the [changelog](../CHANGELOG.md).

Every change keeps the same rules: nothing destructive runs without a deliberate click, nothing on a cluster changes without the production check, the user's shell and agent configs change only after they saw the change and clicked, and nothing about the user leaves their computer.

## Where it stands

**Mac, 0.7.1.** Ports, containers, coding agents (with approvals from the notch), git worktrees, commands and their toasts, bookmarks, a run box, kubectl and AWS context, and a disk warning. The widget sits in the notch or at any edge of any screen; on a screen without a notch the app draws one. The app updates itself when nobody is using it.

**Windows, preview 0.1.0.** The bar, ports, containers and the run box, at any edge of any screen. It updates itself too.

## Next

### Mac

- [ ] **A welcome on first launch.** The panel opens once with the setup steps: Set Up zsh Hook, Launch at Login and, for each coding agent found, Connect. Each step shows its change before it makes it, and nothing changes without a click. Skipping is always possible; the menu has the same steps.
- [ ] **Commands that outlived the app.** When the app was force-quit or crashed, commands started from its run box keep running with no row to stop them. They show up in **Left running**, with Stop and Keep.
- [ ] **Agents started before the app.** A coding agent that was already running when the app started, or whose hooks never reported, shows up by watching processes.
- [ ] **To the exact pane.** A click on an agent's toast goes to its tmux pane or WezTerm pane, not only to the terminal app.

### Windows

- [ ] kubectl and AWS context, read from their files.
- [ ] Git worktrees of the repositories the run box used.
- [ ] Toasts for long and failed run-box commands.
- [ ] Coding agents, status only, by watching processes.
- [ ] Tests with several screens and with scaling above 100%.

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
