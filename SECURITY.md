# Security policy

## Supported versions

Fixes go into the latest release only. Update with **Update** in the app, `brew upgrade --cask localhost-control-center` or a new download from [Releases](https://github.com/HimanshuKumar17052001/localhost-control-center/releases/latest).

## Reporting a vulnerability

Please do not open a public issue. Report it privately with GitHub's [Report a vulnerability](https://github.com/HimanshuKumar17052001/localhost-control-center/security/advisories/new) form. Only you and the maintainer can see the report, and the fix is discussed there until a release is out.

Include what an attacker needs (another local user, a crafted file, a process on the Mac), the steps, and the app version (`--diagnose` prints it; remove anything private from its output).

## What the app can do

The app is not sandboxed. It runs with your user's rights so that it can:

- run `lsof`, `netstat` and `ps` and send SIGTERM or SIGKILL to processes you choose. Other users' processes are only listed;
- talk to the Docker Engine socket and stop, start or restart containers;
- run `kubectl config use-context` when you switch the context;
- read kubeconfig and AWS config, credentials and cache files (keys and tokens are dropped while parsing);
- listen on a Unix socket for events from the zsh hook;
- listen on a second socket (`agents.sock`, mode 0600) for coding agents' hook events, and answer an agent's permission prompt with the choice you clicked in the notch;
- add its hook entries to a coding agent's config (Claude Code, Codex, Kiro, Gemini CLI) when you choose Connect, after saving a copy, and remove them when you choose Disconnect;
- bring the terminal or editor an agent runs in to the front when you click its toast or Show, and in Terminal and iTerm2 select the agent's tab with a short AppleScript run by `osascript` (after macOS asks you once). The script only finds the tab by its terminal device and selects it;
- write the original command to short-lived `.command` files (mode 0700) and open them in Terminal for Re-run and Restart. A file deletes itself when it starts; one that never starts is removed after an hour;
- run `git` in repositories that your agents, servers and commands run in: to list worktrees and read their status, and, when you ask, to add, lock or remove a worktree or delete a merged branch. Removing moves the folder to the Trash;
- copy the `.env` files (or what `.worktreeinclude` names) from a repository to a worktree you create, unless you untick it;
- run the commands you typed, pasted or picked in the run box, in zsh, and show their output, which is kept in memory only. List the folders inside a folder while you choose where to run them;
- add the hook's line to `~/.zshrc`, or take it out, only when you choose Set Up zsh Hook or Remove zsh Hook and confirm. A copy of the file is saved first (mode 0600);
- ask GitHub's API for the latest release (one HTTPS GET to `api.github.com`, with the app's version in the User-Agent) a minute after launch and every 6 hours, unless Check for Updates Automatically is off. When there is a newer one, it also reads the Homebrew tap's cask from `raw.githubusercontent.com` for the version and checksum listed there;
- download a newer version and replace itself with it, unless Install Updates Automatically is off; then only when you click Update (see below). Across that restart, the command list, the agent sessions and the run box's folder go through a file that only you can read and that is deleted seconds later.

### How an update is checked

1. The disk image comes from the release on github.com.
2. Its SHA-256 must match the one in the [Homebrew tap](https://github.com/HimanshuKumar17052001/homebrew-tap), the same one `brew` checks. The tap's workflow lists a checksum only after it has verified the release's build attestation.
3. The app inside must have this app's identifier, the expected version and a valid signature.
4. The new app and the old one change places in one step, without admin rights. The old one is deleted only once the new one runs; otherwise it goes back.

The download has no quarantine flag, as with any app that updates itself, so macOS does not ask about the new version. The checksum is what stands for it: whoever controls both the app's releases and the tap controls the updates. If you would rather look at each version first, turn off **Install Updates Automatically**.

Problems worth reporting include:

- another user, or a process that is not your shell, getting events accepted on the socket (it is mode 0600);
- making the app stop or kill something you did not pick, such as a VM's port forwarder, a macOS service or another user's process;
- a secret shown on screen that the redactor should hide, or written to disk;
- making Re-run or Restart run anything other than the original command line;
- making Set Up or Remove zsh Hook change anything in `~/.zshrc` other than its comment and its one line, or change it without your confirmation;
- a worktree or branch removed without your confirmation, or with work in it that is nowhere else;
- the run box running anything but the commands in its field, running one before Return or Run, text printed by a command changing the folder the next one runs in, or it or a terminal window opened by the app running a `kubectl`, `oc` or `helm` change that the check should catch. A program that calls the tool by its full path is out of reach, and so are scripts in terminal windows;
- the zsh hook running code from an event, a file or a command line;
- an agent's permission prompt answered without your click on that prompt's card, or an agent socket that another user or a non-hook process can use to get a decision;
- Connect or Disconnect changing anything in an agent's config other than the app's own entries;
- Show typing, running or closing anything in a terminal, or a hook event's text reaching the AppleScript;
- the app reading files in folders macOS guards with a permission prompt, or sending anything over the network besides the update check and the download;
- an update downloaded or installed although it is turned off in the menu, one installed that does not match the tap's checksum, or the update reaching anything but GitHub.

## The Windows app

The [preview for Windows](windows/README.md) has fewer parts and the same rules. It runs with your rights and never asks for administrator ones, so that it can:

- read Windows' list of listening ports and the command lines of your programs, and end a program of yours after you confirm it;
- talk to Docker or Podman through their named pipes, and start, stop or restart a container you choose;
- run the commands you typed or picked in the run box, in PowerShell with your profile. Their output stays in memory. Bookmarks, its place and folded sections are in `%LOCALAPPDATA%\LocalhostControlCenter`, next to the stand-ins for `kubectl` and the like and, after a crash, `errors.txt`;
- start with Windows, with one value in your user's `Run` registry key, only after you choose it;
- ask GitHub's API for the releases a minute after the start and every six hours (one HTTPS GET, with the app's version in the User-Agent) and, unless **Update Automatically** is off, update itself: it downloads a newer version from github.com and takes it only with the SHA-256 that GitHub gives for it, as this program in that version. Whoever controls this repository's releases controls these updates.

It makes no other connection to the internet; **Releases on GitHub** in its menu opens your browser. Releases are not signed, so compare your first download with `SHA256SUMS` or check it with `gh attestation verify`.

## Known limitation

Release builds are signed ad hoc and not notarized, because the project has no Apple Developer ID. macOS warns before the first launch. The README explains how to open the app, how to check a download's build provenance with `gh attestation verify`, and how to build it from source instead.
