# Contributing

Thanks for helping. Bug reports, fixes and small, focused features are welcome. By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Before you start

- **Where to begin**: issues labeled [good first issue](https://github.com/HimanshuKumar17052001/localhost-control-center/labels/good%20first%20issue) are small and name the files to look at and how to test. The [development plan](docs/development-plan.md) has what comes next; say in an issue which part you'd like to take, so two people don't do the same.
- **Bugs**: open an issue with the bug report form. The output of `--diagnose` (see [Diagnostics](docs/guide.md#diagnostics) in the user guide) usually shows the cause; remove anything private from it first.
- **Features**: open an issue before writing code. The notch is meant to stay glanceable, so a feature that adds a row, a badge or a toast to everyone's screen needs a clear case: what goes wrong silently today, and how the app would say so in one line. Image and volume management are out of scope on purpose: Docker Desktop and OrbStack do that well.
- **Security problems**: never in a public issue. See [SECURITY.md](SECURITY.md).

## Set up

You need macOS 13 or later and Xcode or the Command Line Tools with Swift 5.10 or later. CI builds with Xcode 26.6 on macOS 26.

```sh
git clone https://github.com/HimanshuKumar17052001/localhost-control-center.git
cd localhost-control-center
swift build
swift test
./scripts/build-app.sh --install    # quits a running copy, installs to ~/Applications and opens it
```

Only one copy can run at a time, because the zsh hook talks to a single socket. Quit a copy installed with Homebrew or from a DMG before you run your own build. `./scripts/dev-signing.sh` (once) keeps macOS permissions across rebuilds; [Why it is not sandboxed](docs/architecture.md#why-it-is-not-sandboxed) explains it.

## Where code goes

- **LCCCore** holds everything that works without a window: parsing (`lsof`, `ps`, kubeconfig, AWS files, Docker responses, command lines), the rules for what may be killed or stopped, toast text, and the notch geometry and motion math. Changes there come with XCTest cases in `Tests/LCCCoreTests`.
- **LocalhostControlCenter** holds the AppKit and SwiftUI side: the notch window, the views, and the stores that poll LCCCore off the main thread.
- **shell/lcc.zsh** is the zsh hook. `ZshHookTests` run it in a real zsh.
- **windows/** is the Windows app, in C#. Its rules are the same and its code is its own: see [its README](windows/README.md).
- [Architecture](docs/architecture.md) maps the folders and explains how the notch is drawn.

There are no third-party dependencies, and new ones need a strong reason.

## Rules the code keeps

- Nothing about the user leaves the Mac. The only connections are local Unix sockets (Docker, the hook's event socket, the agents' socket) and GitHub: the update check and the download, which the user can turn off ([SECURITY.md](SECURITY.md) has the details). An update never interrupts: see `isQuiet` in `AppDelegate`.
- The app never reads in folders macOS guards with a permission prompt (`ProtectedFolders`), so it never raises one.
- Nothing is stopped or killed unless the user picked it. VM port forwarders, macOS services and other users' processes get no Kill.
- Polls run off the main thread and publish only what changed, so an idle app costs almost nothing.
- The hook never slows the prompt, never prints, and keeps `$?`.
- Text on screen is short and plain: what happened, then what to do about it.
- Reduce Motion and Reduce Transparency are respected.

## Check your change

- `swift test` passes. CI also runs `zsh -n shell/lcc.zsh` and builds the app bundle on every pull request.
- For anything on screen, try it in the built app and add a screenshot or a short recording to the pull request. If you can, check a Mac without a notch too: the app then draws its own small tab at the top of the screen.
- For motion changes, the `motionLog` setting ([Developer settings](docs/architecture.md#developer-settings)) records each frame.
- Update the [user guide](docs/guide.md) when behavior changes (the README only when the overview or install steps do), and add a line under **Unreleased** in [CHANGELOG.md](CHANGELOG.md).

## Commits and pull requests

- One topic per pull request. Small ones get reviewed sooner.
- Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/): `feat:`, `fix:`, `docs:`, `test:`, `refactor:`, `perf:`, `build:`, `ci:`. The subject says what a user sees, in plain words, for example `fix: show disk sizes with one decimal (51.1 GB, not 51.07 GB)`.
- Contributions are licensed under the [MIT License](LICENSE), like the rest of the project.

## Branch rules

- `main` changes only through pull requests: nobody pushes to it directly, and it can't be force-pushed or deleted.
- Every pull request builds and tests both apps: **Build and test** and **Press keys in the app** on GitHub's Mac, and **Test the rules** and **Drive the app** on Windows 11 (Arm) and Windows Server 2025.
- A pull request needs one approval and a passing **Build and test** check. The repository admin can merge one without them, but only through the pull request.
- Only the admin can create, move or delete `v*` tags.
- A commit that reaches `main` without a merged pull request is not built by CI. A tag on such a commit, or on a commit that isn't on `main`, is not built or released.

## Releasing (maintainer)

A release is made for both apps: the Mac app (`v0.x.y`, below) and the Windows app (`windows-v0.x.y`, after it), so the two stay alike. A feature that can't be on one of them says why in its changelog.

1. Open a pull request (`build: release 0.x.y`) that sets `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` and moves the **Unreleased** notes in CHANGELOG.md under the new version. Merge it.
2. Tag the merged commit on `main` and push the tag: `git fetch origin && git tag -a v0.x.y origin/main -m "v0.x.y" && git push origin v0.x.y`.
3. The [Release workflow](.github/workflows/release.yml) checks the tag first:
   - it points to a commit on `main` that was merged from a pull request;
   - it matches Info.plist.

   It then runs the tests and `scripts/package-release.sh` (a universal build signed ad hoc), attests the files' build provenance, and publishes the DMG, the zip and `SHA256SUMS`, with the changelog section as notes.
4. Within 30 minutes, [homebrew-tap](https://github.com/HimanshuKumar17052001/homebrew-tap)'s **Update the cask** workflow takes the release, so `brew upgrade` and the app itself get it. **From then on it installs itself on everyone's Mac:** check the published app first. The workflow:
   - checks that the DMG has a build provenance attestation from this repository's Release workflow and matches `SHA256SUMS`;
   - sets `version` and `sha256` in `Casks/localhost-control-center.rb`;
   - commits with its own token and runs **Test casks**.

   To take a release at once, run the workflow by hand from homebrew-tap's Actions tab. GitHub pauses scheduled workflows in a repository with no activity for 60 days; a run by hand, or the next release, starts them again.

The Windows app, in the same pull request or one beside it:

1. Set `<Version>` in `windows/Directory.Build.props` and add the version's notes to [windows/CHANGELOG.md](windows/CHANGELOG.md).
2. Once merged, rehearse: run the [Windows release workflow](.github/workflows/windows-release.yml) by hand on `main`. It builds both kinds of PC and drives the app it would release, and publishes nothing.
3. Tag and push: `git fetch origin && git tag -a windows-v0.x.y origin/main -m "windows-v0.x.y" && git push origin windows-v0.x.y`. The workflow checks the tag as the Mac's does, attests the zips and publishes them with `SHA256SUMS` as a preview, never as the repository's latest release, where the Mac app looks for its updates.
4. **From then on it installs itself on everyone's PC:** check the published zips (`shasum -a 256 -c SHA256SUMS`, `gh attestation verify`) first.
