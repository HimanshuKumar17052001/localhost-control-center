import Combine
import Foundation
import LCCCore

/// The kubectl context and namespace in use, read from the kubeconfig files
/// (KUBECONFIG of the newest shell, else ~/.kube/config). Files are re-read only
/// when their modification time changes.
@MainActor
final class KubeStore: ObservableObject {
    static let checkInterval: TimeInterval = 5
    static let batteryCheckInterval: TimeInterval = 15
    nonisolated static let productionKey = "productionKubeContexts"

    @Published private(set) var config: KubeConfig?
    @Published private(set) var productionContexts: Set<String>
    @Published private(set) var isSwitching = false
    @Published var actionMessage: String?
    /// Production Check in Terminal (off by default): the hook asks y/N before a change
    /// to a production context. The app only writes the file the hook reads.
    @Published private(set) var prodCheckEnabled: Bool
    /// The Context section offers the check once, the first time a context is production.
    @Published private(set) var prodCheckOffered: Bool
    nonisolated static let prodCheckKey = "prodCheckInTerminal"
    nonisolated static let prodCheckOfferedKey = "prodCheckOffered"

    /// The one-time offer shows while the current context is production and the
    /// check was never turned on or declined.
    var showsProdCheckOffer: Bool { isProduction && !prodCheckEnabled && !prodCheckOffered }

    /// KUBECONFIG reported by the shell hook. Nil means the default path.
    var kubeconfigEnv: String? {
        didSet {
            if kubeconfigEnv != oldValue {
                stamps = [:]
                reloadIfChanged()
            }
        }
    }

    var current: KubeContext? { config?.currentContext }

    var isProduction: Bool {
        KubeProduction.isProduction(current?.name, marked: productionContexts)
    }

    var paths: [String] { KubeConfig.paths(kubeconfigEnv: kubeconfigEnv) }

    private let defaults: UserDefaults
    private var stamps: [String: Date] = [:]
    private var task: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        productionContexts = Set(defaults.stringArray(forKey: KubeStore.productionKey) ?? [])
        prodCheckEnabled = defaults.bool(forKey: KubeStore.prodCheckKey)
        prodCheckOffered = defaults.bool(forKey: KubeStore.prodCheckOfferedKey)
        syncProdCheckFile()
    }

    func setProdCheck(_ on: Bool) {
        prodCheckEnabled = on
        prodCheckOffered = true
        defaults.set(on, forKey: KubeStore.prodCheckKey)
        defaults.set(true, forKey: KubeStore.prodCheckOfferedKey)
        syncProdCheckFile()
    }

    /// Not now: the offer goes away and nothing changes.
    func dismissProdCheckOffer() {
        prodCheckOffered = true
        defaults.set(true, forKey: KubeStore.prodCheckOfferedKey)
    }

    private func syncProdCheckFile() {
        if let failure = ProdCheckFile.sync(enabled: prodCheckEnabled, contexts: productionContexts) {
            actionMessage = "Could not update the production check: \(failure)"
        }
    }

    func start() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.reloadIfChanged()
                let interval = Power.isOnBattery ? KubeStore.batteryCheckInterval : KubeStore.checkInterval
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func isProduction(_ name: String) -> Bool {
        productionContexts.contains(name)
    }

    func setProduction(_ name: String, _ on: Bool) {
        if on { productionContexts.insert(name) } else { productionContexts.remove(name) }
        defaults.set(productionContexts.sorted(), forKey: KubeStore.productionKey)
        syncProdCheckFile()
    }

    /// Runs `kubectl config use-context`, so kubectl's own rules decide which file changes.
    func switchTo(_ name: String) {
        guard let kubectl = KubeStore.kubectlPath() else {
            actionMessage = "kubectl was not found in /opt/homebrew/bin, /usr/local/bin or ~/.rd/bin."
            return
        }
        guard !isSwitching else { return }
        isSwitching = true
        actionMessage = nil
        var environment = ProcessInfo.processInfo.environment
        environment["KUBECONFIG"] = paths.joined(separator: ":")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: kubectl)
        process.arguments = ["config", "use-context", name]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        process.terminationHandler = { [weak self] finished in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let status = finished.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                self.isSwitching = false
                if status != 0 {
                    self.actionMessage = message.isEmpty ? "kubectl exited with status \(status)" : message
                }
                self.stamps = [:]
                self.reloadIfChanged()
            }
        }
        do {
            try process.run()
        } catch {
            isSwitching = false
            actionMessage = "Could not run kubectl: \(error.localizedDescription)"
        }
    }

    /// Checks the files' modification times, and reads and parses them when they
    /// changed, off the main actor; only the result is applied here. A newer reload
    /// supersedes one still running.
    private func reloadIfChanged() {
        reloadGeneration += 1
        let generation = reloadGeneration
        let paths = self.paths
        let stamps = self.stamps
        let hasConfig = config != nil
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { KubeStore.read(paths: paths, known: stamps, hasConfig: hasConfig) }.value
            guard let self, generation == self.reloadGeneration, let result else { return }
            self.stamps = result.stamps
            if result.config != self.config { self.config = result.config }
        }
    }

    private var reloadGeneration = 0

    /// Nil when nothing changed since `known`.
    nonisolated private static func read(paths: [String], known: [String: Date], hasConfig: Bool) -> (stamps: [String: Date], config: KubeConfig?)? {
        var next: [String: Date] = [:]
        for path in paths {
            if let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date {
                next[path] = date
            }
        }
        guard next != known || (!hasConfig && !next.isEmpty) else { return nil }
        return (next, KubeConfig.load(paths: paths))
    }

    nonisolated static func kubectlPath() -> String? {
        let home = NSHomeDirectory()
        let candidates = ["/opt/homebrew/bin/kubectl", "/usr/local/bin/kubectl", "\(home)/.rd/bin/kubectl", "/usr/bin/kubectl", "\(home)/.local/bin/kubectl"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
