import XCTest
@testable import LCCCore

final class KubeConfigTests: XCTestCase {
    private let sample = """
    apiVersion: v1
    clusters:
    - cluster:
        server: https://1.2.3.4
      name: kind-dev
    contexts:
    - context:
        cluster: kind-dev
        user: kind-dev
      name: kind-dev
    - context:
        cluster: arn:aws:eks:eu-west-1:123:cluster/prod
        namespace: payments
        user: "arn:aws:eks:eu-west-1:123:cluster/prod"
        extensions:
        - extension:
            last-update: x
          name: context_info
      name: "arn:aws:eks:eu-west-1:123:cluster/prod"
    current-context: arn:aws:eks:eu-west-1:123:cluster/prod # active
    kind: Config
    users:
    - name: kind-dev
      user:
        token: secret
    """

    func testParsesContextsAndCurrentContext() throws {
        let config = KubeConfig.parse(sample)
        XCTAssertEqual(config.contexts.map(\.name), ["kind-dev", "arn:aws:eks:eu-west-1:123:cluster/prod"])
        XCTAssertEqual(config.contexts[0].effectiveNamespace, "default")
        let current = try XCTUnwrap(config.currentContext)
        XCTAssertEqual(current.namespace, "payments")
        XCTAssertEqual(current.cluster, "arn:aws:eks:eu-west-1:123:cluster/prod")
        XCTAssertEqual(KubeProduction.shortLabel(current), "prod · payments")
    }

    func testIndentedListAndEmptyCurrentContext() {
        let yaml = """
        contexts:
          - name: a
            context:
              cluster: c
              namespace: ns
        current-context: ""
        """
        let config = KubeConfig.parse(yaml)
        XCTAssertEqual(config.contexts, [KubeContext(name: "a", cluster: "c", namespace: "ns")])
        XCTAssertNil(config.currentContextName)
    }

    func testMergeFirstWins() {
        let first = KubeConfig(currentContextName: nil, contexts: [KubeContext(name: "a", namespace: "one")])
        let second = KubeConfig(currentContextName: "a", contexts: [KubeContext(name: "a", namespace: "two"), KubeContext(name: "b")])
        let merged = KubeConfig.merged([first, second])
        XCTAssertEqual(merged.currentContextName, "a")
        XCTAssertEqual(merged.contexts.map(\.namespace), ["one", nil])
    }

    func testPaths() {
        XCTAssertEqual(KubeConfig.paths(kubeconfigEnv: nil, home: "/Users/me"), ["/Users/me/.kube/config"])
        XCTAssertEqual(KubeConfig.paths(kubeconfigEnv: "/a:/b", home: "/Users/me"), ["/a", "/b"])
    }

    func testShortNames() {
        XCTAssertEqual(KubeProduction.shortName("gke_proj_europe-west1_main"), "main")
        XCTAssertEqual(KubeProduction.shortName("minikube"), "minikube")
        XCTAssertEqual(KubeProduction.shortName("arn:aws:eks:ap-south-1:123456789012:cluster/prod-eks"), "prod-eks")
        XCTAssertEqual(KubeProduction.shortName("teleport.example.com-prod-eks"), "prod-eks")
        XCTAssertEqual(KubeProduction.shortName("teleport.example.com-prod"), "prod")
        XCTAssertEqual(KubeProduction.shortName("kind-dev"), "kind-dev")
        XCTAssertEqual(KubeProduction.shortName("docker-desktop"), "docker-desktop")
        XCTAssertEqual(KubeProduction.shortName("my.cluster.local"), "my.cluster.local")
        XCTAssertEqual(KubeProduction.shortName("k3s.v1-2"), "k3s.v1-2", "a version is not a TLD")
        XCTAssertTrue(KubeProduction.isProduction("p", marked: ["p"]))
        XCTAssertFalse(KubeProduction.isProduction(nil, marked: ["p"]))
    }
}
