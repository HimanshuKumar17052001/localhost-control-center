import AppKit

// `--diagnose` prints a headless report and exits before any UI is created.
if CommandLine.arguments.contains("--diagnose") {
    MainActor.assumeIsolated {
        Diagnose.run()
    }
    exit(0)
}

// The last step of an update, without any UI (see UpdateRelaunch).
if CommandLine.arguments.dropFirst().first == UpdateRelaunch.finishFlag {
    UpdateRelaunch.finish(CommandLine.arguments)
    exit(0)
}

MainActor.assumeIsolated {
    let app = PanelApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // NSApplication.delegate is weak; keep the delegate alive for the app's lifetime.
    withExtendedLifetime(delegate) {
        app.run()
    }
}
