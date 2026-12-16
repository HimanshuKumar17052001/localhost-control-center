import Foundation

/// zsh code that keeps a shell started by the app from changing a Kubernetes cluster. It
/// needs the hook's `_lcc_prod_changes`, which reads a command line with the shell's
/// aliases expanded.
///
/// Reading a line is not enough: a quote in a comment or a here-document hides what comes
/// after it, and a function, a loop or a variable can put the command together. So the
/// tools themselves are functions here that read their real arguments first. What another
/// program starts (a script, make, `bash -c`) is out of reach.
public enum ClusterGuard {
    static let message = "Not run: this may change a cluster. Run it in your terminal, where you can check the context first."

    /// Defines `_lcc_changes <text>`, true when the text, or a line of it, changes a
    /// cluster; `_lcc_guard` then puts the functions in place.
    public static let script = """
    _lcc_changes() {
        _lcc_prod_changes "$1" && return 0
        local line
        for line in "${(@f)1}"; do _lcc_prod_changes "$line" && return 0; done
        return 1
    }
    _lcc_guarded() {
        if _lcc_prod_changes "${(j: :)${(@q)@}}"; then
            print -ru2 -- '\(message)'
            return 1
        fi
        local own=_lcc_own_$1
        if (( ${+functions[$own]} )); then
            shift
            $own "$@"
        else
            command "$@"
        fi
    }
    _lcc_guard() {
        local tool
        for tool in kubectl kubecolor oc helm helm3 tsh; do
            # The user's own wrapper, if there is one, goes on working behind it.
            (( ${+functions[$tool]} )) && functions[_lcc_own_$tool]=$functions[$tool]
            functions[$tool]="_lcc_guarded $tool \\"\\$@\\""
        done
    }
    """
}
