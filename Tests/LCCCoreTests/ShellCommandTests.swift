import XCTest
@testable import LCCCore

final class ShellCommandTests: XCTestCase {
    func testClusterChangesRequireManualReviewAcrossCommandsAndPipelines() {
        for command in [
            "kubectl apply -f deployment.yaml", "kubectl delete pod example", "kubectl patch deployment example",
            "kubectl scale deployment example", "kubectl drain node-1", "kubectl rollout --namespace dev restart deployment/example",
            "helm upgrade example ./chart", "helm --kube-context dev uninstall example",
            "KUBECONFIG=local /usr/bin/env /opt/homebrew/bin/kubectl -n dev apply -f fixture.yaml",
            "cat fixture.yaml | kubectl --kubeconfig 'dev config' apply -f - | tee result",
            "cd project && helm --kube-context=dev upgrade example . && echo done"
        ] {
            XCTAssertTrue(ShellCommand.containsClusterChange(command), command)
        }
    }

    func testReadOnlyCommandsAndQuotedTextCanStillBeRerun() {
        for command in [
            "kubectl get pod delete", "kubectl --context dev rollout status deployment/example",
            "helm list", "kubectl logs example | head", "echo 'kubectl delete pod example | helm upgrade'",
            "cd project && swift test"
        ] {
            XCTAssertFalse(ShellCommand.containsClusterChange(command), command)
        }
    }

    func testProgramOfSimpleCommands() {
        XCTAssertEqual(ShellCommand.programName("npm run build"), "npm")
        XCTAssertEqual(ShellCommand.programName("./bin/rails server"), "rails")
        XCTAssertEqual(ShellCommand.programName("/usr/bin/python3 -m http.server 8001"), "python3")
        XCTAssertEqual(ShellCommand.programName("   cargo build  "), "cargo")
        XCTAssertNil(ShellCommand.programName("   "))
    }

    func testAssignmentsAndWrappersAreSkipped() {
        let simple = ShellCommand.main("PORT=3000 NODE_ENV=dev npm run dev")
        XCTAssertEqual(simple?.program, "npm")
        XCTAssertEqual(simple?.assignments, ["PORT": "3000", "NODE_ENV": "dev"])
        XCTAssertEqual(simple?.arguments, ["run", "dev"])

        XCTAssertEqual(ShellCommand.programName("sudo -u postgres psql"), "psql")
        XCTAssertEqual(ShellCommand.programName("env -u HOME FOO=1 make test"), "make")
        XCTAssertEqual(ShellCommand.programName("nohup node server.js"), "node")
        XCTAssertEqual(ShellCommand.programName("time go test ./..."), "go")
        XCTAssertEqual(ShellCommand.main("nohup env PORT=4000 node server.js")?.assignments, ["PORT": "4000"])
    }

    func testListsUseTheLastCommandThatDoesWork() {
        XCTAssertEqual(ShellCommand.programName("cd web && npm test"), "npm")
        XCTAssertEqual(ShellCommand.programName("cd web; export A=1; make"), "make")
        XCTAssertEqual(ShellCommand.programName("make build && make deploy || echo failed"), "echo")
        XCTAssertEqual(ShellCommand.programName("cd web"), "cd", "only bookkeeping: the last one")
    }

    func testPipelinesUseTheirFirstStage() {
        XCTAssertEqual(ShellCommand.programName("npm test 2>&1 | tee log.txt"), "npm")
        XCTAssertEqual(ShellCommand.main("npm test 2>&1 | tee log.txt")?.arguments, ["test", "2>&1"])
        XCTAssertEqual(ShellCommand.programName("cat x | grep y && pytest -q"), "pytest")
        XCTAssertEqual(ShellCommand.programName("npm run dev &> dev.log &"), "npm")
    }

    func testQuotesAndEscapes() {
        let simple = ShellCommand.main(#"git commit -m "fix: a && b" && echo 'done | ok'"#)
        XCTAssertEqual(simple?.program, "echo")
        XCTAssertEqual(simple?.arguments, ["done | ok"])
        XCTAssertEqual(ShellCommand.main(#"my\ tool --flag"#)?.words, ["my tool", "--flag"])
        XCTAssertEqual(ShellCommand.main(#"echo "a \"quoted\" word""#)?.arguments, [#"a "quoted" word"#])
    }
}

final class ContainerExitTests: XCTestCase {
    func testReasonsInPlainWords() {
        XCTAssertEqual(ExitReason.summary(exitCode: 137, oomKilled: true), "Out of memory (reported by Docker)")
        XCTAssertEqual(ExitReason.summary(exitCode: 137, oomKilled: false), "137: stopped by a kill signal")
        XCTAssertEqual(ExitReason.summary(exitCode: 143, oomKilled: false), "143: asked to stop")
        XCTAssertEqual(ExitReason.summary(exitCode: 139, oomKilled: false), "139: crashed (segmentation fault)")
        XCTAssertEqual(ExitReason.summary(exitCode: 1, oomKilled: false), "Exit 1: the app crashed")
        XCTAssertEqual(ExitReason.summary(exitCode: 0, oomKilled: false), "Exit 0: it finished")
        XCTAssertEqual(ExitReason.summary(exitCode: 42, oomKilled: false), "Exited with code 42")
        XCTAssertNil(ExitReason.summary(exitCode: nil, oomKilled: false))
        XCTAssertEqual(ExitReason.lastExit(exitCode: 1, oomKilled: false), "Last exit 1: the app crashed")
        XCTAssertEqual(ExitReason.lastExit(exitCode: 42, oomKilled: false), "Last exit 42")
    }

    func testInspectResponseDecodesTheExitState() throws {
        let body = #"""
        {"Id":"abc","RestartCount":4,"State":{"Status":"exited","Running":false,"OOMKilled":true,
         "Dead":false,"Pid":0,"ExitCode":137,"Error":"","FinishedAt":"2026-12-12T10:00:00Z"},"Name":"/api"}
        """#
        let exit = try JSONDecoder().decode(ContainerInspectResponse.self, from: Data(body.utf8)).exit
        XCTAssertEqual(exit, ContainerExit(oomKilled: true, exitCode: 137, restartCount: 4))
        XCTAssertEqual(exit.summary, "Out of memory (reported by Docker)")

        // Older engines or partial answers: missing fields are not an error.
        let sparse = try JSONDecoder().decode(ContainerInspectResponse.self, from: Data(#"{"State":{}}"#.utf8)).exit
        XCTAssertEqual(sparse, ContainerExit())
    }
}
