# User guide

Everything Localhost Control Center does, and how to change it. For a quick start, see the [README](../README.md).

- [The notch, the panel and toasts](#the-notch-the-panel-and-toasts)
- [Ports](#ports)
- [Containers](#containers)
- [Coding agents](#coding-agents)
- [Worktrees](#worktrees)
- [Run a command](#run-a-command)
- [Commands and the zsh hook](#commands-and-the-zsh-hook)
- [Bookmarks](#bookmarks)
- [kubectl and AWS](#kubectl-and-aws)
- [Disk almost full](#disk-almost-full)
- [Updates](#updates)
- [Opening an app that is not notarized](#opening-an-app-that-is-not-notarized)
- [Settings](#settings)
- [Diagnostics](#diagnostics)

## The notch, the panel and toasts

**Collapsed**, the app is a slim black strip that curves out of the notch, with a wing on each side:

- **Left wing:** the kubectl dot (red for a production context), then containers as running of all (`2/3`). The box turns into a red triangle when a container needs attention.
- **Right wing:** the listening ports (`8`). It shows a key and the minutes left instead when temporary AWS credentials run out within 10 minutes, and the disk's percent free when the disk is almost full.

The counts are the last known ones, kept across launches, so the strip never shows a placeholder.

**Moving it.** The notch is where it starts. Drag it to the left, right, top or bottom edge of any screen:

- **While you drag**, an outline shows where it will land. Let go, and it slides to the nearest edge, as far along it as you like. Esc puts it back.
- **At an edge** it's a small pill with the same numbers. It grows into the panel and the toasts, always clear of the menu bar and the Dock.
- **On a screen without a notch**, such as an external monitor, drop it near the top center: it becomes a small tab at the very top, in the menu bar, with the same numbers.
- **With the panel open**, drag the strip above it, or the grabber at its top.
- **Back to the notch:** drop it near the notch, or choose **Position › Notch** in the menu. **Position** also has the edges, and **Top Center** on a screen without a notch, so it works without dragging.

The app remembers the place. When the display it was on is unplugged, it waits in the notch until that display is back.

**The panel** opens when the pointer reaches the notch, or on a click. It closes when the pointer moves away, on Esc, or on a click elsewhere. While one of its menus is open (the **⋯** menu, a row's menu), it stays open, even with the pointer on the menu outside it. It also stays while you're typing in it.

- All sections are stacked in one scroll view. The links at the top jump to them, and a link shows a count only when its section needs you (**Agents 2** in amber while a prompt waits). When there are too many sections for their names to fit, the links show as icons, with the name on hover.
- **Collapsing sections:** click a section's header to collapse it to one line, and click it again to expand it. Option-click collapses or expands every section. The app remembers which sections you collapsed, after a restart too; every section starts expanded. A link at the top, or a toast that opens the panel at a section, expands that section. A collapsed Agents header shows its count in amber while a prompt waits.
- A row shows its buttons only while the pointer is over it, so nothing destructive sits on every row at rest.
- A status dot says how something is doing: green running or done, amber waiting, red failed.
- On a Mac whose display has no notch, the app draws one, a small tab at the top center of the screen.

**Toasts** hang below the notch for things that just happened: a long or failed command, a container that stopped, an agent that needs you, a taken port.

- **How long:** 4 seconds, 6 with a button, 8 for a failure, 10 for a failure with a button. The timer stops while the pointer is on a toast.
- **Clicking:** a click opens the panel at the related section; on an agent's toast it takes you to the agent's terminal or editor instead (see [Coding agents](#coding-agents)). A toast's button has its own click, and the toast then shows the result in place.
- **Never in the way:** toasts stay below the menu bar and never take the keyboard.
- **Toast Details** in the menu is **Hide** by default: a toast then leaves out folders, AWS profiles and account IDs and cluster names, so a shared screen doesn't show them. **Show** adds them. The panel always shows everything.

**Keyboard** (macOS 14 and later):

- **Opening:** Control-Option-Command-L opens the panel from any app (or **Open Panel** in the menu).
- **Moving:** Tab moves through the section headers and the rows; the focused row shows its buttons, and the panel scrolls to it. Return or Space on a header collapses or expands its section.
- **Actions:** Return or Space opens the row's actions in a small menu. Harmless ones (Copy, Name this port) come first; Kill, Stop, Restart, Re-run, Run, Delete and Switch come last, below a divider.
- **Shortcuts:** Command-C copies the focused command, and Esc closes the panel.

Moving focus or opening a menu never runs anything. Set `panelHotKey` to `NO` to turn the shortcut off (see [Settings](#settings)).

**VoiceOver** reads each row as one element with its status, and lists the row's actions in the Actions menu (VO-Command-Space), harmless first. Nothing runs when a row is merely selected; each action has to be picked by name. Section headers are headings that say whether they're collapsed, with **Show only**, **Expand all sections** and **Collapse all sections** in their Actions menu.

**When the menu bar is full**, macOS may hide the app's menu bar icon behind the notch. The **⋯** button at the top right of the panel opens the same menu, and the keyboard shortcut still works.

**Reduce Motion** and **Reduce Transparency** in System Settings › Accessibility › Display are followed at once: a cross-fade instead of the opening motion, and an opaque panel.

## Ports

Every TCP port in the LISTEN state, with the program that owns it.

- **Titles:** a row is titled with the program's name (`claude`, not its version-named binary `2.1.341`; an app in full, such as **Wispr Flow**). Its second line is what the program was started with; the tooltip has the whole command line.
- **Grouping:** a program with two or more ports is one row (**claude · 11 ports**) that opens to list them. Ephemeral ports (32768 and up) and loopback-only ports sort last.
- **LAN badge:** the port is bound to all interfaces, so other devices on your network can reach it. Hover it for the addresses.
- **Kill and Force kill:** **Kill** sends SIGTERM, and **Force kill** (SIGKILL) appears if the process ignores it. Before sending a signal, the app checks the listener, its owner and its start time again.
- **Container ports:** when Docker's or OrbStack's forwarder holds a container's published port, the row shows the container and **Stop container** instead. Forwarders are never offered for killing.
- **Other users' servers**, such as nginx started with `sudo`, say who runs them (**Run by root**). The app has no admin rights, so instead of **Kill** they offer to copy the command that stops them (`sudo kill 812`).
- **System services** are grouped in one **System** row with a lock instead of an action. AirPlay Receiver (ports 5000 and 7000) gets **Open Settings**, where you can turn it off.

**Port taken.** When a command fails because another process holds its port, the toast says who: **Port 3000 is in use** / `next-server, running 2 days` / **Stop next-server**.

- **Stopping:** **Stop** sends SIGTERM after checking that the same process (same pid and start time) still holds the port. The toast then says **Port 3000 is free. Run your command again.** If the process is still running 3 seconds later, the Ports row offers **Force kill**.
- **Other holders:** a container's port gets **Stop db** (`docker stop`). AirPlay Receiver gets **Open System Settings**. A macOS service gets no button, and neither does another user's process: the toast says who runs it.
- **Finding the port:** the port comes from the command (`--port 3000`, `-p 3000`, `PORT=3000`, `docker run -p 8080:80`, `kubectl port-forward svc/api 8080:80`, Django's `runserver 8001`), from the `package.json` script that `npm run dev` runs, or from a dev server's usual port (Flask 5000, Rails 3000, Django and uvicorn 8000, Next.js 3000, Angular 4200, Spring Boot 8080).
- **No false alarms:**
  - Servers that move to the next free port on their own (Vite, Astro, Nuxt, Hugo, serve) never get this toast, except Vite with `strictPort`. Neither do clients such as `psql -p 5432`.
  - The holder must have been running before the command started, so a server the command started itself is never blamed.

**Tunnels.** `kubectl port-forward` and `ssh -L` processes get their own rows. When one dies without Ctrl-C, a toast says so and the row offers **Restart**, which runs the same command again in a new terminal window, in its old folder.

**Named ports.** Hover a port and click the tag to name it (`3000 → shop web`). The app also remembers who last held each port: **Recently freed** lists the last holder, its project folder and when, to trace "address already in use" after a crash.

**Left running.** Dev servers that kept running after their terminal closed (`nohup npm run dev &`, then the tab was closed) are grouped at the top of Ports as **Left running**.

- **Each row:** the project folder, what runs and for how long (`next dev, 2 days, terminal is gone`), and its ports.
- **Actions:** **Stop** sends SIGTERM, with **Force kill** 3 seconds later if needed. **Keep** hides the server until it restarts.
- **What counts:** only node, Python, Ruby, Bun, Deno, Java, PHP and `go run` servers with no terminal anywhere up to launchd.

## Containers

Docker Desktop, OrbStack, Colima or Rancher Desktop containers, each with:

- a status dot, compose project and service, image, CPU %, memory used of its limit, and published ports;
- **Stop** and **Restart** (or **Start**);
- an **(i)** button that opens the details below the row: state and health, image, command, CPU, memory, network and disk I/O, processes, ports, restarts and restart policy, created and ID. The details refresh every 5 seconds while open.

A click elsewhere on the row opens the app that runs the engine, with its window in front: the Docker Desktop Dashboard, OrbStack or Rancher Desktop (Colima has none).

**Alerts.** A toast appears when a running container exits, turns unhealthy or crash loops under a restart policy. It says why, from Docker's own answer:

- **Out of memory:** `Out of memory (reported by Docker)`, only when Docker set its OOM flag.
- **Exit codes in words:** `137: stopped by a kill signal`, `143: asked to stop`, `139: crashed`.
- **Restart loops:** `api restarted 4 times`.

The rules:

- **Down:** a container that stops raises an alert one poll later, and only if it still exists and is still down, so `docker compose down` and `docker restart` raise nothing.
- **Sounds:** exit codes 0 and 143 are information (Glass); others are errors (Basso).
- **Repeats** for the same container back off: 5 minutes, then 15, then every hour. The count resets after 10 healthy minutes.
- **Acknowledging:** click the toast, or the bell on the row, to stop alerts for that container until it has been healthy for 10 minutes.
- **Your own actions:** containers you stop, start or restart from the app raise nothing for 15 seconds.

**Which engine.** The app talks to the Docker Engine API over its Unix socket and uses the first of these that answers:

1. the `dockerSocketPath` setting;
2. `DOCKER_HOST`, if it is a `unix://` URL;
3. `~/.orbstack/run/docker.sock` (OrbStack);
4. `~/.docker/run/docker.sock` (Docker Desktop);
5. `~/.colima/default/docker.sock` (Colima);
6. `~/.rd/docker.sock` (Rancher Desktop);
7. `/var/run/docker.sock`.

A leftover socket file from a stopped runtime is skipped. If none answers, the section says so and lists the paths it tried.

## Coding agents

Sessions of the agents you connect, at the top of the panel, each with its project and state: working, waiting for you, needs approval, paused (Ctrl-Z), finished, failed (with the reason), interrupted, ended, or ended abruptly (a crash, `kill -9` or a closed terminal). A toast says when a session needs you, fails or ends abruptly, and when a turn of 30 seconds or more finishes.

**Refresh and Clear.** Hover over the Agents section, and its header shows two buttons:

- **Refresh** (↻) checks every agent's process now, instead of within 3 seconds: a session whose process is gone ends.
- **Clear** (⊗) takes every session off the list, except those with a prompt waiting. An agent that is still running comes back with its next update. Use it for sessions you no longer care about.

**Agents without a hook.** Claude Code, Codex, Kiro, Gemini CLI and Cursor's agent running in a terminal show up even when no hook told the app about them: started before the app, or not connected yet. The app looks through your processes every 15 seconds, by the program's name, or for an npm install by the package node runs. Such a session shows as *Started*, with its folder and **Show** for its terminal; with its hooks not connected, it says where to connect them. Once its hooks report, they take that row over. When it quits, it ends quietly, since nothing told the app how it ended. **Clear** takes it off the list until its hooks report.

A session also ends on its own when a new conversation starts in the same agent process (`/clear`, `/resume`, a new chat), so an old conversation doesn't linger as *Finished* or *Waiting for you*. Ended sessions leave the list after 10 minutes.

**Going to the agent.** Click an agent's toast, or its **Show in iTerm** button (named after the app), and the terminal or editor the agent runs in comes to the front. The panel's agent rows offer the same on hover, and **In Terminal** on a prompt's card takes you there too.

- **Which app:** the first app above the agent's process (iTerm2, Terminal, VS Code, Cursor, Ghostty, Warp and others). Under tmux or screen, it's the terminal named by the agent's environment.
- **The agent's own pane:** under tmux, the app selects the agent's window and pane with tmux itself, and Terminal or iTerm2 comes forward at the tab that shows that tmux session. In WezTerm it selects the agent's pane with `wezterm cli`. Only your own tmux server is asked, only to select, and only when the agent runs in that pane; WezTerm is never started for it.
- **The agent's own tab:** in Terminal and iTerm2, the app also selects the tab the agent runs in. The first time, macOS asks whether Localhost Control Center may control that terminal. If you don't allow it, the terminal still comes to the front, at whatever tab it last showed. You can change this later in **System Settings > Privacy & Security > Automation**. Because releases aren't notarized, macOS may ask again after an update.
- **Only selects:** the app selects the tab and never types or runs anything there.
- **When it can't:** if the app has quit, or the agent ended abruptly, a click on its toast opens the panel at Agents as before.

**Connecting.** Under **Connect Agents** in the menu, each agent found on this Mac has **Connect** or **Disconnect**. The app shows exactly what changes before anything does:

| Agent | What changes | Prompts in the notch |
| --- | --- | --- |
| Claude Code | hooks merged into `~/.claude/settings.json` | yes |
| Codex | hooks merged into `~/.codex/hooks.json`; type `/hooks` in Codex once to trust them | yes |
| Kiro | its own file, `~/.kiro/hooks/localhost-control-center.json` | yes |
| Gemini CLI | hooks merged into `~/.gemini/settings.json` | no, status only |

- **Backups:** before a change, the file is saved as `<file>.lcc-backup-<date>`, readable only by you.
- **Careful edits:** the app's entries are never added twice, and a file that isn't valid JSON is never touched.
- **Disconnecting** takes out only the app's entries.
- **How the hooks talk to the app:** each one runs the app's helper, `lcc-agent.zsh`, which talks to the app over a socket only your user can open. Along with the hook's event, it sends the agent's process IDs and the name of the app the agent runs in (`__CFBundleIdentifier`, `TERM_PROGRAM`), nothing else from the environment. When the app isn't running, the helper exits at once and the agent goes on as usual.
- **Agents connected with 0.3.0** lack the hook that clears a prompt answered in the terminal. The panel and the menu then offer **Update hooks**.

**Permission prompts.**

- **In the toast:** each prompt gets one, saying what the agent wants (*Claude Code wants to run a command*) and the command, with **Deny** and **Allow**.
- **In the panel:** if the toast goes first, the prompt waits as a card in Agents, with **Allow**, **Deny**, **Allow for this session** (when the agent offers it) and **In Terminal**.
- **Answered anywhere:** a prompt leaves the notch the moment it's settled: in the notch, in the terminal, with Esc, by a new message, or when the agent's process ends.

Safety rules:

- **Your click only.** Nothing is allowed without your click on **Allow**.
- **A second to arm.** **Allow** and **Deny** respond only after the prompt has been shown for a second, so a click meant for something else can't land on them.
- **The terminal as fallback.** With no click within 60 seconds (`LCC_AGENT_WAIT`), the agent asks in its terminal as usual. **In Terminal** hands it over at once.

## Worktrees

Git worktrees let you, and your agents, work on several branches at once, each in its own folder. This section lists them and says what's going on in each.

It shows up once a repository has more than one worktree. Repositories are found from the folders your agents, servers and commands run in, and are remembered after that.

**A row** shows the branch (or the folder's name when no branch is checked out), and the repository when there's more than one. Below it: uncommitted files, commits to push or pull, or **Merged into main**. On the right: the ports and agents running there, or how long ago the worktree was last used. The ones in use come first, then the last used.

**On hover:**

- **Open** it in your editor or terminal. The button uses the app you chose last; the **⋯** menu has the others, and Finder.
- **Remove** it (the trash).
- The **⋯** menu also shows the agent running there, opens its server in the browser, runs a command in the folder, copies the path or branch, starts a new worktree from that branch, and locks the worktree.

**A new worktree:** the **+** in the section's header, or **New Worktree** in the menu bar icon's menu (the way to a repository's first one). Type a branch and press Return:

- **The branch** is made from the one shown at the top right, which you can change. A branch that already exists, here or on the remote, is checked out as it is.
- **The folder** is suggested beside your other worktrees (`shop-feat-login`). You can type another.
- **`.env` files** are copied over if you leave the box ticked: git ignores them, so a new worktree would start without them. To choose the files yourself, list them in a `.worktreeinclude` file in the repository, with the same patterns as `.gitignore`. Claude Code and Conductor read the same file.

**Removing one** asks first, then moves the folder to the **Trash** and leaves the branch. The app refuses while something could be lost:

- uncommitted or new files;
- commits that are on no branch;
- a merge, rebase, cherry-pick or bisect that isn't finished;
- an agent, a server or any other program running there (an open terminal is only mentioned);
- a lock, or submodules.

The dialog names the files git ignores that go with the folder, such as `.env.local`. (`git worktree remove` deletes those for good without a word.) When main already has everything the branch did, also after a squash merge on GitHub, the dialog offers to delete the branch too. That box is never ticked for you, and the app then shows the branch's last commit, so you can make it again.

**Folders that are gone:** when a worktree's folder was deleted by hand, git still lists it. Those are counted in one row with **Clean Up**, which makes git forget them. No file and no branch is deleted, and one whose commits are on no branch stays listed.

**Lock** keeps a worktree from every cleanup, the app's and git's own, until you unlock it.

**Good to know:**

- The app reads a status only while the panel is open, for the rows it shows, and never takes git's lock, so it can't get in the way of a commit.
- It looks at what's on your Mac and never fetches. **Merged** means merged as of your last `git fetch` or `pull`.
- Worktrees in Desktop, Documents, Downloads, iCloud Drive or on other disks are left out, since reading them would raise a permission prompt.

## Run a command

The terminal button at the top left of the panel (or **Run Command…** in the menu) opens a field for commands: run the tests, pull, look at a log, without switching windows.

- **The command:** type it, paste it, or pick one from the list below the field: your bookmarks and the commands that ran lately. Picking one only fills the field. Return or **Run** runs it.
- **Several at once:** the field is free again as soon as a command starts, so start the server, then run the tests beside it. Each command has its own row with its time or result; click a row for its output. Up to 8 run at a time.
- **Several in order:** paste a block from a guide, or press Option-Return (or Shift-Return on macOS 14 and later) for a new line. The lines run one after another in one shell, and the first that fails ends the run. Comments and the `$` in front of copied commands are left out. The field takes up to 200 lines; save a longer script as a file and run that.
- **Each row** has **Stop** (the command and everything it started) while it runs, and **Run again** and **Remove** after. **Copy Output** and **Run in Terminal** are below the output.
- **The bookmark** on a row saves the command with its folder in [Bookmarks](#bookmarks), in one click. Click it again to see it there. **Run** on a bookmark runs it here too.
- **Closing the panel** doesn't stop anything: a toast tells you when a command is done, and a green dot on the terminal button says that something runs. Quitting the app does stop them. While one runs, the app waits with its update until it ends.
- **After a force quit or a crash**, commands that were running keep running, and the app finds them when it starts again. A toast says so, an amber dot is on the terminal button, and the run box lists them with **Stop** (the command and everything it started) and **Keep** (leave it running, off the list). Their output is gone. The app finds them by their shell's process number and start time, so it never stops anything else; a command that had put itself in the background with `&` and whose shell has ended isn't found.

**The folder** is shown below the field. It starts at your home folder and stays where you leave it until the app restarts.

- **Click it** to look around: up, into the folders inside, or straight to a recent folder or a worktree. Type to filter, or type a path.
- **Or type `cd`**, as in a terminal. Folders are listed as you type, and Tab completes the first.
- **It follows your commands:** after `cd api && npm install`, the next command runs in `api`.

Commands run in zsh with your `~/.zshrc`, so your aliases work, and are listed in Commands like any other. The last 400 lines of output are kept, in memory only.

**What it won't run:**

- **Commands that may change a Kubernetes cluster** (`kubectl delete`, `helm upgrade`, also behind an alias or in the middle of a block) are offered for copying only, so you can check the context in your terminal first. When a function, a script or `make deploy` turns out to call one, that call is refused and the command fails there. In a terminal window opened by the app, scripts may change a cluster as usual.
- **Programs that need a real terminal** (`vim`, `top`, `ssh`, `sudo`, an agent) get **Run in Terminal** instead. A command that asks a question here gets no answer, so it usually fails right away.
- **Folders macOS guards** (Desktop, Documents, Downloads and others) also get **Run in Terminal**, and their contents aren't listed. If a command itself reads one of those folders, macOS asks for access on behalf of Localhost Control Center.

## Commands and the zsh hook

A zsh hook reports commands that ran longer than 10 seconds, and failures (non-zero exit) that ran longer than 2 seconds.

- **The toast** shows the command, its duration (or `exit 1` in red) and its folder.
- **The list** keeps the last 25, with **Re-run** in a new terminal window, **Copy** and **Bookmark**.
- **Cluster commands** (`kubectl`, `oc` or `helm`) that may change a cluster offer **Copy** only, so you can check the target first.
- **Ctrl-C** (exit 130) is listed as interrupted, without a toast.

**Setting up the hook.** Choose **Set Up zsh Hook…** in the menu, or **Add to ~/.zshrc…** in the Commands section. The app shows the line, and only after you click **Add Line** does it save a copy of `~/.zshrc` (as `~/.zshrc.lcc-backup-<date>`) and add the line at the end.

- **Safe edits:** it never adds the line twice, and keeps a symlinked `~/.zshrc` a link. **Remove zsh Hook from ~/.zshrc…** takes the line out again.
- **When it refuses:** it leaves `~/.zshrc` alone, and says why, when:
  - the file adds text to itself when a terminal starts;
  - it is over 1 MB or not text;
  - `~/.zshenv` sets `ZDOTDIR`.
- **A mangled line:** a hook line in another form, such as one pasted with curly quotes, is offered for replacement.

Or add the line yourself. Paste it into an editor, not through a chat app, which may turn its quotes curly:

```sh
[[ -r "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh" ]] && source "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh"
```

Open a new terminal and run `sleep 11`: a toast appears when it finishes.

**Hook settings**, as variables in `~/.zshrc` after the line:

| Variable | Default | Meaning |
| --- | --- | --- |
| `LCC_MIN_SECONDS` | `10` | Report commands that ran at least this long. |
| `LCC_MIN_FAIL_SECONDS` | `2` | Report failures that ran at least this long, so typos raise nothing. A quicker failure that names a port is sent too, for the port-taken toast. |
| `LCC_IGNORE` | `(vim nvim vi nano less more man top htop btop ssh mosh tmux screen watch tail fzf lazygit)` | Commands never reported. `sudo`, `env`, `time` and similar prefixes are looked past. |
| `LCC_PROD_CHECK` | | `off` turns the production check off in this shell. |

**What the hook reports, and what it doesn't:**

- **Stays local:** events go to the app over a local socket readable only by you. The app keeps the last 25 commands in memory.
- **Secrets are masked:** anything that looks like one is shown as `•••`. That covers `--password` and `--token` values, `TOKEN=` assignments, `Authorization:` headers, `user:password@` in URLs, and AWS, GitHub, GitLab, Slack and OpenAI tokens and JWTs. **Copy** and **Re-run** use the original text.
- **Keeping a command private:** start it with a space and it is never reported (like zsh's `histignorespace`).
- **Never slows your prompt:** reports are sent in the background; nothing is printed and `$?` is kept.

**Production check.** Off until you turn it on (the offer in the Context section, or **Production Check in Terminal** in the menu). Then a `kubectl`, `oc` or `helm` command that may change a context you marked production asks first:

```
$ kubectl delete pod api-7f9c -n payments
LCC: this changes production (context: prod-eks).
Run it? [y/N]
```

- **Answering:** `y` runs it. Enter or `n` doesn't, and any other key puts the command back on the line.
- **Reads never ask:** `get`, `describe`, `logs`, `top`, `port-forward` and other read-only commands run without asking; for Helm, `list`, `status`, `template` and similar.
- **What it sees:** each command of the line is checked, after `&&`, `;` or `|`, behind aliases (`k delete`, `tsh kubectl`), `sudo` and `env`. The context comes from `--context`, `--kubeconfig`, `KUBECONFIG` or `~/.kube/config`.
- **It never blocks you:** it works with the app closed, and lets the command run if anything is missing or the check takes over 50 ms. Scripts and `zsh -c` are never affected.

**Trying it by hand.** The app listens for newline-delimited JSON on its socket:

```sh
printf '{"type":"command_finished","command":"npm test","exit_code":0,"duration":134,"cwd":"%s","finished_at":%s}\n' \
  "$PWD" "$(date +%s)" | nc -U "$HOME/Library/Application Support/LocalhostControlCenter/events.sock"
```

To see the port toast, hold a port and try it again:

```sh
python3 -m http.server 4917 --bind 127.0.0.1 &
python3 -m http.server 4917 --bind 127.0.0.1    # fails at once: "Port 4917 is in use", with Stop
```

## Bookmarks

Commands you run often, such as a port-forward or a dev server, below Commands.

- **Saving one:** hover a command row and click the bookmark to save it with the folder it ran in. The **+** at the end of the list (or **New Bookmark…** in the section's **⋯** menu) adds one by hand.
- **Running it:** hover a bookmark and click **Run** (▶). It runs in the app's [run box](#run-a-command), in its folder, with its output there, and no terminal window opens. It goes on in the background when you close the panel, so a dev server or a port-forward keeps running, and a toast says when it ends. Quitting the app stops it, and the app waits with its update while it runs.
- **While it runs**, the bookmark has a green dot and says *Running*, with **Show output** and **Stop** (the command and everything it started). **Run** isn't offered again until it ends, so the bookmark doesn't start a second copy. One still running from before a force quit counts too.
- **Needs a real terminal:** a program that takes over the screen or asks for input (`ssh`, `vim`, `k9s`, `sudo`, `docker run -it`), or a folder macOS guards (Desktop, Documents, Downloads), gets a terminal button instead of ▶ and opens in a new terminal window, as before. **Run in a New Terminal Window** in the row's **⋯** menu does that for any bookmark, such as one that must keep running after the app quits.
- **Copy:** hover a bookmark to copy it.
- **Cluster commands** that may change a cluster offer **Copy** only. So does a bookmark whose alias the run box's shell finds changing a cluster, from then on.
- **Editing:** each row's **⋯** edits, moves or deletes it.
- **Import and export:** the section's **⋯** imports or exports the list as JSON.
- **Storage:** bookmarks live in `~/Library/Application Support/LocalhostControlCenter/bookmarks.json`, readable only by you. A file that can't be read is kept aside, never overwritten.

## kubectl and AWS

**kubectl.**

- **The row:** the Context section shows the current cluster by its short name (`prod-eks` for `arn:aws:eks:…:cluster/prod-eks`) and its namespace, with a **Switch** menu that runs `kubectl config use-context`.
- **Marking production:** **Mark prod** on the row (or **Production Contexts** in the menu) marks a context as production. It then shows a red `Prod` badge, and a red dot in the collapsed notch.
- **What it reads:** only `current-context` and the contexts, from the newest shell's `KUBECONFIG` or `~/.kube/config`. Cluster credentials are never read.

**AWS.**

- **The row:** the active profile (the newest shell's `AWS_PROFILE`, else `default`) shows its account and region.
- **Countdown:** SSO sessions and assumed roles count down to their expiry: amber under 10 minutes, red under 2, with a toast at 5 minutes and at expiry.
- **What it keeps:** the app reads `~/.aws/config`, `~/.aws/credentials` and the SSO and CLI caches, but keeps only names, account IDs, regions and expiry times. Keys and tokens are dropped while reading.

## Disk almost full

When the startup disk falls under 10% free, one toast says so, and the right wing shows the percent in amber.

- **The Disk section** then lists the five biggest developer folders over 1 GB: Xcode DerivedData, simulators, package caches, `node_modules` of your projects, and Docker's images and volumes. Each has **Reveal in Finder**.
- **Nothing is deleted.**
- **Never repeats on its own:** the warning comes back only after free space has been over 15% and falls again.
- **Private folders:** Desktop, Documents, Downloads, iCloud Drive and other volumes are never read, so no permission prompt appears.
- **Turning it off:** **Hide for today** hides it until midnight, and **Warn When Disk Is Almost Full** turns it off.

## Updates

The app keeps itself up to date. It checks for a newer release a minute after it starts and every 6 hours, and does the rest without a click, a terminal or a password:

1. It downloads the new version from GitHub, unless the network is in Low Data Mode.
2. It compares the download with the checksum in the Homebrew tap, the one `brew` checks, and looks at the app inside: the right app, the right version, a valid signature.
3. It waits for a quiet moment: the panel has been closed for a minute, nothing is running or typed in the run box, no agent waits for your answer, and no menu or dialog is open. Output in the run box gets half an hour.
4. It puts the new version in place and restarts, which takes a few seconds. The app you're working in stays in front. The commands and agents in the panel, the run box's folder and **Launch at Login** carry over, and a toast says "Updated", without a sound.

**If a new version doesn't start,** the one you had comes back, a toast says so, and that version isn't tried again by itself.

**Not waiting:** open the panel and click **Restart** on the update's line, or choose **Restart to Update** at the top of the menu.

**Deciding yourself:** turn off **Install Updates Automatically** in the menu. A toast then says once that a version is out, and **Update** in the toast, the panel or the menu installs it. If a command still runs in the run box, it waits for the command or for **Restart**. With **Check for Updates Automatically** off, only **Check for Updates…** looks for one.

It works the same however you installed the app. Homebrew notices the new version by itself, and `brew upgrade --cask localhost-control-center` still works.

- **When it can't:** the app has to be in a folder your account can change, such as Applications on your own Mac. Otherwise a toast offers the update, and its line in the panel says what's wrong and links to the release page.
- **Right after a release** it can take up to half an hour until the update is there: the Homebrew tap first verifies the release's build attestation and checksum.
- **From 0.6.1 or older,** the update to 0.7.0 still needs a click on **Update**. Versions before 0.6.0 open a terminal for it, one last time.

The check is one HTTPS request, `GET https://api.github.com/repos/HimanshuKumar17052001/localhost-control-center/releases/latest`, with `LocalhostControlCenter/<version>` as its User-Agent. When there is a newer version, a second one reads its checksum from the tap on `raw.githubusercontent.com`. GitHub sees your IP address, as with any request. Nothing else is sent.

## Opening an app that is not notarized

Releases are signed ad hoc, not with an Apple Developer ID, so Apple hasn't notarized them, and macOS stops the first launch of a downloaded copy with "Apple could not verify…". Homebrew leaves this check to macOS too. To open it once (updates the app installs itself don't ask again):

- **macOS 15 and later**: open the app and close the warning. Then go to **System Settings › Privacy & Security**, scroll to **Security**, click **Open Anyway** next to the app's name and confirm.
- **macOS 13 and 14**: Control-click the app in Applications, choose **Open**, then **Open** again.
- **Terminal**: `xattr -dr com.apple.quarantine /Applications/LocalhostControlCenter.app` removes the quarantine flag that triggers the check.

Whichever way you choose, you are trusting this build. Each release is built from its tag by the [Release workflow](../.github/workflows/release.yml) on GitHub's runners, which publishes a build attestation you can check with `gh attestation verify`. To run only code you built yourself, see [Build from source](../README.md#build-from-source).

## Settings

Most settings are in the menu. A few more are set with `defaults write dev.localhostcontrolcenter.app <key> <value>`, and `defaults delete` sets them back:

| Key | Value | What it does |
| --- | --- | --- |
| `dockerSocketPath` | a path | Use this Docker socket first. |
| `checkForUpdates` | `-bool NO` | Turn the update check off. |
| `installUpdates` | `-bool NO` | Only offer updates instead of installing them. |
| `panelHotKey` | `-bool NO` | Turn Control-Option-Command-L off. |
| `reduceMotion`, `reduceTransparency` | `-bool YES` | Turn these on for this app only. |
| `openPanelOnLaunch` | `-bool YES` | Open the panel once at the next launch. |

**How often it looks:**

| What | Panel open | Closed | Closed, on battery |
| --- | --- | --- | --- |
| Ports (`lsof`, `netstat`) | 3s | 15s | 30s |
| Containers | 3s | 5s | 10s |
| kubeconfig | 5s | 5s | 15s |
| AWS files | 30s | 30s | 30s |
| Worktrees | 15s | 60s | 60s |

Ports are also scanned right after an app launches or quits. CPU and memory are sampled only while the panel is open.

## Diagnostics

```sh
/Applications/LocalhostControlCenter.app/Contents/MacOS/LocalhostControlCenter --diagnose
```

This prints a text report and exits, without opening a window. It covers the version, screens and the notch geometry, listening ports, Docker sockets, kubeconfig and AWS profiles, and whether the zsh hook is installed and sourced. Each check reports its error instead of failing. Remove anything private before you share it.
