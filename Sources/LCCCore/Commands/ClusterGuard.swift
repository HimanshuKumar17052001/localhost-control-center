import Foundation

/// Keeps the shells that the app starts from changing a Kubernetes cluster.
///
/// A command is read before it runs, with the shell's aliases (`_lcc_changes`, from the
/// hook's own check). Reading is not enough: a function, a variable or a quote in a comment
/// can hide what a line does. So those shells also have stand-ins for the tools first on
/// their PATH (shell/lcc-guard.zsh), which read the real arguments however the tool is
/// called: from a function, by `command`, `env` or `xargs`, or in a script.
public enum ClusterGuard {
    /// Tools that can change a cluster, or that bring a kubectl of their own.
    static let tools = ["kubectl", "kubecolor", "oc", "helm", "helm3", "tsh", "microk8s", "k3s", "minikube"]

    /// Writes the stand-ins into `folder`, with the hook they read: the same script under
    /// each tool's name, each in a folder of its own, so that only the ones of installed
    /// tools go on a PATH.
    public static func install(script: URL, hook: URL, into folder: String) throws {
        func write(_ source: URL, to path: String, mode: Int) throws {
            let data = try Data(contentsOf: source)
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // An unchanged one stays: a shell may be reading it right now.
            if FileManager.default.contents(atPath: path) != data { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        }
        try write(hook, to: folder + "/lcc.zsh", mode: 0o644)
        for tool in tools { try write(script, to: "\(folder)/\(tool)/\(tool)", mode: 0o755) }
    }

    /// Defines `_lcc_changes <text>`, true when the text, or a line of it, changes a
    /// cluster; `_lcc_guard <folder>`, which puts the stand-ins in front and fails when one
    /// is missing; and `_lcc_front`, which does it again for the PATH as it is now: tools
    /// such as mise and direnv change it in every folder.
    public static let script = """
    _lcc_changes() {
        _lcc_prod_changes "$1" && return 0
        local line
        for line in "${(@f)1}"; do _lcc_prod_changes "$line" && return 0; done
        return 1
    }
    _lcc_front() {
        emulate -L zsh
        local tool real
        local -a fronts
        path=("${(@)path:#$_lcc_stand_ins/*}")
        for tool in \(tools.joined(separator: " ")); do
            # Only what is installed, so nothing looks installed that is not.
            whence -p -- $tool >/dev/null || continue
            # Called by its full path, too: zsh runs a function of that name first.
            for real in "${(@f)$(whence -pa -- $tool)}"; do
                functions[$real]="LCC_GUARD_REAL=${(q)real} ${(q)_lcc_stand_ins}/$tool/$tool \\"\\$@\\""
            done
            fronts+=("$_lcc_stand_ins/$tool")
        done
        path=("${(@)fronts}" "${(@)path}")
    }
    _lcc_guard() {
        emulate -L zsh
        local tool
        for tool in \(tools.joined(separator: " ")); do
            [[ -x $1/$tool/$tool ]] || return 1
        done
        typeset -g _lcc_stand_ins=$1
        typeset -ga chpwd_functions
        chpwd_functions+=(_lcc_front)
        export PATH
        _lcc_front
    }
    """
}
