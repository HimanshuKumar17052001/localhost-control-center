# Localhost Control Center: tells the app what a coding agent is doing.
#
# Coding agents run this from their own hooks, set up by Connect in the app's menu:
#
#   /bin/zsh -f "$HOME/Library/Application Support/LocalhostControlCenter/lcc-agent.zsh" claude PermissionRequest
#
# It reads the hook's JSON on stdin and passes it unchanged to the app over a private
# socket (mode 0600, this user only). For a permission prompt it waits up to
# LCC_AGENT_WAIT seconds (default 60) for the decision clicked in the notch and
# prints it in the agent's own format. Without a decision it prints nothing, and the
# agent asks in the terminal as usual. Nothing is ever approved without that click.
#
# It never fails the hook: when the app is not running, it exits at once, quietly.
#
# Besides the hook's JSON it sends the agent's process ids, the names of the app it
# runs in ($__CFBundleIdentifier, $TERM_PROGRAM) and, under tmux or WezTerm, its pane
# ($TMUX_PANE with the server's socket from $TMUX, $WEZTERM_PANE), so a click on the
# agent's toast can bring it forward. Nothing else from the environment.
#
# Settings, as environment variables:
#   LCC_AGENT_WAIT     seconds to wait for a decision in the notch (0-3600, default 60)
#   LCC_AGENT_SOCKET   where the app listens

_lcc_agent_main() {
  emulate -L zsh
  setopt extended_glob
  local agent=${1:-} event=${2:-}
  # Only names it knows: both end up in the JSON line below.
  [[ $agent == (claude|codex|kiro|gemini|cursor) && $event == [A-Za-z]## ]] || return 0

  local sock=${LCC_AGENT_SOCKET:-$HOME/Library/Application Support/LocalhostControlCenter/agents.sock}
  local payload
  # Read the whole event even when the app is away, so the agent never blocks on a full pipe.
  payload=$(cat 2>/dev/null)
  [[ -S $sock ]] || return 0

  # One line per event: JSON keeps line breaks inside strings escaped, so the others
  # are only layout. Anything that is not an object is sent as an empty one.
  (( ${#payload} <= 1500000 )) || payload='{}'
  payload=${payload//$'\n'/ }
  payload=${payload//$'\r'/ }
  [[ $payload == [[:space:]]#'{'* ]] || payload='{}'

  local wait=0
  [[ $event == PermissionRequest ]] && wait=${LCC_AGENT_WAIT:-60}
  [[ $wait == <0-3600> ]] || wait=60

  # The agent is the parent (it ran this directly) or the grandparent (through a
  # shell). Both are named now: this helper and that shell are gone by the time the
  # app looks, the agent is not.
  local parent=$PPID grandparent=
  grandparent=$(ps -o ppid= -p $parent 2>/dev/null)
  grandparent=${grandparent//[^0-9]/}

  # The app the agent runs in, for when the process tree leads to none (tmux): macOS
  # names the app that started the shell, and most terminals name themselves. A click
  # on the agent's toast brings that app forward. Plain names only.
  local app=${__CFBundleIdentifier:-} term=${TERM_PROGRAM:-}
  [[ $app == [A-Za-z0-9._-]## && ${#app} -le 128 ]] || app=
  [[ $term == [A-Za-z0-9._-]## && ${#term} -le 64 ]] || term=
  # Under tmux or WezTerm, the agent's own pane: the click goes there.
  local pane=${TMUX_PANE:-} server=${${TMUX:-}%%,*} wez=${WEZTERM_PANE:-}
  [[ $pane == %[0-9](#c1,8) && $server == /[A-Za-z0-9/._-]## && ${#server} -le 200 && $server != *..* ]] || { pane=; server=; }
  [[ $wez == [0-9](#c1,9) ]] || wez=

  zmodload zsh/net/socket 2>/dev/null || return 0
  zsocket $sock 2>/dev/null || return 0
  local fd=$REPLY reply=
  print -r -u $fd -- "{\"v\":1,\"agent\":\"$agent\",\"event\":\"$event\",\"wait\":$wait,\"ppid\":$parent,\"gppid\":${grandparent:-0},\"app\":\"$app\",\"term\":\"$term\",\"tmuxPane\":\"$pane\",\"tmuxSocket\":\"$server\",\"weztermPane\":\"$wez\",\"payload\":$payload}" 2>/dev/null
  if (( wait > 0 )) && read -r -t $wait -u $fd reply 2>/dev/null && [[ -n $reply ]]; then
    print -r -- $reply
  fi
  exec {fd}>&- 2>/dev/null
  return 0
}

_lcc_agent_main "$@"
# Gemini CLI reads a hook's output as JSON; an empty object changes nothing.
[[ ${1:-} == gemini ]] && print -r -- '{}'
exit 0
