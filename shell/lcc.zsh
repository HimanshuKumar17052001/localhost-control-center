# Localhost Control Center: tell the app when a long-running or failed command
# finishes, and which AWS profile and kubeconfig this shell uses.
#
# Add to ~/.zshrc:
#   [[ -r "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh" ]] && source "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh"
#
# Settings (environment or shell variables, may be changed at any time):
#   LCC_MIN_SECONDS  only report commands that ran at least this long (default 10)
#   LCC_MIN_FAIL_SECONDS  report failed commands (non-zero exit) that ran at least
#                    this long (default 2, so quick typos do not flash). A quicker
#                    failure is sent too, marked quick, when the command names a port
#                    or starts a dev server: the app then says which process holds
#                    that port, and stays quiet if none does.
#   LCC_SOCKET       path of the app's event socket
#   LCC_IGNORE       array of command names that are never reported (interactive tools)
#
# Never reported: commands typed with a leading space (the histignorespace
# convention, handy for command lines with secrets) and jobs suspended with Ctrl-Z.
#
# Each report is one JSON line written to the socket from a disowned background
# subshell, so the prompt never waits for the app. Nothing leaves this machine:
# the socket is a local Unix socket readable by the current user only.
# Safe to source repeatedly.

# Interactive shells only. LCC_FORCE=1 skips this check (used by the test suite).
[[ -o interactive || -n ${LCC_FORCE:-} ]] || return 0

zmodload zsh/datetime 2>/dev/null || return 0
zmodload zsh/net/socket 2>/dev/null || return 0

: ${LCC_MIN_SECONDS:=10}
: ${LCC_MIN_FAIL_SECONDS:=2}
: ${LCC_SOCKET:="$HOME/Library/Application Support/LocalhostControlCenter/events.sock"}
if (( ! ${+LCC_IGNORE} )); then
  typeset -ga LCC_IGNORE
  LCC_IGNORE=(vim nvim vi nano less more man top htop btop ssh mosh tmux screen watch tail fzf lazygit)
fi

typeset -g _lcc_cmd=${_lcc_cmd-}
typeset -g _lcc_start=${_lcc_start-}
# "AWS_PROFILE|KUBECONFIG" last sent from this shell; unset until the first prompt.
typeset -g _lcc_env_sent=${_lcc_env_sent-}
typeset -g _lcc_env_known=${_lcc_env_known-0}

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

# Builds the event line. Args: command, exit code, duration, and 1 for a quick failure
# sent only because it may be a port clash. Result in $REPLY.
_lcc_event_json() {
  emulate -L zsh
  local cmd cwd term=null extra=""
  _lcc_json_escape "$1"; cmd=$REPLY
  _lcc_json_escape "$PWD"; cwd=$REPLY
  if [[ -n ${TERM_PROGRAM:-} ]]; then
    _lcc_json_escape "$TERM_PROGRAM"; term="\"$REPLY\""
  fi
  (( ${4:-0} )) && extra=",\"quick\":true"
  REPLY="{\"type\":\"command_finished\",\"command\":\"$cmd\",\"exit_code\":$2,\"duration\":$3,\"cwd\":\"$cwd\",\"term_program\":$term,\"shell_pid\":$$,\"finished_at\":$EPOCHREALTIME$extra}"
}

# True if a quick failure may be a port clash: the command names a port (--port 3000,
# PORT=3000, -p 8080:80, localhost:8000) or starts a known dev server. The app then
# checks whether that port is really held and stays quiet otherwise, so a mistyped
# command still never flashes.
_lcc_may_hold_port() {
  emulate -L zsh
  setopt extendedglob
  local cmd=$1
  [[ $cmd == (#i)*(--port|--bind|--listen|port=)* ]] && return 0
  [[ $cmd == *[[:space:]](-p|-P|-b|-l|--publish)(|[[:space:]]##)[0-9]* ]] && return 0
  [[ $cmd == *[[:alnum:]]:[0-9](#c2,5)* ]] && return 0
  [[ $cmd == *(vite|next|nuxt|astro|flask|rails|uvicorn|gunicorn|hugo|jekyll|webpack|http-server|live-server|runserver|http.server|ng\ serve|gatsby|expo|storybook|json-server|artisan\ serve|docker\ run|compose\ up|port-forward)* ]] && return 0
  [[ $cmd == *(npm|yarn|pnpm|bun)[[:space:]]##(run[[:space:]]##|)(dev|start|serve|preview)* ]] && return 0
  return 1
}

# Builds the shell_env line. Result in $REPLY.
_lcc_env_json() {
  emulate -L zsh
  local profile kubeconfig
  _lcc_json_escape "${AWS_PROFILE:-${AWS_DEFAULT_PROFILE:-}}"; profile=$REPLY
  _lcc_json_escape "${KUBECONFIG:-}"; kubeconfig=$REPLY
  REPLY="{\"type\":\"shell_env\",\"aws_profile\":\"$profile\",\"kubeconfig\":\"$kubeconfig\",\"shell_pid\":$$}"
}

# Writes $1 to the socket $2 from a disowned background subshell.
_lcc_send() {
  local line=$1 sock=$2
  (
    zsocket "$sock" || exit 0
    print -r -u $REPLY -- "$line"
  ) >/dev/null 2>&1 &!
}

# Sends shell_env when AWS_PROFILE or KUBECONFIG changed since the last send.
_lcc_report_env() {
  emulate -L zsh
  local sock=$1
  local current="${AWS_PROFILE:-${AWS_DEFAULT_PROFILE:-}}|${KUBECONFIG:-}"
  (( _lcc_env_known )) && [[ $current == $_lcc_env_sent ]] && return 0
  _lcc_env_json
  _lcc_send "$REPLY" "$sock"
  typeset -g _lcc_env_sent=$current _lcc_env_known=1
}

# True if the command's first word is in LCC_IGNORE. Skips VAR=value prefixes,
# precommand words (sudo, time, nohup, env, command, builtin, noglob, exec) and
# options that follow them, so "sudo -E vim" and "time htop" count as vim and htop.
_lcc_is_ignored() {
  emulate -L zsh
  setopt extendedglob
  local -a words
  local -a precommands=(sudo time nohup env command builtin noglob exec)
  words=(${(z)1})
  local word after_precommand=0
  for word in $words; do
    [[ $word == [[:alpha:]_][[:alnum:]_]#=* ]] && continue
    if (( ${precommands[(Ie)$word]} )); then
      after_precommand=1
      continue
    fi
    (( after_precommand )) && [[ $word == -* ]] && continue
    (( ${LCC_IGNORE[(Ie)$word]} || ${LCC_IGNORE[(Ie)${word:t}]} ))
    return
  done
  return 1
}

_lcc_preexec() {
  # $1 is the line as typed. A leading space keeps a command out of history
  # (setopt histignorespace); treat it as private and do not report it either.
  if [[ ${1-} == ' '* ]]; then
    typeset -g _lcc_cmd="" _lcc_start=""
    return 0
  fi
  typeset -g _lcc_cmd=${1:-${3-}}
  typeset -g _lcc_start=$EPOCHREALTIME
}

_lcc_precmd() {
  local ec=$?
  emulate -L zsh

  local cmd=$_lcc_cmd start=$_lcc_start
  _lcc_cmd=""
  _lcc_start=""

  local sock=${LCC_SOCKET:-}
  [[ -n $sock && -S $sock ]] || return $ec
  _lcc_report_env "$sock"

  [[ -n $cmd && -n $start ]] || return $ec
  # 146 = 128 + SIGTSTP: suspended with Ctrl-Z, the job has not finished.
  (( ec == 146 )) && return $ec

  local -F3 duration=$(( EPOCHREALTIME - start ))
  local min=${LCC_MIN_SECONDS:-10}
  [[ $min == <->(|.<->) ]] || min=10
  # A failure is a strong signal: report it after a much shorter run. Ctrl-C
  # (130) is not a failure and keeps the long threshold.
  if (( ec != 0 && ec != 130 )); then
    local fail_min=${LCC_MIN_FAIL_SECONDS:-2}
    [[ $fail_min == <->(|.<->) ]] || fail_min=2
    (( fail_min < min )) && min=$fail_min
  fi
  local quick=0
  if (( duration < min )); then
    # Too short to report, unless it is a failure that may be a port clash.
    (( ec != 0 && ec != 130 )) && _lcc_may_hold_port "$cmd" || return $ec
    quick=1
  fi
  _lcc_is_ignored "$cmd" && return $ec

  _lcc_event_json "$cmd" "$ec" "$duration" "$quick"
  _lcc_send "$REPLY" "$sock"

  return $ec
}

autoload -Uz add-zsh-hook
(( ${preexec_functions[(Ie)_lcc_preexec]} )) || add-zsh-hook preexec _lcc_preexec
(( ${precmd_functions[(Ie)_lcc_precmd]} )) || add-zsh-hook precmd _lcc_precmd
