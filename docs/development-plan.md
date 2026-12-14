# Localhost Control Center development plan

The next release should help a developer trust the button they are about to press. Start with stopping a listener and rerunning a command, since each can affect work outside the app. Then address keyboard access and shell setup. Keep the existing notch layout and Swift package structure while doing this work.

This plan follows the review of commit `16cc1a9`. At that revision, 324 tests passed and the zsh hook passed its syntax check. The UI review used source and screenshots. Live accessibility, power use, and multi-display behavior need testing on a Mac.

## Next release

Each item is sized as a pull request. PRs 1 and 2 share the same port-rescan work. PRs 3–5 can proceed independently. Check an item after its acceptance cases pass.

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
