#!/bin/bash
# Proves that an image works: TF2 loads a map, and every plugin and extension
# runs. Run it with "--network none", so it can never touch a real booking, and
# with the private repositories mounted in /private.
cd "$HOME/hlserver" || exit 1
# shellcheck source=pipeline/lib.sh
. pipeline/lib.sh

MAP=cp_process_f12
SM=$GAME/addons/sourcemod
INPUT=/tmp/console
problems=0
problem() { log "PROBLEM: $*"; problems=$((problems + 1)); }
ask() { echo "$1" >$INPUT; }

# The same copying that matcha-runner.sh does at boot.
cp -RT /private/matcha-plugins-tf2 $SM
cp -RT /private/matcha-cfgs-tf2 $GAME/cfg
rm -rf $SM/.git $GAME/cfg/.git
cp -RT $GAME/cfg/scripts $GAME/scripts

rm -f $CONSOLE
mkfifo $INPUT
sleep infinity >$INPUT & # keeps the pipe open
tf2/srcds_run -game tf -norestart -condebug +sv_pure 1 +map $MAP +servercfgfile server.cfg +maxplayers 24 <$INPUT >/dev/null 2>&1 &
tf2=$!

end=$((SECONDS + ${MAP_LIMIT:-300}))
until grep -q "^map  *: $MAP" $CONSOLE 2>/dev/null; do
  if ! kill -0 $tf2 2>/dev/null; then problem "TF2 stopped while starting"; break; fi
  if [ $SECONDS -ge $end ]; then problem "TF2 did not load $MAP in time"; break; fi
  sleep 5
  timeout 5 bash -c "echo status >$INPUT"
done

if [ $problems = 0 ]; then
  log "TF2 $(tf2_version) loaded $MAP after ${SECONDS}s"
  sleep "${SETTLE:-20}" # late plugins and delayed crashes
  ask "sm plugins list"
  sleep 3
  kill -0 $tf2 2>/dev/null || problem "TF2 stopped after loading the map"

  # The last list only: configs may have printed one earlier.
  tac $CONSOLE | sed '/\[SM\] Listing [0-9]* plugins:/q' | tac | grep -P '^ +\d+ ' >/tmp/plugins
  log "$(wc -l </tmp/plugins) plugins listed"

  while read -r name; do
    grep -qP "^ +\d+ \"\Q$name\E\"" /tmp/plugins || problem "plugin is missing or not running: $name"
  done < <(grep -v '^#' pipeline/required-plugins.txt)

  while IFS= read -r line; do
    name=$(grep -oP '"\K[^"]+' <<<"$line" | head -1)
    grep -qxF "$name" pipeline/allowed-failures.txt || problem "plugin failed:$line"
  done < <(grep -P '^ +\d+ <' /tmp/plugins)

  while IFS= read -r line; do problem "$line"; done < <(grep -aoP '\[SM\] Unable to load extension.*' $CONSOLE | sort -u)
fi

if [ $problems = 0 ]; then
  log "PASSED"
  exit 0
fi
log "FAILED with $problems problem(s). SourceMod said:"
# This repository's build logs are public, and the console can show passwords,
# so only SourceMod's own messages are printed, and none that look private.
grep -aP '\[SM\]|\[META\]|Segmentation|signal' $CONSOLE |
  grep -avi 'password\|apikey\|api_key\|secret\|token\|rcon\|mysql\|://' | tail -60
exit 1
