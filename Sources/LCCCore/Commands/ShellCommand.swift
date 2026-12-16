import Foundation

/// Reads a shell command line well enough to name its program and its flags. It never
/// expands anything: quotes are removed, a backslash escapes the next character, and
/// `&&`, `||`, `;`, `|`, `&` and newlines separate commands.
public enum ShellCommand {
    /// One simple command: its leading `VAR=value` assignments and its words.
    public struct Simple: Equatable, Sendable {
        public var assignments: [String: String]
        public var words: [String]

        public init(assignments: [String: String] = [:], words: [String]) {
            self.assignments = assignments
            self.words = words
        }

        /// The program's file name: "rails" for `./bin/rails`, "python3" for `/usr/bin/python3`.
        public var program: String? {
            words.first.map { ($0 as NSString).lastPathComponent }
        }

        /// The words after the program.
        public var arguments: [String] { Array(words.dropFirst()) }
    }

    /// The simple command that does the work: the last command of a list (`&&`, `||`,
    /// `;`) that is not bookkeeping such as `cd` or `export`, taken from the start of its
    /// pipeline, without wrappers such as `sudo`, `env`, `time` or `nohup`.
    /// `cd web && PORT=3000 npm run dev | tee log` gives `PORT=3000`, `npm run dev`.
    public static func main(_ command: String) -> Simple? {
        let commands = simpleCommands(command)
        let useful = commands.filter { simple in
            guard let program = simple.program else { return false }
            return !bookkeeping.contains(program)
        }
        return useful.last ?? commands.last
    }

    /// "npm" for `cd web && PORT=3000 npm run dev`; nil for an empty line.
    public static func programName(_ command: String) -> String? {
        main(command)?.program
    }

    /// True when some command in the line, in any part of a list or pipeline, runs
    /// kubectl, kubecolor, oc or helm with a subcommand that is not read-only. Re-run
    /// opens a new shell, whose current context may differ from the original shell's,
    /// and skips the terminal's production check, so such a line is copied instead.
    /// Unknown subcommands and plugins count as changes. Aliases are not visible here:
    /// the hook expands them and sends `cluster_change`. Mirrors `_lcc_prod_changes`
    /// in shell/lcc.zsh.
    public static func containsClusterChange(_ command: String) -> Bool {
        func changes(_ text: String) -> Bool { simpleCommands(text, includePipelineStages: true).contains { changesCluster($0.words) } }
        // Line by line as well: a quote in a comment or a here-document would hide the rest.
        return changes(command) || (command.contains("\n") && command.components(separatedBy: "\n").contains(where: changes))
    }

    /// kubectl subcommands that only read a cluster or change local files (kubeconfig).
    static let kubeReads: Set<String> = [
        "get", "describe", "logs", "top", "explain", "api-resources", "api-versions", "version",
        "cluster-info", "diff", "wait", "events", "port-forward", "proxy", "config", "completion",
        "kustomize", "options", "plugin", "help"
    ]
    /// oc adds these to kubectl's.
    static let ocReads: Set<String> = ["login", "logout", "project", "projects", "whoami", "status"]
    /// kubectl subcommands that read only with these second words (or none).
    static let kubeReadPairs: [String: Set<String>] = ["rollout": ["status", "history"], "auth": ["can-i", "whoami"]]
    /// helm subcommands that only read a cluster or work on local charts and repositories.
    static let helmReads: Set<String> = [
        "list", "ls", "status", "history", "hist", "get", "show", "inspect", "search", "template",
        "lint", "version", "env", "repo", "dependency", "dep", "package", "pull", "fetch", "create",
        "plugin", "completion", "verify", "registry", "diff", "help"
    ]
    /// Shell keywords that may come before a command.
    static let keywords: Set<String> = [
        "!", "{", "}", "(", ")", "if", "then", "else", "elif", "fi", "do", "done", "while", "until",
        "esac", "coproc", "nocorrect"
    ]
    /// Wrappers that run a Kubernetes tool, besides `wrappers`, with flags that take an argument.
    static let clusterWrappers: [String: Set<String>] = [
        "xargs": ["-E", "-I", "-J", "-L", "-n", "-P", "-R", "-S", "-s"],
        "watch": ["-n"],
        "microk8s": [],
        "k3s": [],
        "minikube": [],
        // Teleport: `tsh kubectl ...` runs kubectl against the cluster tsh logged in to.
        "tsh": ["--proxy", "--user", "--cluster", "-l", "--login", "-i", "--identity", "--auth", "-J",
                "--jumphost", "-k", "--add-keys-to-agent", "--ttl", "--mfa-mode"]
    ]

    static func changesCluster(_ words: [String]) -> Bool {
        var rest = words[...]
        var tool: String?
        while let first = rest.first {
            let word = String(first.drop { $0 == "(" || $0 == "{" })
            let name = (word as NSString).lastPathComponent
            rest = rest.dropFirst()
            if word.isEmpty || keywords.contains(word) || assignment(word) != nil { continue }
            if let flags = wrappers[name] ?? clusterWrappers[name] {
                while let flag = rest.first, flag.hasPrefix("-"), flag != "-" {
                    rest = rest.dropFirst()
                    if flags.contains(flag), !rest.isEmpty { rest = rest.dropFirst() }
                }
                continue
            }
            tool = name
            break
        }
        guard let tool else { return false }
        let isKube = tool == "kubectl" || tool.hasPrefix("kubectl.") || tool == "kubecolor" || tool == "oc"
        let isHelm = tool == "helm" || tool == "helm3"
        guard isKube || isHelm else { return false }

        var arguments = rest.makeIterator()
        func nextPositional() -> String? {
            while let word = arguments.next() {
                if !word.hasPrefix("-") { return word }
                if clusterOptionsWithValue.contains(word) { _ = arguments.next() }
            }
            return nil
        }
        guard let verb = nextPositional() else { return false }
        if isHelm { return !helmReads.contains(verb) }
        if kubeReads.contains(verb) || (tool == "oc" && ocReads.contains(verb)) { return false }
        if let reads = kubeReadPairs[verb] {
            guard let second = nextPositional() else { return false }
            return !reads.contains(second)
        }
        return true
    }

    private static let clusterOptionsWithValue: Set<String> = [
        "-n", "--namespace", "--context", "--kube-context", "--kubeconfig", "--cluster", "--user",
        "-l", "--selector", "-o", "--output", "-c", "--container", "-s", "--server", "--token",
        "--as", "--as-group", "--as-uid", "--request-timeout", "--certificate-authority",
        "--client-certificate", "--client-key", "--cache-dir", "--tls-server-name", "--v", "-v",
        "--kube-apiserver", "--kube-token", "--kube-as-user", "--kube-as-group", "--kube-ca-file",
        "--kube-tls-server-name", "--registry-config", "--repository-config", "--repository-cache"
    ]

    // MARK: - Internal

    /// Commands that only set up the shell; they never name the work.
    static let bookkeeping: Set<String> = [
        "cd", "pushd", "popd", "export", "source", ".", "set", "unset", "alias", "unalias",
        "typeset", "local", "declare", "true", ":", "clear"
    ]

    enum Token: Equatable {
        case word(String)
        case separator
        case pipe
    }

    static func simpleCommands(_ command: String, includePipelineStages: Bool = false) -> [Simple] {
        var result: [Simple] = []
        var current: [String] = []
        var inPipeTail = false
        func flush() {
            if !current.isEmpty, let simple = simple(from: current) { result.append(simple) }
            current = []
        }
        for token in tokens(command) {
            switch token {
            case .word(let word):
                if !inPipeTail { current.append(word) }
            case .pipe:
                // Later pipeline stages (tee, grep) never name the work.
                if !inPipeTail { flush() }
                inPipeTail = !includePipelineStages
            case .separator:
                if !inPipeTail { flush() }
                inPipeTail = false
            }
        }
        if !inPipeTail { flush() }
        return result
    }

    /// Strips assignments and wrappers from the words of one simple command.
    static func simple(from words: [String]) -> Simple? {
        var assignments: [String: String] = [:]
        var rest = words[...]
        func takeAssignments() {
            while let word = rest.first, let (name, value) = assignment(word) {
                assignments[name] = value
                rest = rest.dropFirst()
            }
        }
        takeAssignments()
        while let word = rest.first, let wrapper = wrappers[(word as NSString).lastPathComponent] {
            rest = rest.dropFirst()
            // Flags of the wrapper, and the argument of those that take one.
            while let flag = rest.first, flag.hasPrefix("-"), flag != "-" {
                rest = rest.dropFirst()
                if wrapper.contains(flag), !rest.isEmpty { rest = rest.dropFirst() }
            }
            takeAssignments()
        }
        guard !rest.isEmpty else { return nil }
        return Simple(assignments: assignments, words: Array(rest))
    }

    /// Wrappers that run another command, with their flags that take an argument.
    static let wrappers: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-C", "-h", "-p", "-U", "-r", "-t"],
        "env": ["-u", "-C", "-S", "-P"],
        "time": [],
        "nohup": [],
        "exec": ["-a"],
        "command": [],
        "builtin": [],
        "noglob": [],
        "nice": ["-n"],
        "caffeinate": ["-t", "-w"]
    ]

    /// `PORT=3000` gives ("PORT", "3000").
    static func assignment(_ word: String) -> (String, String)? {
        guard let equals = word.firstIndex(of: "=") else { return nil }
        let name = word[..<equals]
        guard let first = name.first, first == "_" || first.isLetter,
              name.allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber }) else { return nil }
        return (String(name), String(word[word.index(after: equals)...]))
    }

    static func tokens(_ command: String) -> [Token] {
        var tokens: [Token] = []
        var word = ""
        var hasWord = false
        var quote: Character?
        var escaped = false
        func endWord() {
            if hasWord { tokens.append(.word(word)) }
            word = ""
            hasWord = false
        }
        let characters = Array(command)
        var index = 0
        while index < characters.count {
            let c = characters[index]
            defer { index += 1 }
            if escaped {
                word.append(c)
                hasWord = true
                escaped = false
                continue
            }
            if let open = quote {
                if c == open {
                    quote = nil
                } else if c == "\\" && open == "\"" {
                    escaped = true
                } else {
                    word.append(c)
                }
                continue
            }
            switch c {
            case "\\":
                escaped = true
            case "'", "\"":
                quote = c
                hasWord = true
            case " ", "\t":
                endWord()
            case "\n", ";":
                endWord()
                tokens.append(.separator)
            case "&":
                // Part of a redirection (`2>&1`, `&>log`), not a separator.
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if word.hasSuffix(">") || word.hasSuffix("<") || next == ">" {
                    word.append(c)
                    hasWord = true
                    continue
                }
                endWord()
                if next == "&" { index += 1 }
                tokens.append(.separator)
            case "|":
                endWord()
                if index + 1 < characters.count && characters[index + 1] == "|" {
                    index += 1
                    tokens.append(.separator)
                } else {
                    tokens.append(.pipe)
                }
            default:
                word.append(c)
                hasWord = true
            }
        }
        endWord()
        return tokens
    }
}
