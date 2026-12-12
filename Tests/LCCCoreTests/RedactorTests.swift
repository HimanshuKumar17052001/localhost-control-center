import XCTest
@testable import LCCCore

final class RedactorTests: XCTestCase {
    func testOptionValues() {
        XCTAssertEqual(Redactor.redact("psql --password hunter2 -h db"), "psql --password ••• -h db")
        XCTAssertEqual(Redactor.redact("app --api-key=abc123 run"), "app --api-key=••• run")
        XCTAssertEqual(Redactor.redact("vault login --token \"s.abc def\""), "vault login --token •••")
        XCTAssertEqual(Redactor.redact("tool --client-secret xyz"), "tool --client-secret •••")
    }

    func testAssignments() {
        XCTAssertEqual(Redactor.redact("DB_PASSWORD=hunter2 npm start"), "DB_PASSWORD=••• npm start")
        XCTAssertEqual(Redactor.redact("GITHUB_TOKEN='x y' gh pr list"), "GITHUB_TOKEN=••• gh pr list")
        XCTAssertEqual(Redactor.redact("postgres -c password=abc"), "postgres -c password=•••")
    }

    func testHeadersAndURLs() {
        XCTAssertEqual(
            Redactor.redact(#"curl -H "Authorization: Bearer abc.def" https://x"#),
            #"curl -H "Authorization: Bearer •••" https://x"#
        )
        XCTAssertEqual(Redactor.redact("psql postgres://me:s3cret@db:5432/app"), "psql postgres://me:•••@db:5432/app")
    }

    func testKnownTokenFormats() {
        XCTAssertEqual(Redactor.redact("echo AKIAABCDEFGHIJKLMNOP"), "echo •••")
        XCTAssertEqual(Redactor.redact("git clone https://ghp_abcdefghijklmnopqrstuvwxyz0123@github.com/x"), "git clone https://•••@github.com/x")
        XCTAssertEqual(Redactor.redact("export KEY=sk-abcdefghijklmnopqrstuvwx"), "export KEY=•••")
        XCTAssertEqual(Redactor.redact("mysql -u root -psecret db"), "mysql -u root -p••• db")
    }

    func testLeavesOrdinaryCommandsAlone() {
        for command in ["npm test", "kubectl port-forward svc/api 8080:80", "ssh -L 5432:db:5432 bastion", "sleep 11", "python -m http.server -p 8000", "terraform apply -var region=eu"] {
            XCTAssertEqual(Redactor.redact(command), command)
        }
    }
}
