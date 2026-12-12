import XCTest
@testable import LCCCore

final class AWSAccountTests: XCTestCase {
    func testDecodesCurrentFormatKeyIDs() {
        // Published example (Tal Be'ery, "A short note on AWS KEY ID").
        XCTAssertEqual(AWSAccount.accountID(fromAccessKeyID: "ASIAY34FZKBOKMUTVV7A"), "609629065308")
    }

    func testRejectsOldFormatAndMalformedKeys() {
        // AWS documentation example: old format, no account inside.
        XCTAssertNil(AWSAccount.accountID(fromAccessKeyID: "AKIAIOSFODNN7EXAMPLE"))
        XCTAssertNil(AWSAccount.accountID(fromAccessKeyID: "AKIA123"))
        XCTAssertNil(AWSAccount.accountID(fromAccessKeyID: "XXXXY34FZKBOKMUTVV7A"))
        XCTAssertNil(AWSAccount.accountID(fromAccessKeyID: "ASIAY34FZKBOKMUTVV7!"))
    }

    func testARNAndGrouping() {
        XCTAssertEqual(AWSAccount.accountID(fromARN: "arn:aws:iam::999988887777:role/team/Ops"), "999988887777")
        XCTAssertNil(AWSAccount.accountID(fromARN: "arn:aws:s3:::bucket"))
        XCTAssertEqual(AWSAccount.grouped("609629065308"), "6096 2906 5308")
    }
}
