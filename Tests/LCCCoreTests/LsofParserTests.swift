import XCTest
@testable import LCCCore

final class LsofParserTests: XCTestCase {
    // Output shape of `lsof -nP -iTCP -sTCP:LISTEN +c 0 -FpcLn`.
    private let fixture = """
    p812
    cnode
    Lme
    f23
    n*:3000
    f24
    n[::1]:3000
    p4521
    cpostgres
    Lme
    f7
    n127.0.0.1:5432
    f8
    n[::1]:5432
    p991
    cMy\\x20Server
    Lroot
    f10
    n[::]:9000
    p1200
    cCode Helper
    Lme
    f5
    n[::1]:8080
    f6
    n0.0.0.0:8080

    """

    func testMergesIPv4AndIPv6ListenersPerProcessAndPort() {
        let ports = LsofParser.parse(fixture)
        XCTAssertEqual(ports.map(\.port), [3000, 5432, 8080, 9000])

        let node = ports[0]
        XCTAssertEqual(node.pid, 812)
        XCTAssertEqual(node.processName, "node")
        XCTAssertEqual(node.user, "me")
        XCTAssertEqual(node.addresses, ["*", "[::1]"])
        XCTAssertEqual(node.id, "812:3000")
        XCTAssertTrue(node.isExposedToNetwork)
        XCTAssertNil(node.commandLine)
    }

    func testAddressKindsAndExposure() {
        let ports = Dictionary(uniqueKeysWithValues: LsofParser.parse(fixture).map { ($0.port, $0) })

        XCTAssertEqual(ports[5432]?.addresses, ["127.0.0.1", "[::1]"])
        XCTAssertEqual(ports[5432]?.isExposedToNetwork, false)

        XCTAssertEqual(ports[8080]?.addresses, ["[::1]", "0.0.0.0"])
        XCTAssertEqual(ports[8080]?.isExposedToNetwork, true)

        XCTAssertEqual(ports[9000]?.addresses, ["[::]"])
        XCTAssertEqual(ports[9000]?.isExposedToNetwork, true)
        XCTAssertEqual(ports[9000]?.user, "root")
    }

    func testDecodesEscapedCommandNames() {
        let ports = LsofParser.parse(fixture)
        XCTAssertEqual(ports.first(where: { $0.port == 9000 })?.processName, "My Server")
        XCTAssertEqual(ports.first(where: { $0.port == 8080 })?.processName, "Code Helper")

        XCTAssertEqual(LsofParser.decodeEscapes("a\\x20b\\x09c"), "a b\tc")
        XCTAssertEqual(LsofParser.decodeEscapes("caf\\xc3\\xa9"), "café")
        XCTAssertEqual(LsofParser.decodeEscapes("trailing\\x2"), "trailing\\x2")
        XCTAssertEqual(LsofParser.decodeEscapes("not\\xzz"), "not\\xzz")
        XCTAssertEqual(LsofParser.decodeEscapes("plain"), "plain")
    }

    func testMultipleProcessesOnSamePortAndMultiplePortsPerProcess() {
        let output = """
        p300
        cnginx
        f6
        n*:80
        f7
        n*:443
        p200
        cnginx
        f6
        n*:80
        """
        let ports = LsofParser.parse(output)
        XCTAssertEqual(ports.map(\.id), ["200:80", "300:80", "300:443"])
    }

    func testEmptyInput() {
        XCTAssertEqual(LsofParser.parse(""), [])
        XCTAssertEqual(LsofParser.parse("\n\n"), [])
    }

    func testIgnoresGarbageAndUnknownFields() {
        let output = """
        n*:1111
        garbage line
        p42
        cserver
        tIPv4
        PTCP
        TST=LISTEN
        f3
        nnot-a-socket
        n*:abc
        n*:0
        n*:70000
        n:8000
        n*:4242
        pxyz
        n*:5555
        """
        let ports = LsofParser.parse(output)
        XCTAssertEqual(ports.count, 1)
        XCTAssertEqual(ports.first?.pid, 42)
        XCTAssertEqual(ports.first?.port, 4242)
        XCTAssertEqual(ports.first?.processName, "server")
    }

    func testHandlesCRLFLineEndings() {
        let ports = LsofParser.parse("p7\r\ncredis-server\r\nf6\r\nn127.0.0.1:6379\r\n")
        XCTAssertEqual(ports.first?.port, 6379)
        XCTAssertEqual(ports.first?.processName, "redis-server")
    }

    func testParseName() {
        XCTAssertEqual(LsofParser.parseName("*:3000")?.host, "*")
        XCTAssertEqual(LsofParser.parseName("*:3000")?.port, 3000)
        XCTAssertEqual(LsofParser.parseName("127.0.0.1:5432")?.host, "127.0.0.1")
        XCTAssertEqual(LsofParser.parseName("[::1]:8080")?.host, "[::1]")
        XCTAssertEqual(LsofParser.parseName("[::1]:8080")?.port, 8080)
        XCTAssertEqual(LsofParser.parseName("[::]:9000")?.host, "[::]")
        XCTAssertEqual(LsofParser.parseName("[fe80::1%lo0]:631")?.host, "[fe80::1%lo0]")
        XCTAssertEqual(LsofParser.parseName("127.0.0.1:5432->127.0.0.1:60000")?.port, 5432)
        XCTAssertEqual(LsofParser.parseName("*:22 (LISTEN)")?.port, 22)
        XCTAssertNil(LsofParser.parseName("no-port"))
        XCTAssertNil(LsofParser.parseName("*:"))
    }

    func testWildcardAddresses() {
        XCTAssertTrue(ListeningPort.isWildcardAddress("*"))
        XCTAssertTrue(ListeningPort.isWildcardAddress("0.0.0.0"))
        XCTAssertTrue(ListeningPort.isWildcardAddress("[::]"))
        XCTAssertFalse(ListeningPort.isWildcardAddress("127.0.0.1"))
        XCTAssertFalse(ListeningPort.isWildcardAddress("[::1]"))
        XCTAssertFalse(ListeningPort.isWildcardAddress("192.168.1.20"))
    }
}
