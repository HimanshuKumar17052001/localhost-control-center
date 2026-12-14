# Localhost Control Center development plan

0.3.0 makes the app easy to install on a new Mac without touching anything in the terminal by hand. It adds coding agents to the notch: their state at a glance, and answers to their approval prompts. It also completes container controls and adds command bookmarks. Every change keeps the rules of 0.2: nothing destructive runs without a deliberate click, nothing on a cluster changes without the production check, and the user's terminal setup is never disturbed.

## Next release: 0.3.0

Each item is one or more pull requests. Check an item when its PR is merged and its acceptance cases pass.

### 1. Install, set up and update without manual steps

- [x] **Set Up zsh Hook (PR #4).** The app adds its one line to `~/.zshrc` itself, after showing it, with a backup. It never adds the line twice, and Remove takes it out. It refuses a `~/.zshrc` that appends to itself (the loop a pasted `pbpaste >> ~/.zshrc` instruction caused on another Mac), one over 1 MB, one that is not text, and a `ZDOTDIR` setup.
- [ ] **First launch.** The panel opens once with a short welcome. Its steps are Set Up zsh Hook, Launch at Login and, when agents are found, Connect for each. Each step shows its change first, and nothing changes without a click. Skipping is always possible, and the menu offers the same steps later.
- [ ] **Signing.** Decide between notarizing with a Developer ID and keeping ad hoc signing (see Decisions). With notarization, the Homebrew install and the DMG open without a Gatekeeper prompt.
- [x] **Updates.** The app checks GitHub a minute after launch and every 6 hours. A toast (once per version), the menu and the panel offer Update: `brew upgrade` in a Terminal window for a Homebrew install, the release page otherwise. The Release workflow updates the cask itself once the `HOMEBREW_TAP_TOKEN` secret is set.
- [ ] **The cask's caveat** points to Set Up zsh Hook instead of a line to paste.

**Acceptance.** On a clean macOS user account, `brew install --cask HimanshuKumar17052001/tap/localhost-control-center` followed by the welcome steps reports a `sleep 11` in a new tab. `~/.zshrc` differs from before by one comment and one line, and a backup exists. Uninstalling with Remove zsh Hook and `brew uninstall` restores it.

### 2. Containers: stop, details, open Docker (PR #5)

- [x] Stop next to Restart on a running container's row, and Start on a stopped one. Both are risky row actions.
- [x] An (i) button with the details `docker stats` and `docker inspect` show, refreshed while open.
- [x] A click on the row opens Docker Desktop, OrbStack or Rancher Desktop, whichever runs the engine.

### 3. Coding agents in the notch

One row per agent session: the agent, its project folder, its state and for how long. The states are:

- working;
- waiting for input;
- needs approval;
- paused;
- finished;
- failed;
- ended abruptly.

A toast appears when a session needs approval or input, fails, or ends abruptly.

- [x] **Event sources.** A small helper (`lcc-agent`, shipped in the app) is called by each agent's own hooks and passes their JSON to the app over the existing socket (mode 0600):
  - **Claude Code:** `SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `Notification` (`permission_prompt`, `idle_prompt`), `Stop`, `StopFailure`, `Interrupt` and `SessionEnd`.
  - **Codex CLI 0.124+:** `PermissionRequest`, `Stop`, `Interrupt`, `SessionStart` and `SessionEnd`.
  - **Kiro (CLI 3.4+, IDE 1.4.236+):** `PermissionRequest`, `Stop` and `SessionStart`/`SessionEnd`.
  - **Gemini CLI:** `Notification` with `ToolPermission`, `AfterAgent` and session events. These report status only.
  - **Cursor:** `stop` and session events. These report status only.
- [ ] **Process watching**, for any known agent binary even without hooks. (Done for sessions the hooks reported: paused and ended abruptly. Still to do: agents started before any hook fired.) It finds a session that started or ended without a hook (abrupt start, a crash or `kill -9`), and one that is paused (stopped with Ctrl-Z, process state T).
- [x] **Approvals from the notch.** For agents whose hooks can decide (Claude Code, Codex, Kiro), an approval card shows the tool and its command or change. Its buttons are the agent's own options: Allow once, Allow for this session where the agent offers it, and Deny with an optional reason.
  - The helper waits for the click for a set time. When nothing is clicked, it leaves the decision to the agent, which shows its usual prompt in the terminal. **Answer in Terminal** hands over at once.
  - Nothing is ever approved without a click on that request.
  - The app never changes an agent's permission mode or allow-list.
- [ ] **Jump to the terminal** where the session runs:
  - Terminal.app and iTerm2 by the session's tty;
  - Ghostty by working directory;
  - tmux by pane;
  - any other terminal by bringing its app to the front.

  macOS asks once for Automation permission per terminal app.
- [ ] **Type from the notch.** For iTerm2, Ghostty and tmux, the notch can send a line of input to the session, after the user presses Send. In other terminals the notch offers the jump instead. macOS does not let an app inject keystrokes into another terminal.
- [x] **Connect each agent** from the menu or the welcome. Like Set Up zsh Hook, the app shows the hook entries it adds to the agent's config: `~/.claude/settings.json`, `~/.codex/hooks.json` or `~/.kiro/hooks/`. It saves a backup, never adds them twice, and Disconnect takes them out. Codex then asks the user to trust the hook once, in Codex itself.

**Acceptance.**
- Each agent's hook runs against an isolated config (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, a fake home). Recorded payloads drive every state.
- An approval clicked in the notch reaches the agent as its native decision.
- With no click, the agent's own prompt appears.
- Killing an agent process shows "ended abruptly".
- The development Mac's real agent configs are never changed by tests.

### 4. Command bookmarks

- [x] A Bookmarks section of saved commands: port-forwards, dev servers and other commands run often. Each has a name and, optionally, a folder to run it in.
- [x] Add one from a Commands row (**Bookmark**) or by typing it. Edit, delete and reorder.
- [x] **Copy**, and **Run in a new terminal window** with the same launcher and rules as Re-run. A command that may change a cluster is Copy only, so the production check applies in the terminal.
- [x] Bookmarks are stored in `~/Library/Application Support/LocalhostControlCenter/bookmarks.json` (mode 0600), with import and export as JSON.

### Decisions

- **Signing.**
  - A Developer ID from the Apple Developer Program (paid, yearly) allows notarization, so installs open without a Gatekeeper prompt.
  - Without it, the first launch still needs **Open Anyway** in System Settings once, or an installer step the user runs to clear the quarantine flag.

## Done in 0.2

These shipped in 0.2.0 to 0.2.2. They followed the review of commit `16cc1a9`, when 324 tests passed.

### 1. Stop the listener the developer selected

- [x] Carry the selected listener’s port, PID, and process start time through panel Kill, Force Kill, tunnel Stop, left-running server Stop, and toast Stop. Reuse the existing port-clash checks. Immediately before signaling, verify the listener still matches, belongs to the user, and remains eligible for the action.
- [x] When a scan fails after a successful scan, identify the displayed rows as last known. If ownership or identity cannot be verified at activation, refresh and explain why the action could not run.
- **Release check.** A matching listener can be stopped. A replaced listener, an unverifiable identity, or a changed owner receives no signal. Force Kill is offered only for the verified process that received the first signal. Cover these cases with controlled process data.

Verified locally with the test suite and a bundled-app smoke test. The smoke test triggered a real port conflict, pressed the toast’s Stop button for the disposable listener, and confirmed SIGTERM and port release.

Start in [PortsStore](../Sources/LocalhostControlCenter/Models/PortsStore.swift), [PortClashFinder](../Sources/LCCCore/Ports/PortClashFinder.swift), and [PortsSection](../Sources/LocalhostControlCenter/Views/PortsSection.swift).

### 2. Verify the port after a container stops

- [x] Preserve Docker’s stop result, then rescan the affected host port. Report each outcome in the existing toast.
- **Release check.** A successful stop followed by an empty scan can say “Port is free.” If another listener remains, the result names it. If the rescan fails, the result confirms the container stopped and says the port could not be checked. A Docker error retains its own explanation.

Verified in the bundled UI with a simulated Docker Engine and real loopback listeners. The toast reported a released port, a replacement listener, and a Docker stop failure. Regression tests also cover an unavailable port scan.

Start in [AppDelegate](../Sources/LocalhostControlCenter/AppDelegate.swift) and [FlashAlert](../Sources/LCCCore/Alerts/FlashAlert.swift).

### 3. Preserve context and privacy on Re-run

- [x] If a recorded working directory has disappeared or cannot be entered, stop before running the command. Apply the same rule to tunnel Restart when it has a recorded directory.
- [x] For supported cluster-changing commands, let the developer review and submit the command in the terminal under the current context. Reuse the existing Copy action for the first version if that is the simplest handoff. Make the hook honor an explicitly selected kubeconfig file.
- [x] Correct the privacy wording to describe the temporary launcher file. Clean up abandoned files created by this launcher while allowing another pending launch to finish.
- **Release check.** An ordinary command still runs in its recorded directory. A missing directory cannot redirect execution to the home directory. A change in cluster context after the original run cannot silently replay a cluster-changing command. Test context selection with local config fixtures. Check both successful and abandoned launcher-file cleanup.

Verified with the test suite. Launcher tests run the generated script in a real zsh: a moved folder stops the command, a startup file that changes directory does not redirect it, and a started launcher deletes itself. Cleanup tests remove expired launchers and keep pending files, unrelated files, and links. Hook tests read the context from `--kubeconfig` fixtures. The hover-only Copy and Re-run buttons cannot be reached by the accessibility probe yet; check them in the bundled app once item 4 exposes row actions.

Start in [TerminalLauncher](../Sources/LocalhostControlCenter/Models/TerminalLauncher.swift), [CommandsSection](../Sources/LocalhostControlCenter/Views/CommandsSection.swift), and [the zsh hook](../shell/lcc.zsh).

### 4. Make row actions reachable from the keyboard

- [x] Expose row actions on keyboard focus and through named accessibility actions. Preserve the compact appearance at rest.
- **Release check.** With the pointer parked outside the panel, open it from the menu bar, find a command, copy it, and press Escape to return to the terminal. Repeat with VoiceOver. Verify Stop and Force Kill are distinguishable and keyboard navigation alone activates neither.

Named actions are in place for every row in Commands, Ports, Containers and Context. They were checked in an isolated copy of the bundled app with an accessibility probe and hook events. `npm test` and `kubectl get pods` offered Copy and Re-run. `kubectl delete`, `helm rollback` and the alias `k delete` offered Copy only. A disposable listener's row offered Name and Kill, and Kill delivered SIGTERM to that listener alone. Keyboard focus is in place on macOS 14 and later. Tab starts keyboard use, and the focused row shows its buttons until the pointer moves or the panel closes. Command-C copies a focused command, and with Keyboard navigation on, Tab reaches the buttons. The probe check above still passes. Checked on a Mac with 0.2.0: Open Panel from the menu bar item took the keyboard. Tab lit the context row (Mark prod) and a port row (Rename, Kill) without pressing either. Command-C on the focused command row copied it, and Esc closed the panel and handed the keyboard back. The first Tab stops on the scroll area before the rows. Checked after 0.2.1: with Keyboard navigation on, Tab does not reach the row buttons, so Return or Space on a focused row now opens a menu of its actions. VoiceOver read the rows, but choosing from its Actions menu needs a person, since VoiceOver ignores synthetic keys. A scripted live test of the row menu showed that in an open menu Tab highlights the first item and Return chooses it, so a stray Tab then Return could stop a process. Harmless actions now come first, risky ones last below a divider, and a row with only risky actions starts with Copy details. Unit tests cover the order, and the probe check above shows VoiceOver's order matches. Checked on a Mac with 0.2.2, with system-wide keys and a screenshot before every choice: Return on a command row opened its menu with Copy command first and Re-run below the divider. After Esc the row stayed lit and Tab moved on. After choosing Copy command the command was on the clipboard, the row stayed lit and Tab moved on.

Start in [NotchStyle](../Sources/LocalhostControlCenter/Views/NotchStyle.swift) and [CommandsSection](../Sources/LocalhostControlCenter/Views/CommandsSection.swift).

### 5. Confirm shell setup on the first valid event

- [x] Recognize either a shell environment event or a command event as evidence that the hook is working. Distinguish a connection observed this launch from a hook that reported on a previous launch.
- **Release check.** In a fresh install, opening a configured zsh shell clears setup instructions before a long command has run. A fresh install without a configured shell still offers setup. After an app restart, the copy accurately describes what the app has observed.

Verified with tests. One sends a shell's first prompt from the real hook over a real socket and sees setup confirmed without any command. Another checks a fresh install, a confirmed shell and a later launch, where the row says the hook reported before until a shell reports again.

Start in [CommandsStore](../Sources/LocalhostControlCenter/Models/CommandsStore.swift) and [CommandsSection](../Sources/LocalhostControlCenter/Views/CommandsSection.swift).

## Decide what comes next

| Step | Work | Decision |
| --- | --- | --- |
| Observe developers using the patch | Ask a few Mac developers to install the app, connect zsh, recover a port, and identify a stopped container. Include a keyboard-only session and a setup with an external primary display. Record where people hesitate, miss an alert, or return to the terminal. | If users miss alerts on a docked MacBook, trial a display preference. If actions are easy to find, keep the layout. |
| Measure background cost | Compare the collapsed app with Docker absent, collapsed with Docker running, and expanded with a large Compose project. Record macOS version, hardware, power source, container count, idle wakeups, CPU use, panel opening time, and time to a failure alert. Include the scanner’s subprocesses in the measurement. | If cost grows materially with stack size, trial bounded container-stat requests or prioritizing visible rows. Compare against the same workload and check that failure alerts still arrive promptly. |
| Improve distribution | When a Developer ID is available, add signing and notarization to the existing release workflow. Try both a freshly downloaded DMG and the Homebrew cask on a clean Mac. | Prioritize this when first launch is the obstacle. Consider an in-app updater later if direct-download users have trouble staying current. |
| Trial project identification | Ask developers working in two checkouts to identify the right service when several rows say Node, Python, or db. Prototype a project name on the ambiguous row using its known directory, user label, or Compose metadata. Respect the existing toast privacy preference. | Compare time and incorrect selections with the current panel. Ship the label if it improves identification. Where the owning project is ambiguous, show the available evidence without guessing. |

## Keep maintenance proportional

Use the existing [CI workflow](../.github/workflows/ci.yml) and [contribution guide](../CONTRIBUTING.md). Put parser and policy cases in the core suite. For changes that span a store, an OS action, and a toast, add a small test that covers the handoff. Reuse a sanitized real-world example when a bug report reveals a new case.

For this release, run the existing build, tests, hook syntax check, and app-bundle build. Exercise the changed interactions in the bundled app and record the results in the relevant PR. Update the README and Unreleased changelog alongside each user-visible change.

For subsequent feature proposals, record the interruption a developer encountered, the evidence the Mac already exposes, and how to tell whether the proposed action helped. Use those answers to choose one experiment at a time.
