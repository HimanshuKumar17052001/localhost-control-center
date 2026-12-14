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
#   LCC_PROD_CHECK   "off" turns the production check off in this shell
#   LCC_PROD_FILE    the app's list of production contexts (written while the check
#                    is turned on in the app)
#
# Production check, off until turned on in the app: Enter on a kubectl or helm
# command that changes a cluster (apply, delete, patch, scale, drain, rollout
# restart; helm upgrade, uninstall) whose context is marked production asks
# "Run it? [y/N]" first. y runs it, Enter or n does not, any other key leaves it on
# the line. It reads two small files with zsh builtins and lets the command run on
# any problem, or when the check takes over 50 ms.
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
: ${LCC_PROD_FILE:="$HOME/Library/Application Support/LocalhostControlCenter/prod-check"}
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

# Builds the event line. Args: command, exit code, duration, 1 for a quick failure
# sent only because it may be a port clash, and the production context the user
# confirmed the command for. Result in $REPLY.
_lcc_event_json() {
  emulate -L zsh
  local cmd cwd term=null extra=""
  _lcc_json_escape "$1"; cmd=$REPLY
  _lcc_json_escape "$PWD"; cwd=$REPLY
  if [[ -n ${TERM_PROGRAM:-} ]]; then
    _lcc_json_escape "$TERM_PROGRAM"; term="\"$REPLY\""
  fi
  (( ${4:-0} )) && extra=",\"quick\":true"
  if [[ -n ${5:-} ]]; then
    _lcc_json_escape "$5"; extra+=",\"prod_context\":\"$REPLY\""
  fi
  REPLY="{\"type\":\"command_finished\",\"command\":\"$cmd\",\"exit_code\":$2,\"duration\":$3,\"cwd\":\"$cwd\",\"term_program\":$term,\"shell_pid\":$$,\"finished_at\":$EPOCHREALTIME$extra}"
}

# True when the line runs kubectl or helm with a verb that changes the cluster.
_lcc_prod_changes() {
  emulate -L zsh
  setopt extendedglob
  local -a words positional
  words=(${(z)1})
  local i=1 w prog
  while (( i <= ${#words} )) && [[ ${words[i]} == [[:alpha:]_][[:alnum:]_]#=* ]]; do (( i++ )); done
  prog=${${(Q)words[i]:-}:t}
  [[ $prog == kubectl || $prog == helm ]] || return 1
  local -a takes_value=(-n --namespace --context --kube-context --kubeconfig --cluster --user -l --selector -o --output -c --container -s --server --token --as)
  for (( i++; i <= ${#words}; i++ )); do
    w=${(Q)words[i]}
    if [[ $w == -* ]]; then
      [[ $w != *=* ]] && (( ${takes_value[(Ie)$w]} )) && (( i++ ))
      continue
    fi
    positional+=$w
    (( ${#positional} >= 2 )) && break
  done
  if [[ $prog == kubectl ]]; then
    [[ ${positional[1]-} == (apply|delete|patch|scale|drain) ]] && return 0
    [[ ${positional[1]-} == rollout && ${positional[2]-} == restart ]] && return 0
  else
    [[ ${positional[1]-} == (upgrade|uninstall) ]] && return 0
  fi
  return 1
}

# The kubectl context the line will use: --context (helm: --kube-context) on the line,
# else current-context from --kubeconfig, or the first configured file that sets it. Result in
# $REPLY; returns 1 when it is not known.
_lcc_kube_context() {
  emulate -L zsh
  setopt extendedglob
  local -a words files
  words=(${(z)1})
  local i w file content context raw_file kube_file
  for (( i = 1; i <= ${#words}; i++ )); do
    case ${words[i]} in '--'|'&&'|'||'|';'|'|'|'&') break ;; esac
    w=${(Q)words[i]}
    case $w in
      --context=*|--kube-context=*) context=${w#*=} ;;
      --context|--kube-context) (( i++ )); context=${(Q)words[i]-} ;;
      --kubeconfig=*) raw_file=${words[i]#*=} ;;
      --kubeconfig)
        (( i++ ))
        raw_file=${words[i]-}
        [[ $raw_file == '~/'* ]] && raw_file=${(q)HOME}/${raw_file#\~/}
        ;;
    esac
  done
  if [[ -n $context ]]; then
    REPLY=$context
    return 0
  fi
  if [[ -n $raw_file ]]; then
    # Resolve common home-relative paths without evaluating the command line.
    kube_file=${(Q)raw_file}
    case $raw_file in
      '$HOME/'*|'"$HOME/'*|'${HOME}/'*|'"${HOME}/'*) kube_file=$HOME/${kube_file#*/} ;;
    esac
    files=("$kube_file")
  else
    files=(${(s.:.)${KUBECONFIG:-$HOME/.kube/config}})
  fi
  for file in $files; do
    [[ -f $file && -r $file ]] || continue
    content=$(<$file) 2>/dev/null || continue
    if [[ $content == (#b)(|*$'\n')current-context:[[:blank:]]#([^$'\n']#)(|$'\n'*) ]]; then
      REPLY=${match[2]%%[[:blank:]]#}
      REPLY=${${REPLY#[\"\']}%[\"\']}
      [[ -n $REPLY ]] && return 0
    fi
  done
  return 1
}

# True when the app's file says the check is on and lists context $1.
_lcc_prod_marked() {
  emulate -L zsh
  [[ -f $LCC_PROD_FILE && -r $LCC_PROD_FILE ]] || return 1
  local -a lines
  lines=("${(@f)$(<$LCC_PROD_FILE)}") 2>/dev/null || return 1
  [[ ${lines[1]-} == on ]] || return 1
  (( ${lines[2,-1][(Ie)$1]} ))
}

# Enter: asks before a production change, then runs the line as usual.
_lcc_prod_accept_line() {
  emulate -L zsh
  local start=$EPOCHREALTIME context key
  typeset -g _lcc_prod_confirmed=""
  if [[ ${LCC_PROD_CHECK:-} != off ]] && _lcc_prod_changes "$BUFFER" && _lcc_kube_context "$BUFFER"; then
    context=$REPLY
    # Too slow (a huge kubeconfig) or not production: run it as typed.
    if (( EPOCHREALTIME - start < 0.05 )) && _lcc_prod_marked "$context" && (( EPOCHREALTIME - start < 0.05 )); then
      zle -I
      print -r -- "LCC: this changes production (context: $context)."
      print -rn -- "Run it? [y/N] "
      read -k 1 key
      print
      case $key in
        [yY])
          typeset -g _lcc_prod_confirmed=$context ;;
        $'\n'|$'\r'|[nN])
          print -r -- "Not run."
          BUFFER=""
          zle .accept-line
          return 0 ;;
        *)
          zle reset-prompt
          return 0 ;;
      esac
    fi
  fi
  zle _lcc_prod_next_accept_line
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
  # A production change the user confirmed is reported whatever its duration.
  local prod=${_lcc_prod_confirmed-}
  typeset -g _lcc_prod_confirmed=""
  # Quick: shorter than the threshold, sent only because it may matter (a port
  # clash, a confirmed production change). The app shows it only for that reason.
  local quick=0
  if (( duration < min )); then
    if [[ -z $prod ]]; then
      (( ec != 0 && ec != 130 )) && _lcc_may_hold_port "$cmd" || return $ec
    fi
    quick=1
  fi
  _lcc_is_ignored "$cmd" && return $ec

  _lcc_event_json "$cmd" "$ec" "$duration" "$quick" "$prod"
  _lcc_send "$REPLY" "$sock"

  return $ec
}

autoload -Uz add-zsh-hook
(( ${preexec_functions[(Ie)_lcc_preexec]} )) || add-zsh-hook preexec _lcc_preexec
(( ${precmd_functions[(Ie)_lcc_precmd]} )) || add-zsh-hook precmd _lcc_precmd

# Wrap Enter once, keeping any accept-line another plugin defined.
zmodload -i zsh/zleparameter 2>/dev/null
if [[ -o zle ]] && (( ${+widgets} )) && (( ! ${+widgets[_lcc_prod_next_accept_line]} )); then
  if [[ ${widgets[accept-line]-} == user:* ]]; then
    zle -A accept-line _lcc_prod_next_accept_line
  else
    zle -A .accept-line _lcc_prod_next_accept_line
  fi
  zle -N accept-line _lcc_prod_accept_line
fi
