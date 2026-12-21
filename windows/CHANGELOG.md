# Changelog of the Windows app

The Mac app has [its own](../CHANGELOG.md), with its own versions.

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
