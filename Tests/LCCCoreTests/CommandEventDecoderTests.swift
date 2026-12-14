import XCTest
@testable import LCCCore

final class CommandEventDecoderTests: XCTestCase {
    func testDecodesValidLine() throws {
        let line = #"{"type":"command_finished","command":"npm test","exit_code":0,"duration":134.25,"cwd":"/Users/me/app","term_program":"iTerm.app","shell_pid":4242,"finished_at":1733900000.5}"# + "\n"
        let event = try XCTUnwrap(CommandEventDecoder.decode(line: line))
        XCTAssertEqual(event.type, "command_finished")
        XCTAssertEqual(event.command, "npm test")
        XCTAssertEqual(event.exitCode, 0)
        XCTAssertTrue(event.succeeded)
        XCTAssertEqual(event.durationSeconds, 134.25)
        XCTAssertEqual(event.cwd, "/Users/me/app")
        XCTAssertEqual(event.termProgram, "iTerm.app")
        XCTAssertEqual(event.shellPID, 4242)
        XCTAssertEqual(event.finishedAt.timeIntervalSince1970, 1_733_900_000.5, accuracy: 0.0001)
    }

    func testOptionalFieldsMayBeNullOrMissing() throws {
        let event = try XCTUnwrap(CommandEventDecoder.decode(
            line: #"{"type":"command_finished","command":"make","exit_code":2,"duration":11,"term_program":null,"finished_at":1733900000.123456789}"#
        ))
        XCTAssertNil(event.cwd)
        XCTAssertNil(event.termProgram)
        XCTAssertNil(event.shellPID)
        XCTAssertFalse(event.succeeded)
        XCTAssertEqual(event.exitCode, 2)
    }

    func testMalformedLinesReturnNil() {
        XCTAssertNil(CommandEventDecoder.decode(line: ""))
        XCTAssertNil(CommandEventDecoder.decode(line: "   \n"))
        XCTAssertNil(CommandEventDecoder.decode(line: "not json"))
        XCTAssertNil(CommandEventDecoder.decode(line: #"{"type":"command_finished","command":"x""#))
        XCTAssertNil(CommandEventDecoder.decode(line: "[1,2,3]"))
        XCTAssertNil(CommandEventDecoder.decode(line: #"{"type":"command_finished","command":"x","duration":1,"finished_at":1}"#), "missing exit_code")
        XCTAssertNil(CommandEventDecoder.decode(line: #"{"type":"command_finished","command":"x","exit_code":"1","duration":1,"finished_at":1}"#), "wrong type")
        XCTAssertNil(CommandEventDecoder.decode(line: #"{"type":"command_finished","command":"x","exit_code":1,"duration":-3,"finished_at":1}"#), "negative duration")
    }

    func testUnknownTypeReturnsNil() {
        XCTAssertNil(CommandEventDecoder.decode(line: #"{"type":"agent_status","command":"x","exit_code":0,"duration":1,"finished_at":1}"#))
    }

    func testOversizeLineReturnsNil() {
        let command = String(repeating: "a", count: 70_000)
        let line = #"{"type":"command_finished","command":""# + command + #"","exit_code":0,"duration":1,"finished_at":1}"#
        XCTAssertGreaterThan(line.utf8.count, CommandEventDecoder.maxLineBytes)
        XCTAssertNil(CommandEventDecoder.decode(line: line))
    }

    func testLongCommandIsTruncated() throws {
        let command = String(repeating: "x", count: 3_000)
        let line = #"{"type":"command_finished","command":""# + command + #"","exit_code":0,"duration":1,"finished_at":1}"#
        let event = try XCTUnwrap(CommandEventDecoder.decode(line: line))
        XCTAssertEqual(event.command.count, CommandEventDecoder.maxCommandLength)
    }

    func testCommandWithQuotesNewlinesAndUnicode() throws {
        let line = #"{"type":"command_finished","command":"echo \"hi\" \\ there\nsecond\tline ✓ \u00e9 日本","exit_code":1,"duration":12.5,"finished_at":1733900000}"#
        let event = try XCTUnwrap(CommandEventDecoder.decode(line: line))
        XCTAssertEqual(event.command, "echo \"hi\" \\ there\nsecond\tline ✓ é 日本")
    }

    func testEncodeRoundTripUsesWireKeys() throws {
        let original = CommandEvent(
            command: "cargo build --release",
            exitCode: 101,
            durationSeconds: 75.5,
            cwd: "/Users/me/rust",
            termProgram: "Apple_Terminal",
            shellPID: 77,
            finishedAt: Date(timeIntervalSince1970: 1_733_900_123)
        )
        let data = try JSONEncoder().encode(original)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["type", "command", "exit_code", "duration", "cwd", "term_program", "shell_pid", "finished_at"])

        let decoded = try XCTUnwrap(CommandEventDecoder.decode(data: data))
        XCTAssertEqual(decoded.command, original.command)
        XCTAssertEqual(decoded.exitCode, 101)
        XCTAssertEqual(decoded.durationSeconds, 75.5)
        XCTAssertEqual(decoded.cwd, original.cwd)
        XCTAssertEqual(decoded.termProgram, original.termProgram)
        XCTAssertEqual(decoded.shellPID, 77)
        XCTAssertEqual(decoded.finishedAt, original.finishedAt)
        XCTAssertNotEqual(decoded.id, original.id, "ids are local and not transmitted")
        XCTAssertFalse(decoded.quick)
    }

    /// `quick` marks a short failure the hook sent only because it may be a port clash.
    /// Older hooks never send it; it is written only when true.
    func testQuickFlag() throws {
        let line = #"{"type":"command_finished","command":"npm run dev","exit_code":1,"duration":0.4,"finished_at":1750000000,"quick":true}"#
        XCTAssertEqual(CommandEventDecoder.decode(line: line)?.quick, true)
        XCTAssertEqual(CommandEventDecoder.decode(line: line.replacingOccurrences(of: #","quick":true"#, with: ""))?.quick, false)
        XCTAssertEqual(CommandEventDecoder.decode(line: line.replacingOccurrences(of: "true", with: "\"yes\""))?.quick, false)

        let prodLine = #"{"type":"command_finished","command":"kubectl delete pod x","exit_code":0,"duration":0.2,"finished_at":1750000000,"quick":true,"prod_context":"prod-eks"}"#
        XCTAssertEqual(CommandEventDecoder.decode(line: prodLine)?.prodContext, "prod-eks")
        XCTAssertNil(CommandEventDecoder.decode(line: prodLine.replacingOccurrences(of: "prod-eks", with: ""))?.prodContext)
        XCTAssertNil(CommandEventDecoder.decode(line: line)?.prodContext)
        XCTAssertEqual(CommandEventDecoder.decode(line: line)?.clusterChange, false)
        let clusterLine = #"{"type":"command_finished","command":"k delete pod x","exit_code":0,"duration":12,"cluster_change":true}"#
        XCTAssertEqual(CommandEventDecoder.decode(line: clusterLine)?.clusterChange, true)
        let change = CommandEvent(command: "k delete pod x", exitCode: 0, durationSeconds: 12, clusterChange: true)
        XCTAssertEqual(CommandEventDecoder.decode(data: try JSONEncoder().encode(change))?.clusterChange, true)
        let prod = CommandEvent(command: "kubectl delete pod x", exitCode: 0, durationSeconds: 0.2, quick: true, prodContext: "prod-eks")
        XCTAssertEqual(CommandEventDecoder.decode(data: try JSONEncoder().encode(prod))?.prodContext, "prod-eks")

        let quick = CommandEvent(command: "flask run", exitCode: 1, durationSeconds: 0.3, quick: true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(quick)) as? [String: Any])
        XCTAssertEqual(object["quick"] as? Bool, true)
        XCTAssertEqual(CommandEventDecoder.decode(data: try JSONEncoder().encode(quick))?.quick, true)
    }
}
