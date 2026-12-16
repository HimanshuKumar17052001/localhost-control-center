#!/bin/zsh -f
# Localhost Control Center: stands in front of kubectl, helm, tsh and the like for
# commands that the app starts (the run box, and the terminal windows of Run in
# Terminal, Re-run and bookmarks). The app installs it once per tool, under the tool's
# name and in a folder of its own (guard/kubectl/kubectl), beside a copy of the hook.
# Only those shells have these folders first on their PATH, and only the ones of tools
# that are installed. Your own terminals never see it.
#
# It runs the real tool with the same arguments, unless they may change a cluster: the
# notch shows neither the context nor a question, so such a command belongs in a terminal.
#
#   LCC_GUARD_SHELL  set in terminal windows: the shell's process id. Only what that shell
#                    runs itself is checked there; a script or make goes on as usual.
#   LCC_GUARD_REAL   the copy of the tool that was asked for by its full path

tool=${0:t} guard=${0:h:h}
path=("${(@)path:#$guard/*}")
real=${LCC_GUARD_REAL:-$(whence -p -- $tool)}
if [[ -z $real ]]; then
  print -ru2 -- "command not found: $tool"
  exit 127
fi

# True when every process between this one and the shell is the shell's own (a subshell is
# a copy of it) or only passes a command on.
lcc_from_shell() {
  local pid=$PPID shell line name
  shell=$(/bin/ps -o command= -p $LCC_GUARD_SHELL)
  # After "exec zsh" the window is the user's own.
  [[ $shell == *_lcc_guard* ]] || return 1
  while [[ $pid != $LCC_GUARD_SHELL ]]; do
    line=$(/bin/ps -o ppid=,command= -p $pid) || return 1
    line=${line#${line%%[^ ]*}}
    name=${${${line#* }%% *}:t}
    [[ ${line#* } == $shell || $name == (env|xargs|nohup|nice|caffeinate|time) ]] || return 1
    pid=${line%% *}
    (( pid > 1 )) || return 1
  done
}

if [[ -z ${LCC_GUARD_SHELL-} ]] || lcc_from_shell; then
  # The hook's own check. Without it nobody knows what the command does.
  LCC_FORCE=1 source "$guard/lcc.zsh" 2>/dev/null
  if (( ! ${+functions[_lcc_prod_changes]} )) || _lcc_prod_changes "$tool ${(j: :)${(@q)@}}"; then
    print -ru2 -- "Not run: this may change a cluster. Run it in your terminal, where you can check the context first."
    exit 1
  fi
fi
unset LCC_GUARD_SHELL LCC_GUARD_REAL
exec -a "$tool" "$real" "$@"
