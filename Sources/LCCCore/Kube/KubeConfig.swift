import Foundation

/// One `contexts:` entry of a kubeconfig.
public struct KubeContext: Hashable, Sendable, Identifiable {
    public var name: String
    public var cluster: String?
    public var namespace: String?
    public var user: String?

    public var id: String { name }

    public init(name: String, cluster: String? = nil, namespace: String? = nil, user: String? = nil) {
        self.name = name
        self.cluster = cluster
        self.namespace = namespace
        self.user = user
    }

    /// The namespace kubectl uses for this context.
    public var effectiveNamespace: String { namespace ?? "default" }
}

/// What kubectl would use right now: the current context and every known context.
public struct KubeConfig: Equatable, Sendable {
    public var currentContextName: String?
    public var contexts: [KubeContext]

    public init(currentContextName: String? = nil, contexts: [KubeContext] = []) {
        self.currentContextName = currentContextName
        self.contexts = contexts
    }

    public var currentContext: KubeContext? {
        guard let name = currentContextName else { return nil }
        return contexts.first { $0.name == name } ?? KubeContext(name: name)
    }

    /// Paths kubectl reads: `KUBECONFIG` (colon separated) or ~/.kube/config.
    public static func paths(kubeconfigEnv: String?, home: String = NSHomeDirectory()) -> [String] {
        if let env = kubeconfigEnv, !env.isEmpty {
            let parts = env.split(separator: ":").map { (String($0) as NSString).expandingTildeInPath }
            if !parts.isEmpty { return parts }
        }
        return [(home as NSString).appendingPathComponent(".kube/config")]
    }

    /// Merges files the way kubectl does for these fields: the first file that sets
    /// `current-context` wins, and the first definition of a context name wins.
    public static func merged(_ configs: [KubeConfig]) -> KubeConfig {
        var result = KubeConfig()
        var seen = Set<String>()
        for config in configs {
            if result.currentContextName == nil { result.currentContextName = config.currentContextName }
            for context in config.contexts where !seen.contains(context.name) {
                seen.insert(context.name)
                result.contexts.append(context)
            }
        }
        return result
    }

    public static func load(paths: [String]) -> KubeConfig? {
        let configs = paths.compactMap { path -> KubeConfig? in
            guard let data = FileManager.default.contents(atPath: path) else { return nil }
            return parse(String(decoding: data, as: UTF8.self))
        }
        guard !configs.isEmpty else { return nil }
        return merged(configs)
    }

    /// Reads `current-context` and `contexts` from kubeconfig YAML in the block style
    /// kubectl writes. Other sections (clusters, users and their credentials) are skipped
    /// without being kept.
    public static func parse(_ yaml: String) -> KubeConfig {
        var config = KubeConfig()
        var inContexts = false
        var current: KubeContext?
        var itemIndent = -1
        var fieldIndent = -1

        func flush() {
            if let context = current, !context.name.isEmpty { config.contexts.append(context) }
            current = nil
        }

        for rawLine in yaml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix(while: { $0 == " " }).count

            if indent == 0 && !trimmed.hasPrefix("-") {
                flush()
                inContexts = false
                itemIndent = -1
                if let (key, value) = keyValue(trimmed) {
                    if key == "current-context" {
                        config.currentContextName = value.flatMap { $0.isEmpty ? nil : $0 }
                    } else if key == "contexts" {
                        inContexts = true
                        if let value, value.hasPrefix("[") { inContexts = false } // flow style: not supported
                    }
                }
                continue
            }
            guard inContexts else { continue }

            var body = trimmed
            // Item keys sit 2 past the dash; the context's own fields are one level
            // deeper. Anything deeper still (extensions) is ignored.
            var keyIndent = indent
            if (body.hasPrefix("- ") || body == "-") && (itemIndent < 0 || indent == itemIndent) {
                flush()
                current = KubeContext(name: "")
                itemIndent = indent
                fieldIndent = -1
                body = String(body.dropFirst(body == "-" ? 1 : 2)).trimmingCharacters(in: .whitespaces)
                keyIndent = indent + 2
                if body.isEmpty { continue }
            }
            guard current != nil, indent > itemIndent || keyIndent == itemIndent + 2,
                  let (key, value) = keyValue(body) else { continue }
            if keyIndent == itemIndent + 2 {
                if key == "name" { current?.name = value ?? "" }
                continue
            }
            if fieldIndent < 0 { fieldIndent = keyIndent }
            guard keyIndent == fieldIndent else { continue }
            switch key {
            case "cluster": current?.cluster = value
            case "namespace": current?.namespace = value
            case "user": current?.user = value
            default: break
            }
        }
        flush()
        return config
    }

    /// `key: value` with optional quotes. Value is nil for `key:` alone.
    static func keyValue(_ text: String) -> (String, String?)? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let key = text[..<colon].trimmingCharacters(in: .whitespaces)
        var value = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if let hash = value.range(of: " #"), !value.hasPrefix("\""), !value.hasPrefix("'") {
            value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        if value.count >= 2, let first = value.first, let last = value.last, (first == "\"" && last == "\"") || (first == "'" && last == "'") {
            value = String(value.dropFirst().dropLast())
        }
        return (key, value.isEmpty ? nil : value)
    }
}

/// Which contexts the user marked as production (the notch turns red for them).
public enum KubeProduction {
    public static func isProduction(_ context: String?, marked: Set<String>) -> Bool {
        guard let context else { return false }
        return marked.contains(context)
    }

    /// Short label for the collapsed notch: "context · namespace", with long EKS/GKE
    /// context names cut to their last segment ("arn:aws:eks:...:cluster/prod" -> "prod").
    public static func shortLabel(_ context: KubeContext) -> String {
        "\(shortName(context.name)) · \(context.effectiveNamespace)"
    }

    /// The cluster part of a context name, which is the part that tells prod from UAT:
    /// - EKS `arn:aws:eks:region:account:cluster/prod-eks` -> `prod-eks`
    /// - GKE `gke_project_zone_cluster` -> `cluster`
    /// - Teleport `teleport.example.com-cluster` (proxy host, dash, cluster) -> `cluster`
    /// Anything else is returned as is.
    public static func shortName(_ name: String) -> String {
        if name.hasPrefix("arn:"), let last = name.split(separator: "/").last { return String(last) }
        if name.hasPrefix("gke_"), let last = name.split(separator: "_").last { return String(last) }
        if let dot = name.lastIndex(of: "."), !name.contains("/"), !name.contains(":") {
            // Host-like prefix: the part after the last dot starts with the TLD, then a dash.
            let tail = name[name.index(after: dot)...]
            if let dash = tail.firstIndex(of: "-") {
                let tld = tail[..<dash]
                let cluster = tail[tail.index(after: dash)...]
                if !cluster.isEmpty, (2...12).contains(tld.count), tld.allSatisfy(\.isLetter) {
                    return String(cluster)
                }
            }
        }
        return name
    }
}
