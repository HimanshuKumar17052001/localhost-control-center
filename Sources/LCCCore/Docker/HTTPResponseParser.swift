import Foundation

/// Response headers with case-insensitive lookup. Order and duplicates are kept.
public struct HTTPHeaders: Sendable, Equatable {
    public private(set) var fields: [(name: String, value: String)]

    public init(_ fields: [(name: String, value: String)] = []) {
        self.fields = fields
    }

    /// First value for `name`, compared case-insensitively.
    public subscript(name: String) -> String? {
        let lowered = name.lowercased()
        return fields.first(where: { $0.name.lowercased() == lowered })?.value
    }

    public static func == (lhs: HTTPHeaders, rhs: HTTPHeaders) -> Bool {
        lhs.fields.count == rhs.fields.count
            && zip(lhs.fields, rhs.fields).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    public var reasonPhrase: String
    public var headers: HTTPHeaders
    public var body: Data

    public init(statusCode: Int, reasonPhrase: String = "", headers: HTTPHeaders = HTTPHeaders(), body: Data = Data()) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.headers = headers
        self.body = body
    }

    public var isSuccess: Bool { (200..<300).contains(statusCode) }
}

public enum HTTPParseError: Error, Equatable, LocalizedError {
    case incompleteHeaders
    case invalidStatusLine(String)
    case truncatedBody(expected: Int, received: Int)
    case invalidChunk(String)

    public var errorDescription: String? {
        switch self {
        case .incompleteHeaders: return "HTTP response ended before the headers were complete"
        case .invalidStatusLine(let line): return "Invalid HTTP status line: \(line)"
        case .truncatedBody(let expected, let received): return "HTTP body truncated: expected \(expected) bytes, got \(received)"
        case .invalidChunk(let reason): return "Invalid chunked HTTP body: \(reason)"
        }
    }
}

/// Parses a complete HTTP/1.x response read from a connection that the server
/// closed (`Connection: close`).
public enum HTTPResponseParser {
    private static let crlf = Data([0x0D, 0x0A])
    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A])

    public static func parse(_ data: Data) throws -> HTTPResponse {
        let bytes = Data(data) // rebase indices to 0
        guard let headerEnd = bytes.range(of: headerTerminator) else {
            throw HTTPParseError.incompleteHeaders
        }

        let headerText = String(decoding: bytes[..<headerEnd.lowerBound], as: UTF8.self)
        var lines = headerText.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst()
        let (statusCode, reason) = try parseStatusLine(statusLine)

        var fields: [(name: String, value: String)] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            fields.append((name, value))
        }
        let headers = HTTPHeaders(fields)

        let rest = bytes[headerEnd.upperBound...]
        let body: Data

        if (100..<200).contains(statusCode) || statusCode == 204 || statusCode == 304 {
            body = Data()
        } else if let encoding = headers["Transfer-Encoding"], encoding.lowercased().contains("chunked") {
            body = try decodeChunked(Data(rest))
        } else if let lengthText = headers["Content-Length"], let length = Int(lengthText), length >= 0 {
            guard rest.count >= length else {
                throw HTTPParseError.truncatedBody(expected: length, received: rest.count)
            }
            body = Data(rest.prefix(length))
        } else {
            body = Data(rest)
        }

        return HTTPResponse(statusCode: statusCode, reasonPhrase: reason, headers: headers, body: body)
    }

    static func parseStatusLine(_ line: String) throws -> (Int, String) {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2,
              parts[0].hasPrefix("HTTP/"),
              parts[1].count == 3,
              let code = Int(parts[1]) else {
            throw HTTPParseError.invalidStatusLine(String(line.prefix(80)))
        }
        return (code, parts.count == 3 ? String(parts[2]) : "")
    }

    /// Decodes a chunked body. Chunk extensions (`;name=value`) and trailers are ignored.
    public static func decodeChunked(_ data: Data) throws -> Data {
        let bytes = Data(data)
        var output = Data()
        var cursor = bytes.startIndex

        while true {
            guard let lineEnd = bytes.range(of: crlf, in: cursor..<bytes.endIndex) else {
                throw HTTPParseError.invalidChunk("missing chunk size line")
            }
            let sizeLine = String(decoding: bytes[cursor..<lineEnd.lowerBound], as: UTF8.self)
            let sizeText = sizeLine.split(separator: ";", maxSplits: 1).first.map {
                $0.trimmingCharacters(in: .whitespaces)
            } ?? ""
            guard !sizeText.isEmpty, let size = Int(sizeText, radix: 16), size >= 0 else {
                throw HTTPParseError.invalidChunk("bad chunk size '\(sizeLine.prefix(20))'")
            }
            cursor = lineEnd.upperBound

            if size == 0 {
                // Trailer section follows; nothing in it is needed.
                return output
            }

            guard bytes.distance(from: cursor, to: bytes.endIndex) >= size + 2 else {
                throw HTTPParseError.invalidChunk("chunk of \(size) bytes is truncated")
            }
            let chunkEnd = bytes.index(cursor, offsetBy: size)
            output.append(bytes[cursor..<chunkEnd])
            guard bytes[chunkEnd..<bytes.index(chunkEnd, offsetBy: 2)] == crlf else {
                throw HTTPParseError.invalidChunk("chunk not terminated by CRLF")
            }
            cursor = bytes.index(chunkEnd, offsetBy: 2)
        }
    }
}
