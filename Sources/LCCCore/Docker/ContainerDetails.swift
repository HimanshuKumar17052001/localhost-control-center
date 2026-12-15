import Foundation

/// What the details of one container show, from `GET /containers/{id}/json`.
public struct ContainerDetails: Hashable, Sendable {
    public var id: String
    /// Without Docker's leading slash.
    public var name: String
    public var image: String?
    /// The entrypoint and its arguments, as Docker runs them.
    public var command: String?
    public var created: Date?
    /// Nil when it never started.
    public var startedAt: Date?
    /// Nil while it has not stopped since it started.
    public var finishedAt: Date?
    /// Docker's state: running, exited, paused, restarting, created, dead.
    public var state: String?
    /// healthy, unhealthy or starting; nil without a health check.
    public var health: String?
    public var restartCount: Int?
    public var exitCode: Int?
    public var oomKilled: Bool
    /// no, always, unless-stopped or on-failure.
    public var restartPolicy: String?

    public init(id: String, name: String, image: String? = nil, command: String? = nil, created: Date? = nil,
                startedAt: Date? = nil, finishedAt: Date? = nil, state: String? = nil, health: String? = nil,
                restartCount: Int? = nil, exitCode: Int? = nil, oomKilled: Bool = false, restartPolicy: String? = nil) {
        self.id = id
        self.name = name
        self.image = image
        self.command = command
        self.created = created
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.state = state
        self.health = health
        self.restartCount = restartCount
        self.exitCode = exitCode
        self.oomKilled = oomKilled
        self.restartPolicy = restartPolicy
    }

    /// Decodes Docker's inspect response.
    public static func decode(_ data: Data) throws -> ContainerDetails {
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        let command = ([raw.path] + (raw.args ?? []).map { Optional($0) })
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let finished = DockerDate.parse(raw.state?.finishedAt)
        let started = DockerDate.parse(raw.state?.startedAt)
        return ContainerDetails(
            id: raw.id ?? "",
            name: (raw.name ?? "").hasPrefix("/") ? String((raw.name ?? "").dropFirst()) : (raw.name ?? ""),
            image: raw.config?.image,
            command: command.isEmpty ? nil : command,
            created: DockerDate.parse(raw.created),
            startedAt: started,
            // Docker keeps the last stop time after a restart; it only counts while stopped.
            finishedAt: raw.state?.running == true ? nil : finished,
            state: raw.state?.status,
            health: raw.state?.health?.status,
            restartCount: raw.restartCount,
            exitCode: raw.state?.exitCode,
            oomKilled: raw.state?.oomKilled ?? false,
            restartPolicy: raw.hostConfig?.restartPolicy?.name.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private struct Raw: Decodable {
        var id: String?
        var name: String?
        var created: String?
        var path: String?
        var args: [String]?
        var state: State?
        var restartCount: Int?
        var config: Config?
        var hostConfig: HostConfig?

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", created = "Created", path = "Path", args = "Args"
            case state = "State", restartCount = "RestartCount", config = "Config", hostConfig = "HostConfig"
        }

        struct State: Decodable {
            var status: String?
            var running: Bool?
            var startedAt: String?
            var finishedAt: String?
            var exitCode: Int?
            var oomKilled: Bool?
            var health: Health?

            enum CodingKeys: String, CodingKey {
                case status = "Status", running = "Running", startedAt = "StartedAt", finishedAt = "FinishedAt"
                case exitCode = "ExitCode", oomKilled = "OOMKilled", health = "Health"
            }
        }

        struct Health: Decodable {
            var status: String?
            enum CodingKeys: String, CodingKey { case status = "Status" }
        }

        struct Config: Decodable {
            var image: String?
            enum CodingKeys: String, CodingKey { case image = "Image" }
        }

        struct HostConfig: Decodable {
            var restartPolicy: RestartPolicy?
            enum CodingKeys: String, CodingKey { case restartPolicy = "RestartPolicy" }
        }

        struct RestartPolicy: Decodable {
            var name: String?
            enum CodingKeys: String, CodingKey { case name = "Name" }
        }
    }
}

/// Docker's timestamps: RFC 3339 with up to nanoseconds ("2026-12-14T10:00:00.123456789Z").
/// Its zero time ("0001-01-01T00:00:00Z") means never.
public enum DockerDate {
    public static func parse(_ text: String?) -> Date? {
        guard var text, !text.isEmpty else { return nil }
        // ISO8601DateFormatter takes at most milliseconds, so the fraction goes.
        if let dot = text.firstIndex(of: "."),
           let end = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            text.removeSubrange(dot..<end)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: text), date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }
}

/// The app that runs the Docker engine behind a socket, to open from a container row.
public struct DockerApp: Hashable, Sendable {
    public var name: String
    public var bundleIdentifier: String
    /// The app that draws the window, when it is not the app itself. Docker.app runs in
    /// the background (com.docker.backend), so opening it again while it runs shows
    /// nothing; its Dashboard belongs to the "Docker Desktop" app inside it.
    public var windowBundleIdentifier: String?

    public init(name: String, bundleIdentifier: String, windowBundleIdentifier: String? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.windowBundleIdentifier = windowBundleIdentifier
    }

    public static let dockerDesktop = DockerApp(name: "Docker Desktop", bundleIdentifier: "com.docker.docker",
                                                windowBundleIdentifier: "com.electron.dockerdesktop")
    public static let orbStack = DockerApp(name: "OrbStack", bundleIdentifier: "dev.kdrag0n.MacVirt")
    public static let rancherDesktop = DockerApp(name: "Rancher Desktop", bundleIdentifier: "io.rancherdesktop.app")

    /// The app behind the socket the app connected to. `resolvedPath` is where the
    /// socket path leads after symlinks (/var/run/docker.sock usually points into one
    /// of the runtimes). Nil for Colima and engines without an app.
    public static func behind(source: DockerSocketCandidate.Source, path: String, resolvedPath: String? = nil) -> DockerApp? {
        switch source {
        case .dockerDesktop: return .dockerDesktop
        case .orbStack: return .orbStack
        case .rancherDesktop: return .rancherDesktop
        case .colima: return nil
        case .system, .override, .dockerHost:
            for candidate in [resolvedPath, path].compactMap({ $0 }) {
                if candidate.contains("/.orbstack/") { return .orbStack }
                if candidate.contains("/.colima/") { return nil }
                if candidate.contains("/.rd/") { return .rancherDesktop }
                if candidate.contains("/.docker/") || candidate.contains("Docker.app") { return .dockerDesktop }
            }
            return nil
        }
    }
}
