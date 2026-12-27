# Changelog of the Windows app

The Mac app has [its own](../CHANGELOG.md), with its own versions.

## [0.3.0] - 2026-12-27

What the Mac app does, on Windows too.

- **Bookmarks run in the app:** Run starts a bookmark in the run box, in its folder, where it goes on when the panel closes, so a dev server or a port-forward keeps running. No terminal window opens. While it runs, the bookmark has a green dot, **Show output** and **Stop**, and it doesn't start a second copy. A program that needs a real terminal (`ssh`, `vim`, `k9s`) opens a new terminal window instead, and so does **Run in a new terminal window** on any bookmark. A command that may change a cluster stays copy-only, also when the shell finds one behind an alias.
- **Run in Terminal** in the run box, for a command it can't run, runs it in a new terminal window, in its folder. A terminal window the app opens checks the command as the run box does: one that may change a cluster, also behind an alias, doesn't run, kubectl and the like are checked for as long as it runs, and several lines stop at the first that fails.
- **Commands from your PowerShell windows:** one that ran 10 seconds or more, or failed after 2 seconds or more, shows a toast and is listed in Commands, with **Run again** in a new terminal window, **Copy** and **Bookmark**. **Set Up** shows the line and the profiles it goes in (`$PROFILE`, at the end), and adds it only after your click, with a copy of each profile first, and only where PowerShell runs scripts. **Remove** takes it out.
- **Port taken:** a command that failed because another program held its port says which program, and for how long it has run.
- **Ports:** a program with several ports is one row that opens. `kubectl port-forward` and `ssh -L` get their own rows; one that ends by itself says so in a toast and stays, with **Restart** in a new terminal window in its old folder. Name a port with its tag. **Recently freed** says who held a port lately.
- **Containers** show their Compose project and service, CPU and memory while the panel is open, and details behind (i). A toast says when a running container stops, turns unhealthy or keeps restarting, and why, in Docker's words. Nothing for `docker compose down`, a restart, or what you did from the app; repeats wait 5 minutes, then 15, then an hour; a click on the toast, or the bell on the row, mutes the container until it has been healthy for 10 minutes. A click on a container opens Docker Desktop, or Podman Desktop.
- **Worktrees:** make one from the **+**, with your `.env` files copied over, lock one, or remove one to the Recycle Bin. The app refuses while something could be lost: changes, commits on no branch, a merge under way, a program running there. **Clean Up** handles folders deleted by hand. A branch squashed into main shows as merged, and a worktree opens in VS Code or Cursor.
- **Context:** **Switch** changes the kubectl context with `kubectl config use-context`. A toast says when AWS credentials run out in 5 minutes, and when they have. Context follows your newest PowerShell once the hook is set up.
- **Agents:** **Show** brings the terminal or editor an agent runs in to the front.
- **Disk almost full:** under 10% free on the system drive, one toast, the percent on the bar, and a Disk section with the biggest developer folders, each with **Show in Explorer**. Nothing is deleted. **Hide for today**, and **Warn When Disk Is Almost Full** in the menu.
- **A welcome** for a new install, with its setup steps. Someone who had the app before doesn't see it.
- **Ctrl+Alt+Shift+L** opens the panel from any program, with the keyboard in it; Esc gives it back. The menu turns it off.
- **`--diagnose`** prints what the app sees, for a bug report: `LocalhostControlCenter.exe --diagnose | more`.

## [0.2.0] - 2026-12-21

- **Toasts** below the bar when a command in the run box took 10 seconds or more, or failed after 2 seconds or more, while the panel was closed. A click opens the panel at its output.
- **Context:** the current kubectl context and namespace, which you can mark as production (red), and your AWS profile with how long its credentials last. Read from their files only.
- **Worktrees** of the repositories the run box was in, with their changes and whether they're merged.
- **Coding agents:** Claude Code, Codex and Gemini CLI while they run, with their folder.

## [0.1.0] - 2026-12-17

The first preview: the Mac app's bar, for Windows 10 and 11.

- **A black bar at the top center** with the running containers and your listening ports. Point at it to open the panel, or drag it to any edge of any screen. Over a maximized window only a thin strip stays, and in full screen it hides.
- **Ports:** every listening port and its program. Stop one of yours in two clicks. No administrator rights needed.
- **Containers:** start, stop and restart, with Docker Desktop, Docker Engine or Podman.
- **Run box:** PowerShell commands right there, several at once or several lines in order, in any folder, with their output. Commands that may change a Kubernetes cluster are refused, as on the Mac.
- **Bookmarks:** save a command with its folder in one click.
- **Updates install themselves** when you aren't using the app. If a new version doesn't start, the one you have goes on.
