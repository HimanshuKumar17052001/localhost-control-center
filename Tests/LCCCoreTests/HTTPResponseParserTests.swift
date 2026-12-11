import XCTest
@testable import LCCCore

final class HTTPResponseParserTests: XCTestCase {
    private func raw(_ text: String) -> Data { Data(text.utf8) }

    func testContentLengthBody() throws {
        let body = #"[{"Id":"abc"}]"#
        let response = try HTTPResponseParser.parse(raw(
            "HTTP/1.1 200 OK\r\nApi-Version: 1.47\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        ))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.reasonPhrase, "OK")
        XCTAssertTrue(response.isSuccess)
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), body)
    }

    func testHeaderLookupIsCaseInsensitive() throws {
        let response = try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Docker-Thing:  spaced  \r\nContent-Length: 0\r\n\r\n"))
        XCTAssertEqual(response.headers["content-type"], "application/json")
        XCTAssertEqual(response.headers["CONTENT-TYPE"], "application/json")
        XCTAssertEqual(response.headers["x-docker-thing"], "spaced")
        XCTAssertNil(response.headers["missing"])
    }

    func testIgnoresBytesBeyondContentLength() throws {
        let response = try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOKextra"))
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "OK")
    }

    func testChunkedBodyWithMultipleChunksExtensionsAndTrailers() throws {
        let text = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
            + "5\r\nhello\r\n"
            + "7;name=value\r\n, world\r\n"
            + "A\r\n0123456789\r\n"
            + "0\r\nX-Trailer: done\r\n\r\n"
        let response = try HTTPResponseParser.parse(raw(text))
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "hello, world0123456789")
    }

    func testChunkedBodyContainingCRLFInData() throws {
        let response = try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\ntransfer-encoding: Chunked\r\n\r\n4\r\na\r\nb\r\n0\r\n\r\n"))
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "a\r\nb")
    }

    func testNotFoundWithDockerJSONMessage() throws {
        let body = #"{"message":"No such container: deadbeef"}"#
        let response = try HTTPResponseParser.parse(raw(
            "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        ))
        XCTAssertEqual(response.statusCode, 404)
        XCTAssertFalse(response.isSuccess)
        XCTAssertEqual(DockerClient.errorMessage(from: response.body, statusCode: 404), "No such container: deadbeef")
    }

    func testErrorMessageFallsBackToTextOrStatus() {
        XCTAssertEqual(DockerClient.errorMessage(from: Data("page not found\n".utf8), statusCode: 404), "page not found")
        XCTAssertEqual(DockerClient.errorMessage(from: Data(), statusCode: 500), HTTPURLResponse.localizedString(forStatusCode: 500))
    }

    func testBodyUntilEOFWithoutLength() throws {
        let response = try HTTPResponseParser.parse(raw("HTTP/1.0 200 OK\r\nServer: test\r\n\r\nOK"))
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "OK")
    }

    func testNoContentHasEmptyBody() throws {
        let response = try HTTPResponseParser.parse(raw("HTTP/1.1 204 No Content\r\nServer: Docker\r\n\r\n"))
        XCTAssertEqual(response.statusCode, 204)
        XCTAssertTrue(response.body.isEmpty)
    }

    func testTruncatedInputThrows() {
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw(""))) {
            XCTAssertEqual($0 as? HTTPParseError, .incompleteHeaders)
        }
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n"))) {
            XCTAssertEqual($0 as? HTTPParseError, .incompleteHeaders)
        }
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort"))) {
            XCTAssertEqual($0 as? HTTPParseError, .truncatedBody(expected: 10, received: 5))
        }
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10\r\nonly a few"))) {
            guard case .invalidChunk = $0 as? HTTPParseError else { return XCTFail("expected invalidChunk, got \($0)") }
        }
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n"))) {
            guard case .invalidChunk = $0 as? HTTPParseError else { return XCTFail("expected invalidChunk, got \($0)") }
        }
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n"))) {
            guard case .invalidChunk = $0 as? HTTPParseError else { return XCTFail("expected invalidChunk, got \($0)") }
        }
    }

    func testInvalidStatusLineThrows() {
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("garbage\r\n\r\n"))) {
            guard case .invalidStatusLine = $0 as? HTTPParseError else { return XCTFail("expected invalidStatusLine") }
        }
        XCTAssertThrowsError(try HTTPResponseParser.parse(raw("HTTP/1.1 2000 OK\r\n\r\n")))
    }

    func testParsesSlicedData() throws {
        let full = raw("XXHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi")
        let response = try HTTPResponseParser.parse(full.dropFirst(2))
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "hi")
    }
}

final class UnixHTTPClientTests: XCTestCase {
    func testBuildsGetRequestWithoutBodyHeaders() throws {
        let request = try UnixHTTPClient.buildRequest(method: "GET", path: "/containers/json?all=true")
        XCTAssertTrue(request.hasPrefix("GET /containers/json?all=true HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("\r\nHost: docker\r\n"))
        XCTAssertTrue(request.contains("\r\nConnection: close\r\n"))
        XCTAssertFalse(request.contains("Content-Length"))
        XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
    }

    func testPostSendsZeroContentLength() throws {
        let request = try UnixHTTPClient.buildRequest(method: "POST", path: "/containers/abc/restart")
        XCTAssertTrue(request.hasPrefix("POST /containers/abc/restart HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("\r\nContent-Length: 0\r\n"))
    }

    func testRejectsHeaderInjectionAndUnknownMethods() {
        XCTAssertThrowsError(try UnixHTTPClient.buildRequest(method: "GET", path: "/x\r\nEvil: 1"))
        XCTAssertThrowsError(try UnixHTTPClient.buildRequest(method: "GET", path: "/a b"))
        XCTAssertThrowsError(try UnixHTTPClient.buildRequest(method: "GET", path: "relative"))
        XCTAssertThrowsError(try UnixHTTPClient.buildRequest(method: "GET", path: "/caf\u{e9}"))
        XCTAssertThrowsError(try UnixHTTPClient.buildRequest(method: "BREW", path: "/"))
    }

    func testMissingSocketFailsGracefully() async throws {
        let client = UnixHTTPClient(socketPath: "/tmp/lcc-missing-\(UUID().uuidString.prefix(8)).sock", timeout: 1)
        do {
            _ = try await client.send(method: "GET", path: "/_ping")
            XCTFail("expected an error")
        } catch let error as UnixHTTPError {
            // ENOENT normally; sandboxes may report EPERM instead.
            switch error {
            case .socketNotFound, .permissionDenied: break
            default: XCTFail("unexpected error \(error)")
            }
        }
    }

    func testOverlongSocketPathIsRejected() {
        let path = "/tmp/" + String(repeating: "x", count: 200) + ".sock"
        XCTAssertThrowsError(try UnixHTTPClient(socketPath: path).sendBlocking(method: "GET", path: "/_ping")) {
            XCTAssertEqual($0 as? UnixHTTPError, .pathTooLong(path))
        }
    }
}
