import XCTest
@testable import LCCCore

final class AWSSessionTests: XCTestCase {
    private let config = """
    [default]
    region = eu-west-1

    [profile dev]
    region = ap-south-1
    sso_session = corp
    sso_account_id = 123
    sso_role_name = Admin

    [profile legacy]
    sso_start_url = https://legacy.awsapps.com/start/
    sso_region = us-east-1

    [profile ops]
    role_arn = arn:aws:iam::999:role/team/Ops
    source_profile = default

    [sso-session corp]
    sso_start_url = https://corp.awsapps.com/start
    """

    private let credentials = """
    [default]
    aws_access_key_id = ASIAY34FZKBOKMUTVV7A
    aws_secret_access_key = x

    [temp]
    aws_access_key_id = ASIA...
    aws_secret_access_key = x
    aws_session_token = y
    x_security_token_expires = 2026-12-12T10:00:00Z
    """

    func testParsesProfilesAndSessions() {
        let profiles = AWSConfigParser.parseConfig(config)
        XCTAssertEqual(profiles["dev"]?.ssoStartURL, "https://corp.awsapps.com/start")
        XCTAssertEqual(profiles["legacy"]?.ssoStartURL, "https://legacy.awsapps.com/start/")
        XCTAssertEqual(profiles["ops"]?.roleARN, "arn:aws:iam::999:role/team/Ops")
        XCTAssertNotNil(profiles["default"])
    }

    func testCredentialsKeepNoSecrets() {
        let entries = AWSConfigParser.parseCredentials(credentials)
        XCTAssertEqual(entries["default"], AWSCredentialsEntry(hasSessionToken: false, expiresAt: nil, accountID: "609629065308"))
        XCTAssertNil(entries["temp"]?.accountID, "ASIA... placeholder is not a real key ID")
        XCTAssertEqual(entries["temp"]?.hasSessionToken, true)
        XCTAssertEqual(entries["temp"]?.expiresAt, AWSConfigParser.parseDate("2026-12-12T10:00:00Z"))
    }

    func testCacheFiles() throws {
        let token = try XCTUnwrap(AWSConfigParser.parseSSOToken(Data(#"{"startUrl":"https://corp.awsapps.com/start","accessToken":"t","expiresAt":"2026-12-12T09:00:00UTC"}"#.utf8)))
        XCTAssertEqual(token.expiresAt, AWSConfigParser.parseDate("2026-12-12T09:00:00Z"))
        let role = try XCTUnwrap(AWSConfigParser.parseCachedRole(Data(#"{"Credentials":{"AccessKeyId":"a","Expiration":"2026-12-12T08:30:00+00:00"},"AssumedRoleUser":{"Arn":"arn:aws:sts::999:assumed-role/Ops/botocore-session-1"}}"#.utf8)))
        XCTAssertEqual(role.assumedRoleARN, "arn:aws:sts::999:assumed-role/Ops/botocore-session-1")
        XCTAssertNil(AWSConfigParser.parseSSOToken(Data("{}".utf8)))
    }

    func testResolvesStatusPerProfileKind() {
        let profiles = AWSConfigParser.parseConfig(config)
        let entries = AWSConfigParser.parseCredentials(credentials)
        let soon = Date(timeIntervalSince1970: 2_000_000_000)
        let tokens = [AWSSSOToken(startURL: "https://corp.awsapps.com/start/", expiresAt: soon)]
        let roles = [AWSCachedRole(assumedRoleARN: "arn:aws:sts::999:assumed-role/Ops/s", expiresAt: soon)]

        func status(_ name: String) -> AWSSessionStatus? {
            AWSSessionResolver.status(profile: name, config: profiles, credentials: entries, ssoTokens: tokens, cachedRoles: roles)
        }
        XCTAssertEqual(status("dev"), AWSSessionStatus(profile: "dev", kind: .sso, expiresAt: soon, accountID: "123", region: "ap-south-1"))
        XCTAssertEqual(status("legacy")?.expiresAt, .distantPast, "no token means logged out")
        XCTAssertEqual(status("ops"), AWSSessionStatus(profile: "ops", kind: .assumedRole, expiresAt: soon, accountID: nil, region: "eu-west-1", roleName: "Ops"))
        XCTAssertEqual(status("temp")?.kind, .sessionKeys)
        XCTAssertEqual(status("default")?.kind, .staticKeys)
        XCTAssertEqual(status("default")?.accountLine, "account 6096 2906 5308 · eu-west-1")
        XCTAssertFalse(status("default")?.isTemporary ?? true)
        XCTAssertTrue(status("dev")?.isTemporary ?? false)
        XCTAssertNil(status("missing"))
        XCTAssertEqual(status("dev")?.loginCommand, "aws sso login --profile dev")
    }

    func testRemainingLabel() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(AWSSessionStatus(profile: "p", kind: .sso, expiresAt: now.addingTimeInterval(4 * 60 + 1)).remainingLabel(now: now), "5m left")
        XCTAssertEqual(AWSSessionStatus(profile: "p", kind: .sso, expiresAt: now.addingTimeInterval(3900)).remainingLabel(now: now), "1h 5m left")
        XCTAssertEqual(AWSSessionStatus(profile: "p", kind: .sso, expiresAt: now).remainingLabel(now: now), "expired")
        XCTAssertNil(AWSSessionStatus(profile: "p", kind: .staticKeys).remainingLabel(now: now))
    }
}
