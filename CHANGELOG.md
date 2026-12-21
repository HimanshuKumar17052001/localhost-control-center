# Changelog

Notable changes to Localhost Control Center. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.9.0] - 2026-12-21

Bookmarks run in the app.

### Changed

- **Run on a bookmark runs it in the app's run box**, in its folder, instead of opening a new terminal window. It goes on in the background when you close the panel, so a dev server or a port-forward keeps running, and a toast says when it ends. Quitting the app stops it, and the app waits with its update while it runs. A bookmark that needs a real terminal (`ssh`, `vim`, `k9s`, `sudo`, or a folder macOS guards) still opens one, and **Run in a New Terminal Window** in the row's menu does that for any bookmark, such as one that must keep running after the app quits.
- **A bookmark the shell finds changing a cluster** through an alias (`k delete …`) becomes copy only, as one saved from a flagged command row.

### Added

- **A running bookmark shows it**: a green dot and *Running*, with **Show output** and **Stop**. Neither **Run** nor **Run in a New Terminal Window** is offered while it runs, so a bookmark doesn't start a second copy of a server. One still running from before a force quit counts too.

## [0.8.0] - 2026-12-20

A welcome for new installs, and three things that went unseen before.

### Added

- **A welcome on first launch.** The panel opens once with the setup steps: report commands from your terminal, open at login, and connect each coding agent found on the Mac. Steps that change a file show the change first. **Done** or **Skip** closes it for good. If you used the app before, you won't see it.
- **Commands left running after a force quit or a crash** come back to the run box at the next start, with **Stop** and **Keep**. A toast says so. Before, they ran on with nothing in the app to stop them.
- **Coding agents without a hook show up.** An agent started before the app, or one that isn't connected, is found in the process list and shows as *Started*, with **Show** for its terminal. When it quits, it ends quietly.
- **To the agent's pane.** A click on an agent's toast goes to its tmux pane or WezTerm pane, and under tmux Terminal and iTerm2 come forward at the right tab.

## [0.7.1] - 2026-12-17

The widget sits properly at the top of screens without a notch.

### Fixed

- **On an external monitor**, the widget at the top center floated below the menu bar with a gap above it. It is now a small tab at the very top, in the menu bar, like the notch. If yours was there, it moves by itself.
- **The pill along the top or bottom edge** is a little wider, so its numbers have one size. The container count could be smaller than the number beside it.
- **A toast under the pointer** goes away again when you open the panel with the keyboard shortcut. It could stay until you pointed at it once more.
- **On a screen shorter than 660 points**, the notch is no longer cut off at the top, and the panel ends above the bottom edge.

### Changed

- **The notch that the app draws is half as wide** on Macs and monitors that have none, so it leaves the menu bar to the menus. It keeps its numbers while a toast shows.
- **Position** in the menu has **Top Center** for a screen without a notch.

## [0.7.0] - 2026-12-17

The app now updates itself: no click, no terminal.

### Added

- **Automatic updates.** A new version is downloaded, compared with its published checksum, and installed in a moment when you're not using the app. The app you're working in stays in front, and your commands, agents and the run box's folder carry over.
- **Install Updates Automatically** in the menu turns that off. A toast with **Update** then tells you, as before.

### Changed

- **A version that didn't start is not tried again by itself.** The one you had comes back, as before.

Updating to 0.7.0 itself still needs your click on **Update**, one last time.

## [0.6.1] - 2026-12-17

The usual text shortcuts work in the run box and every other text field.

### Fixed

- **Command-A, C, V, X and Z** now work in the run box, the folder search, and the fields for bookmarks, worktrees and port names. So do Shift-Command-Z, and Option-Shift-Command-V to paste without formatting.
- **Arrow keys with Shift, Option or Command** move and select in the text, also while suggestions are listed.
- **After a dialog closes**, the keyboard goes back to the app you were using. Before, typing went nowhere until you clicked.
- **A huge paste can't freeze the panel.** The run box takes up to 200 lines; with more on the clipboard, such as a whole log, it says so and keeps what you had typed.

## [0.6.0] - 2026-12-16

Updates install themselves without a terminal, the run box runs several commands at once, and you can drag the widget to any edge of the screen.

### Added

- **Move it anywhere.** Drag the notch to any edge of any screen: an outline shows where it will land, and it stays there. At an edge it's a small pill that grows into the same panel and toasts. Drop it near the notch to put it back, or use **Position** in the menu.
- **Several commands at once.** The run box is free again as soon as a command starts, so tests can run beside a server. Each command has its own row with its output, **Stop** and **Run again**.
- **Several commands in order.** Paste a block, or add lines with Option-Return. They run one after another and stop at the first that fails.
- **Go to any folder.** The run box starts at your home folder. Click the folder to look around, type `cd` with Tab to complete, or run `cd api && npm install` and it follows.
- **Bookmark what you ran.** Each command in the run box has a bookmark button that saves it with its folder.
- **Ports of other users.** Servers started with `sudo` are listed, with who runs them and the command that stops them. They were missing before.

### Changed

- **Update needs no terminal.** It downloads the new version in the app, compares it with the checksum in the Homebrew tap, restarts, and goes back to the version you had if the new one doesn't start. Updating to 0.6.0 itself still uses the old way, once.

### Fixed

- **Nothing hides a cluster change from the run box any more.** An apostrophe in a comment, a function, a variable or a script could keep the check from seeing a `kubectl delete`. Run in Terminal, Re-run and bookmarks now check with your shell's aliases, too.
- **Commands from the run box never outlive the app**, also when it is ended with `kill`.
- **Long output no longer slows the panel down** while a command runs.
- **Without a notch, the strip stays on the main display** (the one with the menu bar) instead of moving to another one when displays change.

## [0.5.1] - 2026-12-16

See and clean up your git worktrees from the notch, and run a command there without switching windows. (0.5.0 was tagged but never published: its build found no free machine. This is the same app.)

### Added

- **Worktrees.** A new section lists the git worktrees of the repositories you work in, with what's uncommitted, what's merged, and which ports and agents run in each.
  - **Open** one in your editor, terminal or Finder, or run a command in it.
  - **New worktree** from any branch, with its `.env` files copied over (or what `.worktreeinclude` names).
  - **Remove** one safely: the folder goes to the Trash and the branch stays. It's refused while there are uncommitted files, commits on no branch, an unfinished merge or rebase, or an agent or server running there. A branch that main already has, also after a squash merge, can be deleted with it.
  - **Clean Up** makes git forget worktrees whose folders are gone, and **Lock** keeps one from every cleanup.
- **Run a command from the notch.** The terminal button at the top of the panel opens a field: type, paste or pick a bookmark or recent command, choose a folder or worktree, and read the output there. Commands that may change a cluster are offered for copying only, and programs that need a real terminal open in one.

### Changed

- **The panel stays open while you type in it**, even when the pointer drifts off. A click elsewhere still closes it.

### Fixed

- **The links at the top always fit.** With Agents, Context and Disk all showing, they ran over the panel's edge and cut off the **⋯** button. When the names don't fit, the links now show as icons, with the names on hover.
- **The panel no longer jumps while the disk is scanned again.** A row came and went with every scan, and Docker's row went missing for a moment.

## [0.4.1] - 2026-12-15

Dialogs such as Check for Updates now always show above the panel instead of hiding beneath it, and Update finds a release that just came out.

### Fixed

- **Dialogs are never hidden under the panel.** Check for Updates (and every other dialog) could open beneath the open panel, which made the app seem stuck until the hidden dialog was answered. The panel now closes first and the dialog shows above the notch.
- **Update finds a release that just came out.** It now runs `brew update` before `brew upgrade`, which on its own refreshes Homebrew's taps only once a day.

## [0.4.0] - 2026-12-15

Collapse the sections you don't need, clear stale agents with one click, and a new app icon. The panel now stays open while its menu is.

### Added

- **Collapsible sections.** Click a section's header to collapse it to one line, and again to expand it; Option-click does every section. The app remembers what you collapsed, after a restart too, and every section starts expanded. A header link or a toast that opens a section expands it, and a collapsed Agents header turns its count amber while a prompt waits.
- **Refresh and Clear in the Agents header.** Refresh checks every agent's process now; Clear takes every session off the list except those with a prompt waiting (running agents come back with their next update).
- **An app icon:** "LCC" on a dark square with a green border, the notch with its status dot, and an outline pointer. It's drawn by `scripts/make-icon.swift`.

### Fixed

- **The panel stays open while its menu is open.** It used to close when the pointer moved onto the **⋯** menu, leaving the menu floating.
- **Old agent conversations no longer linger.** When a new conversation starts in the same agent process (`/clear`, `/resume`), the old one ends, so it doesn't stay *Finished* or *Waiting for you* for as long as the agent runs.

## [0.3.2] - 2026-12-15

Click an agent's toast to jump straight to its terminal tab or editor, and Open in Docker Desktop shows the Dashboard again.

### Added

- **Jump to an agent.** Click an agent's toast (*Claude Code finished*, *is waiting for you*, *failed*), or its **Show in iTerm** button, to bring the terminal or editor the agent runs in to the front. In Terminal and iTerm2 it opens the agent's own tab; macOS asks once whether the app may control that terminal. The panel's agent rows have **Show in …** too, and **In Terminal** on a prompt's card takes you there. Toasts with a button now stay 6 seconds.

### Fixed

- **Open in Docker Desktop** shows the Dashboard again when Docker Desktop is already running. It used to do nothing, because Docker.app itself runs in the background.

### Changed

- A short README: what the app does, how to install and open it, three steps to set it up, and new screenshots. The details moved to a [user guide](docs/guide.md) and an [architecture](docs/architecture.md) page.

## [0.3.1] - 2026-12-15

Answer an agent's prompt right in its toast, and a prompt leaves the notch the moment it's answered anywhere else. The panel is calmer and easier to read, and the Homebrew cask now updates itself.

### Added

- **Approve or deny an agent's prompt right in its toast.** Each prompt gets a toast saying what the agent wants and the command, with **Deny** and **Allow**. The buttons respond after the toast has been shown for a second. If the toast goes first, the prompt waits in the panel's Agents section.
- **Update hooks**, in the Agents section and the menu, for agents connected with 0.3.0.

### Changed

- **A calmer, easier-to-read panel**, after a review against [unslop](https://github.com/heydamir/unslop)'s checklist (by Damir Sokolovsky, CC BY 4.0):
  - **Bigger text:** row titles are 13 pt and details 11 pt (were 12 and 10.5), in rows 36 pt tall. Three sizes and two weights in place of seven sizes and bold numbers.
  - **Section headers** are quiet gray labels with their count, so the rows stand out.
  - **Header links** show section names only. A section that needs you shows its count in its status color (*Agents 2* in amber while a prompt waits). Bookmarks now has a link too: its icon when space is short.
  - **One status dot** everywhere: green done or running, amber waiting, red failed. Commands use it in place of colored check and cross icons, and the row still says *exit 1* in words.
  - **Buttons** are small rounded rectangles on a neutral fill, with color on the glyph only.
  - **Approval cards and toasts:** an amber dot in place of the yellow hand; **Allow** is the one light button; **Deny** and **In Terminal** stay quiet. The session's own row is hidden while its card shows, so a prompt is said once. Times show only from one minute up.
  - **Ports:** every title starts in one column, group rows included. The second line shows what a program was started with, not the path to it (the tooltip keeps the full command line).
  - **Commands** name the terminal as people know it: *Terminal*, *iTerm*, *VS Code*, not *Apple_Terminal*.
  - A success at the top of the panel is a quiet line; only problems get a tinted one.
- **Bookmarks:** no Add buttons. The section header has only **⋯** (New Bookmark…, Import…, Export…); the empty list has a **+**, and a list with bookmarks ends with one.
- The Homebrew cask updates itself. Every 30 minutes, the tap takes a new release once its download's build attestation and checksum verify, so `brew upgrade` and the app's Update get each release within half an hour. The Release workflow no longer needs a `HOMEBREW_TAP_TOKEN` secret.

### Fixed

- A prompt no longer stays in the notch after it was answered elsewhere. It leaves the toast and the panel at once when it's answered in the terminal (agents now report each tool that ran, through a `PostToolUse` hook), when Esc stops the turn, when the user sends a new message, when the turn ends, or when the agent's process goes away.
- With the panel open, an agent's prompt no longer shows twice (an alert line above its card).
- The app reads its hooks in an agent's config even when the file writes `/` as `\/`.
- An app whose name has a space is named in full in Ports (*Wispr Flow*, was *Wispr*).
- Tab onto a row below the visible part of the panel scrolls it into view again.

## [0.3.0] - 2026-12-15

Coding agents in the notch, with permission prompts you can answer from it. Also: container controls and details, command bookmarks, the zsh hook set up for you, and a notice when a new version is out.

### Added

- **Updates reach you on time.** The app checks GitHub for a newer release a minute after launch and every 6 hours. When one is out, it says so:
  - with a toast, once per version;
  - at the top of the menu (**Update to 0.x.y…**);
  - in the panel.

  **Update** runs `brew upgrade` in a Terminal window for a Homebrew install, or opens the release page. Nothing installs without that click. **Check for Updates…** checks now, and **Check for Updates Automatically** turns the regular check off. The check is the app's only network request: one HTTPS GET to `api.github.com`, with nothing about you in it.
- The Release workflow updates the Homebrew cask itself when the `HOMEBREW_TAP_TOKEN` secret is set, so `brew upgrade` sees a release right away.
- **Set Up zsh Hook…** in the menu bar item, and **Add to ~/.zshrc…** in the Commands section, add the hook's line to `~/.zshrc` for you. Nobody has to paste the line any more, which went wrong when a chat app turned its quotes curly or a changed clipboard pasted something else. The app shows the line first, and changes nothing until you click **Add Line**. It saves a copy of the file first, never adds the line twice, and keeps a symlinked `~/.zshrc` a link. **Remove zsh Hook from ~/.zshrc…** takes it out again.
- The app leaves `~/.zshrc` alone, and says why, when the file:
  - has a line that adds text to `~/.zshrc` itself each time a terminal starts, which can repeat without end;
  - is larger than 1 MB, or is not text;
  - is read from elsewhere, because `~/.zshenv` sets `ZDOTDIR`.

  A hook line in another form, such as one pasted with curly quotes, is shown and offered for replacement.
- Containers can be stopped from their own row, next to **Restart**, not only from a port row.
- An **(i)** button opens a container's details under its row, as `docker stats` and `docker inspect` would show them:
  - state with health and uptime, or why and when it stopped;
  - image and command;
  - CPU, memory, network and disk I/O, and processes;
  - ports, restarts with the restart policy, when it was created, and its ID.

  The details refresh every 5 seconds while open.
- A click on a container row opens the app that runs Docker: Docker Desktop, OrbStack or Rancher Desktop.
- **Bookmarks**, a section below Commands for commands you run often, such as a port-forward or a dev server. **Bookmark** on a command row (a button on hover, and an action in the row's menu) opens a form with the command and its folder filled in; **Add** in the section header types one in. Each bookmark can be copied or run in a new terminal window in its folder, with the same launcher and rules as Re-run: a command that may change a cluster is Copy only, and a missing folder stops it with a message. Bookmarks can be edited, moved up or down, and deleted, and imported or exported as JSON from the section header's menu (import skips ones you already have). They are kept in `bookmarks.json` in the app's Application Support folder, readable by your user only; a file that cannot be read is kept aside as `bookmarks.json.corrupt-<date>`, never overwritten.
- **Agents** at the top of the panel: Claude Code, Codex, Kiro and Gemini CLI sessions with their state (working, waiting for you, needs approval, paused, finished, failed, interrupted, ended, ended abruptly), and a toast when one needs you.
- **Permission prompts answered in the notch** for Claude Code, Codex and Kiro: Allow, Deny, Allow for this session (where the agent offers it) and Answer in Terminal.
  - Nothing is allowed without a click on that card.
  - Allow and Deny respond only after the card has been shown for a second.
  - With no click within 60 seconds, the terminal asks as usual.
- **Connect Agents** in the menu adds the app's hooks to an agent's config, after showing the change and saving a copy. Disconnect removes only the app's entries.

### Changed

- `--diagnose` says whether `~/.zshrc` has the hook's line, a line in another form, or a problem.
- The setup line in the Commands section is shown in full.

### Fixed

- A failed container action showed its message twice, in Ports and in Containers. It now shows only where the action started.
- Row actions for VoiceOver and the keyboard menu are now plain accessibility actions. The hidden buttons they used were seen firing on their own when an animation finished.

## [0.2.2] - 2026-12-14

Every row action can now be reached from the keyboard through a menu on the row, with harmless actions first so a stray key never stops anything.

### Added

- Return or Space on a row focused with Tab opens its actions in a small menu below the row, by the names VoiceOver uses, so every action is reachable from the keyboard. Esc closes the menu, and the panel keeps the keyboard afterwards.

### Changed

- Row actions list harmless ones first and those that stop, kill, restart, re-run or switch something last: below a divider in the keyboard menu, and last in VoiceOver's Actions menu. In an open menu Tab and the down arrow highlight the first item, so a stray Tab then Return never stops anything. A row whose actions are all of that kind starts with **Copy details**, which copies the row's name.

### Fixed

- The README said that with Keyboard navigation on, Tab reaches a row's buttons. It does not; the row menu now gives the keyboard every action.

## [0.2.1] - 2026-12-14

Fixes a 0.2.0 regression in the production check for `kubectl` aliases such as `tsh kubectl`, and keeps the panel and its menu reachable when a full menu bar hides the app's icon behind the notch.

### Added

- Control-Option-Command-L opens and closes the panel from any app, with the keyboard in it. It needs no permission and can be turned off with `defaults write dev.localhostcontrolcenter.app panelHotKey -bool NO`.
- A **⋯** button at the top right of the panel opens the menu bar item's menu, which macOS can hide behind the notch when the menu bar is full.

### Fixed

- The production check missed `kubectl` commands in a shell where `kubectl` is an alias for another command, such as Teleport's `kubectl='tsh kubectl'`, a regression in 0.2.0. `tsh kubectl` now counts as kubectl, and the hook reads each line both with aliases expanded and as typed, so an alias never hides a change.
- Tab scrolls the panel to the row it focuses, so a row below the visible part ("2 more below") no longer takes focus unseen.
- A server stopped with Stop or Kill in the panel or a toast no longer shows up as a failed command (exit 143) with a red toast and alert bar. Its row says `you stopped it`, in gray like a command stopped with Ctrl-C.

### Changed

- The Commands section stops showing hook setup as soon as a configured shell reports, at its first prompt, instead of after the first long or failed command. Its empty row says when the hook reported this launch, or that it reported on an earlier launch and no shell has since. The menu's Shell events line says the same.

## [0.2.0] - 2026-12-14

Buttons that act on your Mac and your clusters check what they act on, and every row action is reachable without a pointer.

### Added

- Keyboard access to rows (macOS 14 and later): after Tab, the focused row shows its actions as on hover, Command-C copies a focused command, and with Keyboard navigation on Tab reaches the row's buttons. The pointer works as before.
- VoiceOver can reach every row action without hovering: each row is one element with named actions (Copy, Re-run, Kill, Force kill, Stop container, Mute, Restart, Mark as production). A row never acts when it is only selected, and Force kill and Re-run appear only when their buttons would.

### Changed

- The production check asks before every `kubectl`, `oc` and `helm` command except reads, instead of a fixed list of verbs. It now also catches `create`, `replace`, `edit`, `set`, `cordon`, `taint`, `exec`, `rollout undo`, plugins, and `helm install`, `rollback`, `delete` and `test`. It checks each command of the line (after `&&`, `;`, `|`, behind aliases, `sudo`, `env`, `xargs` and `watch`, inside `if` and `while`) against that command's own context, including a `KUBECONFIG=…` prefix.
- Command history uses the same rule to offer Copy instead of Re-run, anywhere in a list or pipeline, so you can check the active context in your terminal first. The hook marks commands it found through an alias, which the app cannot see.

### Fixed

- The production check reads the context from a file named with `--kubeconfig` when the command line does not set `--context`.
- Re-run and Restart launcher files that Terminal never started are removed after an hour, or at the next app launch.
- Re-run and tunnel Restart stop with a message if the recorded folder was moved, deleted, or can no longer be entered.
- After Docker stops a container from a port-conflict toast, the app checks the host port before suggesting a retry. The toast names a remaining listener or reports a failed scan.
- Stop and Force Kill verify the selected listener’s port, owner, process start time and eligibility before signaling it. Force Kill becomes available only after that listener stays on the port following Stop. When a scan fails, the panel labels the last known rows.

## [0.1.0] - 2026-12-13

The first public release.

### Added

- **Ports**: every listening TCP port with the program that owns it, a `LAN` badge for ports open to the network, and Kill, then Force kill if the process ignores it. Ports of one program share a row, macOS services are grouped behind a lock, and a container's published port offers Stop container instead of Kill.
- **Port taken**: when a command fails because its port is held, a toast names the holder and offers one button to stop it, after checking that the same process still holds the port. AirPlay Receiver on port 5000 links to System Settings instead.
- **Containers**: Docker Desktop, OrbStack, Colima and Rancher Desktop containers with status, CPU, memory, ports, and Restart or Start. A toast says why a container stopped: out of memory, a kill signal, a crash, or a restart loop.
- **Commands**: a zsh hook reports long and failed commands. A toast shows the result, and the panel lists the last 25 commands with Re-run and Copy. Secrets in command lines are hidden.
- **Context**: the kubectl context and namespace with a Switch menu, production marks, and the AWS profile's account, region and time left on temporary credentials.
- **Production check**: optional y/N question in the terminal before `kubectl` or `helm` commands that change a cluster marked production.
- **Tunnels**: `kubectl port-forward` and `ssh -L` rows, with a toast and Restart when one dies.
- **Left running**: dev servers still running after their terminal closed, grouped with Stop and Keep.
- **Disk almost full**: one warning under 10% free, and the largest developer folders (DerivedData, simulators, package caches, `node_modules`, Docker) with Reveal in Finder. Nothing is ever deleted.
- **Named ports** and **Recently freed**, to trace "address already in use" back to its last holder.
- Toast Details setting (hidden by default) that keeps folders, profiles and cluster names off a shared screen.
- Reduce Motion, Reduce Transparency and VoiceOver support.
- A universal (Apple silicon and Intel) DMG and zip on GitHub Releases, and a Homebrew cask: `brew install --cask HimanshuKumar17052001/tap/localhost-control-center`.

[Unreleased]: https://github.com/HimanshuKumar17052001/localhost-control-center/compare/v0.9.0...HEAD
[0.9.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.9.0
[0.8.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.8.0
[0.7.1]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.7.1
[0.7.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.7.0
[0.6.1]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.6.1
[0.6.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.6.0
[0.5.1]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.5.1
[0.4.1]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.4.1
[0.4.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.4.0
[0.3.2]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.3.2
[0.3.1]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.3.1
[0.3.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.3.0
[0.2.2]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.2.2
[0.2.1]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.2.1
[0.2.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.2.0
[0.1.0]: https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.1.0
