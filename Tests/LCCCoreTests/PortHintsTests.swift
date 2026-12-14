import XCTest
@testable import LCCCore

final class PortHintsTests: XCTestCase {
    /// The hinted ports, with "~" marking a framework default ("~3000 Next.js").
    private func hints(_ command: String, files: [String: String] = [:]) -> [String] {
        PortHints.hints(for: command) { files[$0] }.map { hint in
            switch hint.source {
            case .named: return "\(hint.port)"
            case .frameworkDefault(let name): return "~\(hint.port) \(name)"
            }
        }
    }

    private func package(_ scripts: [String: String]) -> [String: String] {
        let data = try! JSONSerialization.data(withJSONObject: ["name": "web", "scripts": scripts])
        return ["package.json": String(decoding: data, as: UTF8.self)]
    }

    func testNamedPorts() {
        XCTAssertEqual(hints("PORT=4000 node server.js"), ["4000"])
        XCTAssertEqual(hints("node server.js --port 3001"), ["3001"])
        XCTAssertEqual(hints("node server.js --port=3002"), ["3002"])
        XCTAssertEqual(hints("flask run -p 5001"), ["5001"])
        XCTAssertEqual(hints("rails s -p 3001"), ["3001"])
        XCTAssertEqual(hints("gunicorn app:app -b 0.0.0.0:8001"), ["8001"])
        XCTAssertEqual(hints("gunicorn app:app --bind=127.0.0.1:8002"), ["8002"])
        XCTAssertEqual(hints("python manage.py runserver 0.0.0.0:8001"), ["8001"])
        XCTAssertEqual(hints("python manage.py runserver 8003"), ["8003"])
        XCTAssertEqual(hints("python3 -m http.server 4917 --bind 127.0.0.1"), ["4917"])
        XCTAssertEqual(hints("php -S localhost:8080"), ["8080"])
        XCTAssertEqual(hints("streamlit run app.py --server.port 8502"), ["8502"])
        XCTAssertEqual(hints("go run . --port 8080"), ["8080"])
        XCTAssertEqual(hints("cd web && PORT=3000 npm start 2>&1 | tee log", files: package(["start": "node index.js"])), ["3000"])
    }

    func testFrameworkDefaults() {
        XCTAssertEqual(hints("flask run"), ["~5000 Flask"])
        XCTAssertEqual(hints("python -m flask run"), ["~5000 Flask"])
        XCTAssertEqual(hints("bundle exec rails s"), ["~3000 Rails"])
        XCTAssertEqual(hints("bin/rails server"), ["~3000 Rails"])
        XCTAssertEqual(hints("python manage.py runserver"), ["~8000 Django"])
        XCTAssertEqual(hints("uvicorn main:app --reload"), ["~8000 uvicorn"])
        XCTAssertEqual(hints("uv run uvicorn main:app"), ["~8000 uvicorn"])
        XCTAssertEqual(hints("python3 -m http.server"), ["~8000 http.server"])
        XCTAssertEqual(hints("npx next dev"), ["~3000 Next.js"])
        XCTAssertEqual(hints("next build"), [])
        XCTAssertEqual(hints("./mvnw spring-boot:run"), ["~8080 Spring Boot"])
        XCTAssertEqual(hints("./gradlew bootRun"), ["~8080 Spring Boot"])
        XCTAssertEqual(hints("ng serve"), ["~4200 Angular"])
    }

    func testPackageScriptsAreReadThroughToTheirCommand() {
        let files = package(["dev": "next dev", "start": "node server.js", "serve": "npm run dev", "web": "vite"])
        XCTAssertEqual(hints("npm run dev", files: files), ["~3000 Next.js"])
        XCTAssertEqual(hints("npm run dev -- --port 3001", files: files), ["3001"])
        XCTAssertEqual(hints("npm run dev -- -p 3002", files: files), ["3002"])
        XCTAssertEqual(hints("yarn dev --port 3003", files: files), ["3003"])
        XCTAssertEqual(hints("pnpm run dev", files: files), ["~3000 Next.js"])
        XCTAssertEqual(hints("npm run serve", files: files), ["~3000 Next.js"], "a script that runs another script")
        XCTAssertEqual(hints("npm start", files: files), [])
        XCTAssertEqual(hints("npm start -- --port 4000", files: files), ["4000"])
        XCTAssertEqual(hints("npm install", files: files), [])
        XCTAssertEqual(hints("npm run dev -- --host 'my host'", files: files), ["~3000 Next.js"])
        // Without a package.json only the flags after `--` count.
        XCTAssertEqual(hints("npm run dev -- --port 3000"), ["3000"])
        XCTAssertEqual(hints("npm run dev"), [])
    }

    /// Vite, Astro, Nuxt, Hugo and serve move to the next free port, so a clash
    /// cannot be why they failed; a strict Vite can.
    func testServersThatMoveToAFreePortGiveNoHint() {
        XCTAssertEqual(hints("vite"), [])
        XCTAssertEqual(hints("vite --port 3000"), [])
        XCTAssertEqual(hints("npm run web -- --port 3000", files: package(["web": "vite"])), [])
        XCTAssertEqual(hints("astro dev --port 4321"), [])
        XCTAssertEqual(hints("nuxi dev"), [])
        XCTAssertEqual(hints("hugo server"), [])
        XCTAssertEqual(hints("npx serve -l 3000"), [])

        XCTAssertEqual(hints("vite --strictPort"), ["~5173 Vite"])
        XCTAssertEqual(hints("vite preview --strictPort"), ["~4173 Vite"])
        XCTAssertEqual(hints("vite --port 3000 --strictPort"), ["3000"])
        let config = """
        export default defineConfig({
          server: { hmr: { port: 24678 }, port: 3005, strictPort: true },
        })
        """
        XCTAssertEqual(hints("vite", files: ["vite.config.ts": config]), ["~3005 Vite"])
        XCTAssertEqual(hints("vite", files: ["vite.config.mjs": "export default { server: { strictPort: true } }"]), ["~5173 Vite"])
        XCTAssertEqual(hints("vite -c web.config.js", files: ["web.config.js": "server: { port: 4000, strictPort: true }"]), ["~4000 Vite"])
    }

    func testContainerAndTunnelPorts() {
        XCTAssertEqual(hints("docker run --rm -p 8080:80 nginx"), ["8080"])
        XCTAssertEqual(hints("docker run -p 127.0.0.1:5432:5432/tcp postgres"), ["5432"])
        XCTAssertEqual(hints("docker run -p8081:80 -p 9000:9000 img"), ["8081", "9000"])
        XCTAssertEqual(hints("docker run --publish=6379:6379 redis"), ["6379"])
        XCTAssertEqual(hints("docker run -p 80 nginx"), [], "a bare container port gets a random host port")
        XCTAssertEqual(hints("docker compose -p web up"), [])
        XCTAssertEqual(hints("kubectl port-forward svc/api 8080:80 -n dev"), ["8080"])
        XCTAssertEqual(hints("kubectl -n dev port-forward --address 0.0.0.0 pod/web-1 9090 7000:70"), ["9090", "7000"])
        XCTAssertEqual(hints("kubectl port-forward pod/x :80"), [])
        XCTAssertEqual(hints("kubectl get pods -p 8080"), [])
    }

    /// Clients name the port they connect to, and some tools use -p for a pid or a count.
    func testClientsAndOtherFlagsGiveNoHint() {
        XCTAssertEqual(hints("psql -p 5432 -U me app"), [])
        XCTAssertEqual(hints("mysql -P 3306 -u root"), [])
        XCTAssertEqual(hints("redis-cli -p 6379 ping"), [])
        XCTAssertEqual(hints("mongosh --port 27017"), [])
        XCTAssertEqual(hints("ssh -p 2222 dev@host"), [])
        XCTAssertEqual(hints("curl localhost:3000/health"), [])
        XCTAssertEqual(hints("ps -p 501"), [])
        XCTAssertEqual(hints("xargs -P 4 -n 1 echo"), [])
        XCTAssertEqual(hints("go test -p 8 ./..."), [])
        XCTAssertEqual(hints("make build"), [])
        XCTAssertEqual(hints("git push"), [])
        XCTAssertEqual(hints(""), [])
        XCTAssertEqual(hints("node server.js > out.log --port"), [])
    }

    func testPackageScriptsParse() {
        XCTAssertEqual(PortHints.packageScripts(json: Data(#"{"scripts":{"dev":"next dev"}}"#.utf8)), ["dev": "next dev"])
        XCTAssertEqual(PortHints.packageScripts(json: Data(#"{"name":"x"}"#.utf8)), [:])
        XCTAssertEqual(PortHints.packageScripts(json: Data("not json".utf8)), [:])
    }

    func testLsofArgumentsSelectOnlyTheHintedPorts() {
        XCTAssertEqual(PortScanner.lsofArguments(ports: [5173, 3000, 3000]), ["-nP", "-iTCP:3000,5173", "-sTCP:LISTEN", "+c", "0", "-FpcLn"])
    }
}

final class PortClashFinderTests: XCTestCase {
    private let commandStart = Date(timeIntervalSince1970: 1_750_000_000)
    private let me: uid_t = 501

    private func info(started: TimeInterval, uid: uid_t = 501) -> ProcessBSDInfo {
        ProcessBSDInfo(ppid: 1, uid: uid, startedAt: commandStart.addingTimeInterval(started), hasTerminal: true)
    }

    private func clash(
        _ hints: [PortHint],
        _ listeners: [ListeningPort],
        containers: [DockerContainer] = [],
        infos: [Int32: ProcessBSDInfo],
        alive: Set<Int32> = []
    ) -> PortClash? {
        PortClashFinder.clash(
            hints: hints, listeners: listeners, containers: containers, commandStartedAt: commandStart,
            info: { infos[$0] }, isAlive: { alive.contains($0) }, cwd: { _ in "/Users/me/web" },
            ownUID: me, ownUser: "me", ownPID: 999
        )
    }

    private let next = ListeningPort(pid: 4121, processName: "node", user: "me", port: 3000, addresses: ["*"], commandLine: "next-server")

    func testAHolderThatWasRunningBeforeTheCommandIsTheClash() throws {
        let found = try XCTUnwrap(clash([PortHint(port: 3000, source: .named)], [next], infos: [4121: info(started: -2 * 86_400)]))
        XCTAssertEqual(found.holder.pid, 4121)
        XCTAssertTrue(found.holderIsMine)
        XCTAssertEqual(found.holderCwd, "/Users/me/web")
        XCTAssertEqual(found.holderStartedAt, commandStart.addingTimeInterval(-2 * 86_400))
        XCTAssertEqual(found.holderAction, .kill)
    }

    func testAListenerStartedByTheCommandItselfIsNotTheCause() {
        XCTAssertNil(clash([PortHint(port: 3000, source: .named)], [next], infos: [4121: info(started: 0.4)]))
    }

    func testNoListenerOnTheHintedPortMeansNoClash() {
        XCTAssertNil(clash([PortHint(port: 3001, source: .named)], [next], infos: [4121: info(started: -60)]))
        XCTAssertNil(clash([], [next], infos: [4121: info(started: -60)]))
    }

    func testAHolderThatExitedMeanwhileIsSkipped() {
        XCTAssertNil(clash([PortHint(port: 3000, source: .named)], [next], infos: [:], alive: []))
    }

    func testAnotherUsersProcessIsNotMine() throws {
        let root = ListeningPort(pid: 88, processName: "nginx", user: "root", port: 8080, addresses: ["*"], commandLine: "nginx: master process")
        let unreadable = try XCTUnwrap(clash([PortHint(port: 8080, source: .named)], [root], infos: [:], alive: [88]))
        XCTAssertFalse(unreadable.holderIsMine)
        XCTAssertNil(unreadable.holderCwd)
        XCTAssertNil(unreadable.holderStartedAt)

        let readable = try XCTUnwrap(clash([PortHint(port: 8080, source: .named)], [root], infos: [88: info(started: -60, uid: 0)]))
        XCTAssertFalse(readable.holderIsMine)
    }

    func testAirPlayReceiverAndContainers() throws {
        let controlCenter = ListeningPort(
            pid: 647, processName: "ControlCenter", user: "me", port: 5000, addresses: ["*"],
            commandLine: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        )
        let airPlay = try XCTUnwrap(clash([PortHint(port: 5000, source: .frameworkDefault("Flask"))], [controlCenter], infos: [647: info(started: -3600)]))
        guard case .systemService(let label, _) = airPlay.holderAction else { return XCTFail("\(airPlay.holderAction)") }
        XCTAssertEqual(label, "AirPlay Receiver")

        let forwarder = ListeningPort(
            pid: 700, processName: "com.docker.backend", user: "me", port: 5432, addresses: ["*"],
            commandLine: "/Applications/Docker.app/Contents/MacOS/com.docker.backend services"
        )
        let db = DockerContainer(
            id: "abc123", names: ["/db"], image: "postgres", state: .running, status: "Up 2 hours",
            ports: [DockerPort(ip: "0.0.0.0", privatePort: 5432, publicPort: 5432)]
        )
        let container = try XCTUnwrap(clash([PortHint(port: 5432, source: .named)], [forwarder], containers: [db], infos: [700: info(started: -7200)]))
        XCTAssertEqual(container.holderAction, .stopContainer(id: "abc123", name: "db"))
    }

    func testThisAppIsNeverTheHolder() {
        let ourselves = ListeningPort(pid: 999, processName: "LocalhostControlCenter", port: 3000, addresses: ["127.0.0.1"])
        XCTAssertNil(clash([PortHint(port: 3000, source: .named)], [ourselves], infos: [999: info(started: -60)]))
    }

    func testStopChecksThePidStillHoldsThePortWithTheSameStartTime() {
        let started = commandStart.addingTimeInterval(-60)
        let same = { (_: Int32) -> ProcessBSDInfo? in ProcessBSDInfo(ppid: 1, uid: 501, startedAt: started, hasTerminal: true) }
        let reused = { (_: Int32) -> ProcessBSDInfo? in ProcessBSDInfo(ppid: 1, uid: 501, startedAt: started.addingTimeInterval(0.3), hasTerminal: true) }
        XCTAssertTrue(PortClashFinder.stillHolds(pid: 4121, port: 3000, startedAt: started, listeners: [next], info: same))
        XCTAssertFalse(PortClashFinder.stillHolds(pid: 4121, port: 3000, startedAt: nil, listeners: [next], info: same))
        XCTAssertFalse(PortClashFinder.stillHolds(pid: 4121, port: 3000, startedAt: started, listeners: [next], info: reused))
        XCTAssertFalse(PortClashFinder.stillHolds(pid: 4121, port: 3000, startedAt: started, listeners: [], info: same))
        XCTAssertFalse(PortClashFinder.stillHolds(pid: 4122, port: 3000, startedAt: started, listeners: [next], info: same))
        XCTAssertFalse(PortClashFinder.stillHolds(pid: 4121, port: 3000, startedAt: started, listeners: [next], info: { _ in nil }))
    }

    func testBSDInfoOfThisProcess() throws {
        let info = try XCTUnwrap(ProcessInfoReader.bsdInfo(of: getpid()))
        XCTAssertEqual(info.uid, getuid())
        XCTAssertEqual(info.ppid, getppid())
        XCTAssertLessThan(info.startedAt, Date())
        XCTAssertGreaterThan(info.startedAt, Date().addingTimeInterval(-3600))
        XCTAssertNil(ProcessInfoReader.bsdInfo(of: 0))
    }
}
