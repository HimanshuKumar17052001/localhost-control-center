import Foundation

public enum DockerClientError: Error, Equatable, LocalizedError {
    case invalidContainerID(String)
    /// Non-2xx reply. `message` is Docker's JSON `message` field when present.
    case api(statusCode: Int, message: String)
    case decoding(String)
    case transport(UnixHTTPError)

    public var errorDescription: String? {
        switch self {
        case .invalidContainerID(let id): return "Invalid container id: \(id.prefix(80))"
        case .api(let statusCode, let message): return "Docker API error \(statusCode): \(message)"
        case .decoding(let reason): return "Could not decode Docker response: \(reason)"
        case .transport(let error): return error.errorDescription
        }
    }
}

/// The parts of `GET /system/df` that add up to the space Docker uses.
public struct DockerDiskUsage: Decodable, Equatable, Sendable {
    struct Container: Decodable, Equatable, Sendable {
        var sizeRw: Int64?
        enum CodingKeys: String, CodingKey { case sizeRw = "SizeRw" }
    }

    struct Volume: Decodable, Equatable, Sendable {
        struct Usage: Decodable, Equatable, Sendable {
            var size: Int64?
            enum CodingKeys: String, CodingKey { case size = "Size" }
        }
        var usageData: Usage?
        enum CodingKeys: String, CodingKey { case usageData = "UsageData" }
    }

    struct BuildCache: Decodable, Equatable, Sendable {
        var size: Int64?
        var shared: Bool?
        enum CodingKeys: String, CodingKey {
            case size = "Size"
            case shared = "Shared"
        }
    }

    var layersSize: Int64?
    var containers: [Container]?
    var volumes: [Volume]?
    var buildCache: [BuildCache]?

    enum CodingKeys: String, CodingKey {
        case layersSize = "LayersSize"
        case containers = "Containers"
        case volumes = "Volumes"
        case buildCache = "BuildCache"
    }

    /// Image layers (counted once even when shared), writable layers, volumes and the
    /// build cache that is not shared with images. Sizes Docker could not compute
    /// (-1) count as 0.
    public var totalBytes: Int64 {
        let layers = max(layersSize ?? 0, 0)
        let writable = (containers ?? []).reduce(0) { $0 + max($1.sizeRw ?? 0, 0) }
        let volumeBytes = (volumes ?? []).reduce(0) { $0 + max($1.usageData?.size ?? 0, 0) }
        let cache = (buildCache ?? []).filter { $0.shared != true }.reduce(0) { $0 + max($1.size ?? 0, 0) }
        return layers + writable + volumeBytes + cache
    }
}

/// Small Docker Engine API client. Paths are unversioned so the engine picks
/// its own default API version (works across Docker Desktop, OrbStack, Colima).
public final class DockerClient: @unchecked Sendable {
    public let socketPath: String
    private let http: UnixHTTPClient
    /// Seconds Docker waits for a graceful stop before SIGKILL.
    public var stopGraceSeconds = 10

    public init(socketPath: String, timeout: TimeInterval = 5) {
        self.socketPath = socketPath
        self.http = UnixHTTPClient(socketPath: socketPath, timeout: timeout)
    }

    /// GET /_ping. Returns true when the engine answers "OK".
    public func ping() async throws -> Bool {
        let response = try await request("GET", "/_ping")
        return String(decoding: response.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "OK"
    }

    public func listContainers(all: Bool = true) async throws -> [DockerContainer] {
        let response = try await request("GET", "/containers/json?all=\(all ? "true" : "false")")
        return try decode([DockerContainer].self, from: response.body)
    }

    public func stats(id: String) async throws -> DockerStatsSample {
        let id = try DockerClient.validatedID(id)
        let response = try await request("GET", "/containers/\(id)/stats?stream=false&one-shot=true")
        return try decode(DockerStatsSample.self, from: response.body)
    }

    /// Why the container last stopped (`GET /containers/{id}/json`, only the State part).
    public func inspectExit(id: String, timeout: TimeInterval? = nil) async throws -> ContainerExit {
        let id = try DockerClient.validatedID(id)
        let response = try await request("GET", "/containers/\(id)/json", timeout: timeout)
        return try decode(ContainerInspectResponse.self, from: response.body).exit
    }

    /// What the container's details show (`GET /containers/{id}/json`).
    public func inspect(id: String) async throws -> ContainerDetails {
        let id = try DockerClient.validatedID(id)
        let response = try await request("GET", "/containers/\(id)/json")
        do {
            return try ContainerDetails.decode(response.body)
        } catch {
            throw DockerClientError.decoding(String(describing: error).prefix(300).description)
        }
    }

    /// Space Docker uses inside its disk image (`GET /system/df`): image layers,
    /// containers' writable layers, volumes and build cache. Docker computes it, so it
    /// can take seconds; asked only when the Disk section is open.
    public func diskUsage(timeout: TimeInterval? = 8) async throws -> DockerDiskUsage {
        let response = try await request("GET", "/system/df", timeout: timeout)
        return try decode(DockerDiskUsage.self, from: response.body)
    }

    public func restart(id: String) async throws {
        let id = try DockerClient.validatedID(id)
        _ = try await request("POST", "/containers/\(id)/restart?t=\(stopGraceSeconds)", timeout: slowTimeout)
    }

    public func stop(id: String) async throws {
        let id = try DockerClient.validatedID(id)
        // 304 means the container was already stopped; treat it as success.
        _ = try await request("POST", "/containers/\(id)/stop?t=\(stopGraceSeconds)", timeout: slowTimeout, accept: [304])
    }

    public func start(id: String) async throws {
        let id = try DockerClient.validatedID(id)
        _ = try await request("POST", "/containers/\(id)/start", timeout: slowTimeout, accept: [304])
    }

    /// Container ids must be 12 to 64 lowercase hex characters before they are put into a path.
    public static func isValidContainerID(_ id: String) -> Bool {
        (12...64).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }

    /// Extracts `message` from a Docker error body, falling back to the raw text.
    public static func errorMessage(from body: Data, statusCode: Int) -> String {
        struct ErrorBody: Decodable { var message: String? }
        if let decoded = try? JSONDecoder().decode(ErrorBody.self, from: body),
           let message = decoded.message, !message.isEmpty {
            return message
        }
        let text = String(decoding: body.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: statusCode) : text
    }

    private var slowTimeout: TimeInterval { TimeInterval(stopGraceSeconds) + 15 }

    private static func validatedID(_ id: String) throws -> String {
        guard isValidContainerID(id) else { throw DockerClientError.invalidContainerID(id) }
        return id
    }

    private func request(_ method: String, _ path: String, timeout: TimeInterval? = nil, accept: Set<Int> = []) async throws -> HTTPResponse {
        let response: HTTPResponse
        do {
            response = try await http.send(method: method, path: path, timeout: timeout)
        } catch let error as UnixHTTPError {
            throw DockerClientError.transport(error)
        }
        guard response.isSuccess || accept.contains(response.statusCode) else {
            throw DockerClientError.api(
                statusCode: response.statusCode,
                message: DockerClient.errorMessage(from: response.body, statusCode: response.statusCode)
            )
        }
        return response
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DockerClientError.decoding(String(describing: error).prefix(300).description)
        }
    }
}
