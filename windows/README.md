# Localhost Control Center for Windows

A preview of the [Mac app](../README.md) for Windows 10 and 11: your ports, containers and commands in a small black bar at the top of the screen.

<p align="center">
  <img src="../docs/images/windows.png" width="620" alt="The panel open at the top center of a Windows 11 desktop, over Notepad. The run box ran two lines in order, with their output, while ping still runs below them. Under it, the Ports section lists python on port 3000 and Windows' own 16 ports.">
</p>

## Install

1. Download the zip for your PC from the [releases](https://github.com/HimanshuKumar17052001/localhost-control-center/releases) (look for "for Windows"): **x64** for most PCs, **arm64** for Snapdragon ones.
2. Unpack it where it should stay, and start `LocalhostControlCenter.exe`. It needs nothing else installed, and no administrator rights.
3. The app isn't signed yet, so Windows warns before the first start: choose **More info**, then **Run anyway**.

Its menu is under the icon in the notification area and behind **⋯** in the panel: **Position**, **Start with Windows**, **Update Automatically** and **Quit** are there.

To remove it, turn **Start with Windows** off, quit it, and delete the program and `%LOCALAPPDATA%\LocalhostControlCenter`.

## What it does

- **The bar** shows running containers of all (`2/3`), your listening ports, and how many commands run. Point at it to open the panel; it closes when the pointer leaves. Drag it to any edge of any screen, Esc puts it back. A click never takes the keyboard from the program you're typing in; only the run box does.
- **Out of the way:** over a maximized window, whose tabs or title are up there, only a thin strip stays. In full screen it hides.
- **Ports:** programs of yours can be stopped. Windows can't ask a console program to end nicely, so **Stop** asks once more and then ends it. Windows' own ports are in one row. Ports of other users and Docker's forwarders are listed, never stopped.
- **Containers** show up while Docker Desktop, Docker Engine or Podman runs.
- **The run box** (the terminal button) runs PowerShell with your profile: version 7 when you have it, else the one that comes with Windows. Run several at once, or several lines in order (Shift+Enter adds one), which stop at the first that fails. **Stop** presses Ctrl-C, so `docker compose up` takes its containers down, and ends what still runs after twelve seconds, or at once when you click it again. Click the folder to go to another, or type `cd` with Tab.
- **Toasts:** a command that took 10 seconds or more, or failed after 2 seconds or more, says so below the bar when the panel is closed. A click on it opens the panel at the command's output. Toasts never take the keyboard.
- **Context:** your current kubectl context, by its cluster, with its namespace. **Mark prod** turns it red, here and as a dot in the bar. Your AWS profile shows how long its credentials last; for SSO, **Copy login** copies the command that signs in again. All of this is read from kubectl's and AWS's own files (`KUBECONFIG`, `AWS_PROFILE`, `AWS_CONFIG_FILE` and the like), again only when one changed: nothing asks a cluster or AWS anything, and keys and tokens are skipped, never kept.
- **Worktrees:** the git worktrees of the repositories the run box was in, with how many files changed in each and whether its branch is merged into main. Git is asked for those only while the panel is open, and a repository where it takes too long is left alone for ten minutes. Nothing here changes them.
- **Coding agents:** Claude Code, Codex and Gemini CLI while they run, with their folder and for how long. They're found by their processes: nothing is added to an agent's settings.
- **Clusters:** a command that may change a Kubernetes cluster is never run from here, also not by a script that the command starts, or in WSL, a container or another machine when the command line shows it. A program or a `.cmd` script that calls `kubectl` by its full path and a script inside WSL are out of reach.

## Updates

The app updates itself: no click, no installer. It looks on GitHub a minute after it starts and every six hours, downloads a newer version, compares it with the checksum GitHub gives for it, and starts it when you aren't using the panel and nothing runs in the run box. The version you have steps aside for that and only ends once the new one works; otherwise it simply goes on.

- **Deciding yourself:** turn off **Update Automatically** in the menu. It then says **Update to 0.x.y** when there is one.
- **When it waits:** on a metered connection, and where your account may not change the program's folder.

## Not there yet

On the Mac only so far: approving a coding agent's requests, an agent's state (working, waiting), making and removing worktrees, switching the kubectl context, and toasts for commands typed in a terminal. A branch that was squashed into main shows as merged on the Mac only. It also needs more testing on several screens and with scaling above 100%.

## Build and test

Needs Windows and the [.NET 10 SDK](https://dotnet.microsoft.com/download), and for the small guard program the C++ tools of Visual Studio.

```powershell
./windows/build.ps1                                  # windows\dist\<arch>\LocalhostControlCenter.exe
$env:LCC_GUARD_EXE = Resolve-Path windows/obj/guard-*/guard.exe
dotnet run --project windows/tests/Core.Tests        # the rules, with real PowerShell and a stand-in kubectl
```

`windows/tests/ui/drive.ps1` drives the built app with the real mouse and checks what is on the screen. It closes and moves windows, so it's made for a test machine: GitHub runs it on Windows 11 and Windows Server 2025 for every change here, and `update.ps1` beside it, in which the app updates itself.

- **`src/Core`**: everything without a window: ports, Docker, running commands, the cluster rule, and where the bar can stand.
- **`src/App`**: the window, the panel and the run box (WPF, in code).
- **`src/Guard`**: the stand-in for `kubectl`, `helm` and the like in the shells the app starts.

A release is a tag `windows-v<version>`. It's published as a preview and never as this repository's latest release, where the Mac app looks for its updates.
