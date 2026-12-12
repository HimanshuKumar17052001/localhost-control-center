import Foundation

/// A `kubectl port-forward` or `ssh -L` process found among the listeners. These
/// die silently (pod restarted, laptop slept, network changed), so the app lists
/// them apart from other ports and can start them again with the same command line.
public struct Tunnel: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case kubectlPortForward
        case ssh
    }

    public var kind: Kind
    public var pid: Int32
    /// Full command line as `ps` reported it; used to restart the tunnel.
    public var commandLine: String
    /// Local ports this process listens on.
    public var ports: [UInt16]
    /// "svc/api" or "pod/web-0" for kubectl, the ssh destination for ssh.
    public var target: String
    /// `-n` / `--namespace` for kubectl.
    public var namespace: String?
    /// `--context` for kubectl.
    public var context: String?

    /// Restarts of the same command line keep the same id across pids.
    public var id: String { commandLine }

    public init(kind: Kind, pid: Int32, commandLine: String, ports: [UInt16], target: String, namespace: String? = nil, context: String? = nil) {
        self.kind = kind
        self.pid = pid
        self.commandLine = commandLine
        self.ports = ports
        self.target = target
        self.namespace = namespace
        self.context = context
    }

    /// "kubectl" or "ssh".
    public var kindLabel: String {
        switch kind {
        case .kubectlPortForward: return "port-forward"
        case .ssh: return "ssh -L"
        }
    }

    /// ":8080 :8443"
    public var portsLabel: String {
        ports.map { ":\($0)" }.joined(separator: " ")
    }
}

public enum TunnelDetector {
    /// Groups listeners by pid and returns the ones that are tunnels, ordered by first port.
    public static func tunnels(in ports: [ListeningPort]) -> [Tunnel] {
        var byPID: [Int32: Tunnel] = [:]
        for port in ports {
            if var existing = byPID[port.pid] {
                if !existing.ports.contains(port.port) { existing.ports.append(port.port) }
                byPID[port.pid] = existing
                continue
            }
            guard let commandLine = port.commandLine, var tunnel = classify(commandLine: commandLine) else { continue }
            tunnel.pid = port.pid
            tunnel.ports = [port.port]
            byPID[port.pid] = tunnel
        }
        return byPID.values
            .map { tunnel in
                var sorted = tunnel
                sorted.ports.sort()
                return sorted
            }
            .sorted { ($0.ports.first ?? 0, $0.pid) < ($1.ports.first ?? 0, $1.pid) }
    }

    /// Parses a command line. Nil when it is not a tunnel. Lima/Colima's own ssh
    /// forwards (`ssh -F ~/.lima/...`) are not tunnels: they belong to the VM.
    public static func classify(commandLine: String) -> Tunnel? {
        let words = split(commandLine)
        guard let executable = words.first else { return nil }
        let name = (executable as NSString).lastPathComponent.lowercased()

        if name == "kubectl" || name.hasPrefix("kubectl.") || name == "oc" {
            return kubectl(words: Array(words.dropFirst()), commandLine: commandLine)
        }
        if name == "ssh" || name == "autossh" {
            let lower = commandLine.lowercased()
            if lower.contains("/.lima/") || lower.contains("/.colima/") { return nil }
            return ssh(words: Array(words.dropFirst()), commandLine: commandLine)
        }
        return nil
    }

    private static func kubectl(words: [String], commandLine: String) -> Tunnel? {
        guard let index = words.firstIndex(where: { $0 == "port-forward" || $0 == "pf" }) else { return nil }
        var namespace: String?
        var context: String?
        var positional: [String] = []
        var offset = 0
        while offset < words.count {
            let word = words[offset]
            let next = offset + 1 < words.count ? words[offset + 1] : nil
            if offset == index {
                // the subcommand itself
            } else if let (value, consumed) = optionValue(word, names: ["-n", "--namespace"], next: next) {
                namespace = value
                offset += consumed
            } else if let (value, consumed) = optionValue(word, names: ["--context"], next: next) {
                context = value
                offset += consumed
            } else if !word.contains("=") && takesValue(word) {
                offset += 1
            } else if !word.hasPrefix("-") && offset > index {
                positional.append(word)
            }
            offset += 1
        }
        guard let target = positional.first else { return nil }
        return Tunnel(kind: .kubectlPortForward, pid: 0, commandLine: commandLine, ports: [], target: target, namespace: namespace, context: context)
    }

    private static func ssh(words: [String], commandLine: String) -> Tunnel? {
        // ssh options that take a value; the destination is the first other word.
        let valueOptions: Set<Character> = ["b", "c", "D", "E", "e", "F", "I", "i", "J", "L", "l", "m", "O", "o", "p", "Q", "R", "S", "W", "w"]
        var hasLocalForward = false
        var destination: String?
        var index = 0
        while index < words.count {
            let word = words[index]
            if word.hasPrefix("-") && word.count > 1 {
                // Bundled flags such as -NfL 8080:localhost:80 or -L8080:...
                var characters = Array(word.dropFirst())
                while let flag = characters.first {
                    characters.removeFirst()
                    if flag == "L" { hasLocalForward = true }
                    if valueOptions.contains(flag) {
                        if characters.isEmpty { index += 1 }
                        break
                    }
                }
            } else if destination == nil {
                destination = word
            }
            index += 1
        }
        guard hasLocalForward, let destination else { return nil }
        return Tunnel(kind: .ssh, pid: 0, commandLine: commandLine, ports: [], target: destination)
    }

    /// The value of `--name value` (consumes 1 extra word) or `--name=value` (0).
    private static func optionValue(_ word: String, names: [String], next: String?) -> (String, Int)? {
        for name in names {
            if word == name, let next { return (next, 1) }
            if word.hasPrefix(name + "=") { return (String(word.dropFirst(name.count + 1)), 0) }
        }
        return nil
    }

    /// kubectl flags that are followed by a separate value.
    private static func takesValue(_ word: String) -> Bool {
        ["--kubeconfig", "--address", "--pod-running-timeout", "--cluster", "--user", "--server", "-l", "--selector"].contains(word)
    }

    /// Splits on spaces. ps does not keep quotes, so this is the best that can be done.
    static func split(_ commandLine: String) -> [String] {
        commandLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }
}
