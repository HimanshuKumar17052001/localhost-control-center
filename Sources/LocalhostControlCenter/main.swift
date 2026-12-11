import AppKit

// `--diagnose` prints a headless report and exits before any UI is created.
if CommandLine.arguments.contains("--diagnose") {
    MainActor.assumeIsolated {
        Diagnose.run()
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // NSApplication.delegate is weak; keep the delegate alive for the app's lifetime.
    withExtendedLifetime(delegate) {
        app.run()
    }
}
