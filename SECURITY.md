# Security policy

## Supported versions

Fixes go into the latest release only. Update with `brew upgrade --cask localhost-control-center` or a new download from [Releases](https://github.com/HimanshuKumar17052001/localhost-control-center/releases/latest).

## Reporting a vulnerability

Please do not open a public issue. Report it privately with GitHub's [Report a vulnerability](https://github.com/HimanshuKumar17052001/localhost-control-center/security/advisories/new) form. Only you and the maintainer can see the report, and the fix is discussed there until a release is out.

Include what an attacker needs (another local user, a crafted file, a process on the Mac), the steps, and the app version (`--diagnose` prints it; remove anything private from its output).

## What the app can do

The app is not sandboxed. It runs with your user's rights so that it can:

- run `lsof` and `ps` and send SIGTERM or SIGKILL to processes you choose;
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
- run a command you typed or picked in the run box, in zsh, and show its output. Output is kept in memory only;
- add the hook's line to `~/.zshrc`, or take it out, only when you choose Set Up zsh Hook or Remove zsh Hook and confirm. A copy of the file is saved first (mode 0600);
- ask GitHub's API for the latest release (one HTTPS GET to `api.github.com`, with the app's version in the User-Agent) a minute after launch and every 6 hours, unless Check for Updates Automatically is off. When you click Update, it runs `brew update` and `brew upgrade --cask localhost-control-center` in a Terminal window you can see, or opens the release page on github.com.

Problems worth reporting include:

- another user, or a process that is not your shell, getting events accepted on the socket (it is mode 0600);
- making the app stop or kill something you did not pick, such as a VM's port forwarder, a macOS service or another user's process;
- a secret shown on screen that the redactor should hide, or written to disk;
- making Re-run or Restart run anything other than the original command line;
- making Set Up or Remove zsh Hook change anything in `~/.zshrc` other than its comment and its one line, or change it without your confirmation;
- a worktree or branch removed without your confirmation, or with work in it that is nowhere else;
- the run box running anything but the command in its field, running one before Return or Run, or running a `kubectl`, `oc` or `helm` change that the check should catch;
- the zsh hook running code from an event, a file or a command line;
- an agent's permission prompt answered without your click on that prompt's card, or an agent socket that another user or a non-hook process can use to get a decision;
- Connect or Disconnect changing anything in an agent's config other than the app's own entries;
- Show typing, running or closing anything in a terminal, or a hook event's text reaching the AppleScript;
- the app reading files in folders macOS guards with a permission prompt, or sending anything over the network besides the update check;
- an update installing without your click on Update, or the update check reaching a host other than `api.github.com`.

## Known limitation

Release builds are signed ad hoc and not notarized, because the project has no Apple Developer ID. macOS warns before the first launch. The README explains how to open the app, how to check a download's build provenance with `gh attestation verify`, and how to build it from source instead.
