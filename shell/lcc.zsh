# Localhost Control Center: tell the app when a long-running command finishes.
#
# Add to ~/.zshrc:
#   [[ -r "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh" ]] && source "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh"
#
# Settings (environment or shell variables, may be changed at any time):
#   LCC_MIN_SECONDS  only report commands that ran at least this long (default 10)
#   LCC_SOCKET       path of the app's event socket
#   LCC_IGNORE       array of command names that are never reported (interactive tools)
#
# Each report is one JSON line written to the socket from a disowned background
# subshell, so the prompt never waits for the app. Safe to source repeatedly.

# Interactive shells only. LCC_FORCE=1 skips this check (used by the test suite).
[[ -o interactive || -n ${LCC_FORCE:-} ]] || return 0

zmodload zsh/datetime 2>/dev/null || return 0
zmodload zsh/net/socket 2>/dev/null || return 0

: ${LCC_MIN_SECONDS:=10}
: ${LCC_SOCKET:="$HOME/Library/Application Support/LocalhostControlCenter/events.sock"}
if (( ! ${+LCC_IGNORE} )); then
  typeset -ga LCC_IGNORE
  LCC_IGNORE=(vim nvim vi nano less more man top htop btop ssh mosh tmux screen watch tail fzf lazygit)
fi

typeset -g _lcc_cmd=${_lcc_cmd-}
typeset -g _lcc_start=${_lcc_start-}

# Escapes $1 for use inside a JSON string. Result in $REPLY (no subshell).
_lcc_json_escape() {
  emulate -L zsh
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  s=${s//[[:cntrl:]]/}
  REPLY=$s
}

# Builds the event line. Args: command, exit code, duration. Result in $REPLY.
_lcc_event_json() {
  emulate -L zsh
  local cmd cwd term=null
  _lcc_json_escape "$1"; cmd=$REPLY
  _lcc_json_escape "$PWD"; cwd=$REPLY
  if [[ -n ${TERM_PROGRAM:-} ]]; then
    _lcc_json_escape "$TERM_PROGRAM"; term="\"$REPLY\""
  fi
  REPLY="{\"type\":\"command_finished\",\"command\":\"$cmd\",\"exit_code\":$2,\"duration\":$3,\"cwd\":\"$cwd\",\"term_program\":$term,\"shell_pid\":$$,\"finished_at\":$EPOCHREALTIME}"
}

# True if the command's first word (after VAR=value prefixes) is in LCC_IGNORE.
_lcc_is_ignored() {
  emulate -L zsh
  setopt extendedglob
  local -a words
  words=(${(z)1})
  local word
  for word in $words; do
    [[ $word == [[:alpha:]_][[:alnum:]_]#=* ]] && continue
    (( ${LCC_IGNORE[(Ie)$word]} || ${LCC_IGNORE[(Ie)${word:t}]} ))
    return
  done
  return 1
}

_lcc_preexec() {
  typeset -g _lcc_cmd=${1:-${3-}}
  typeset -g _lcc_start=$EPOCHREALTIME
}

_lcc_precmd() {
  local ec=$?
  emulate -L zsh

  local cmd=$_lcc_cmd start=$_lcc_start
  _lcc_cmd=""
  _lcc_start=""
  [[ -n $cmd && -n $start ]] || return $ec

  local -F3 duration=$(( EPOCHREALTIME - start ))
  local min=${LCC_MIN_SECONDS:-10}
  [[ $min == <->(|.<->) ]] || min=10
  (( duration >= min )) || return $ec
  _lcc_is_ignored "$cmd" && return $ec

  local sock=${LCC_SOCKET:-}
  [[ -n $sock && -S $sock ]] || return $ec

  _lcc_event_json "$cmd" "$ec" "$duration"
  local line=$REPLY
  (
    zsocket "$sock" || exit 0
    print -r -u $REPLY -- "$line"
  ) >/dev/null 2>&1 &!

  return $ec
}

autoload -Uz add-zsh-hook
(( ${preexec_functions[(Ie)_lcc_preexec]} )) || add-zsh-hook preexec _lcc_preexec
(( ${precmd_functions[(Ie)_lcc_precmd]} )) || add-zsh-hook precmd _lcc_precmd
