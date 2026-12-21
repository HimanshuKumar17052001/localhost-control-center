#!/bin/zsh
# The app updates itself, with nobody at the Mac: real copies of the debug build, a disk
# image and a local folder in place of GitHub and the tap.
#
#   swift build && ./Tests/update/run.zsh [folder for the app]
#
# The copy has its own identifier, home and settings, never takes the keyboard, and is
# deleted afterwards. Its widget shows at the notch for some minutes: moving it closes its
# panel, and then it updates although "it waits" expects that it does not.
emulate -L zsh
setopt extended_glob null_glob
zmodload zsh/datetime
cd ${0:A:h}/../..
readonly id=dev.localhostcontrolcenter.updatetest work=${$(mktemp -d /tmp/lcc-update.XXXXXX):A}
readonly apps=${1:-$work/Applications} home=$work/home feed=$work/feed
readonly app="$apps/LCC Update Test.app" program="$apps/LCC Update Test.app/Contents/MacOS/LocalhostControlCenter"
mkdir -p $apps $home/Library $feed
failed=0

check() { if eval "$2"; then print "PASS  $1"; else print "FAIL  $1  ${3:+$(eval $3)}"; (( ++failed )); fi }
soon() { local end=$(( EPOCHREALTIME + $1 )); while (( EPOCHREALTIME < end )); do eval "$2" && return 0; sleep 0.3; done; eval "$2" }
running() { pgrep -f -- "^$program" | head -1 }
version() { /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist" }
front() { lsappinfo info -only name "$(lsappinfo front)" }
# Another process than the one started runs, in this version.
replaced() { local now="$(running)"; [[ -n "$now" && "$now" != "$pid" && "$(version 2>/dev/null)" == $1 ]] }
same() { [[ -n "$pid" && "$(running)" == "$pid" && "$(version)" == $1 ]] }
quit() { local pid=$(running); [[ -n $pid ]] && kill $pid; soon 10 '[[ -z $(running) ]]'; defaults delete $id 2>/dev/null }
trap 'quit; pkill -f -- "--finish-update.*$work"; rm -rf "$app" $work' EXIT

# bundle <where> <version> [program]
bundle() {
  rm -rf "$1"; mkdir -p "$1"/Contents/{MacOS,Resources}
  cp ${3:-.build/debug/LocalhostControlCenter} "$1/Contents/MacOS/LocalhostControlCenter"
  cp Resources/Info.plist "$1/Contents/"; cp shell/*.zsh Resources/AppIcon.icns "$1/Contents/Resources/"
  /usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $id" -c "Set CFBundleShortVersionString $2" "$1/Contents/Info.plist"
  codesign --force --sign - "$1" 2>/dev/null
}
# release <version> [program]: what GitHub and the tap would offer
release() {
  local image=$feed/LocalhostControlCenter-$1.dmg
  rm -rf $work/stage $feed/*; mkdir $work/stage
  bundle $work/stage/LocalhostControlCenter.app $1 $2
  hdiutil create -volname "LCC Update Test" -srcfolder $work/stage -format UDZO -ov -quiet $image
  local sum=$(shasum -a 256 $image)
  print -r -- "cask \"x\" do
  version \"$1\"
  sha256 \"${sum%% *}\"
end" > $feed/cask.rb
  print -r -- "{\"tag_name\":\"v$1\",\"html_url\":\"https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v$1\",\"draft\":false,\"prerelease\":false,\"body\":\"A test.\"}" > $feed/latest.json
}
# start <more arguments>: version 0.0.1, as someone has it
start() {
  bundle $app 0.0.1; print '[]' > $work/ports.json
  open -n -g --env CFFIXED_USER_HOME=$home --env HOME=$home --env KUBECONFIG=$home/none $app --args -updateFeedURL file://$feed/latest.json \
    -updateCheckDelay 1 -updateQuietDelay 2 -playSounds NO -dockerSocketPath $home/none.sock -demoPortsFile $work/ports.json -prodCheckOffered YES -warnDiskAlmostFull NO -demoNeverKey YES -welcomeDone YES "$@"
  soon 60 '[[ -n $(running) ]]'; pid=$(running)
}

print "== a new version"
release 0.0.2; start; before=$(front)
check "it is installed with no click" 'soon 120 "replaced 0.0.2"' 'version'
check "nothing is left of the update" 'soon 60 "! pgrep -f -- \"--finish-update.*$work\" >/dev/null"'
check "the app in front stayed there" '[[ "$(front)" == "$before" ]]' 'print -r -- "$before -> $(front)"'
check "it is whole" 'codesign --verify --strict "$app"'
check "and it does not start over" 'pid=$(running); sleep 12; same 0.0.2'
quit

print "== while the panel is open"
start --open-panel -demoKeepsPanelOpen YES
check "it waits" 'sleep 25; same 0.0.1' 'version'
quit

print "== turned off"
start -installUpdates NO
check "nothing is installed" 'sleep 15; same 0.0.1' 'version'
quit

print "== a version that does not start"
print 'int main(void) { return 1; }' > $work/broken.c; cc -o $work/broken $work/broken.c
release 0.0.2 $work/broken; start
check "the one before it comes back" 'soon 150 "replaced 0.0.1"' 'version'
check "and the broken one is not tried again" 'pid=$(running); sleep 20; same 0.0.1 && [[ "$(defaults read $id skippedUpdate)" == 0.0.2 ]]' 'version; defaults read $id'
quit

print "$failed failed"
exit $(( failed > 0 ))
