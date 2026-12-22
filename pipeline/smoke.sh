#!/bin/bash
# Proves that an image works: TF2 loads a map, and every plugin and extension
# runs. Run it with "--network none", so it can never touch a real booking, and
# with the private repositories mounted in /private.

# This starts our real plugins with real settings, so refuse to run with a
# network: without one, the IPv4 route table holds nothing but its header line,
# and every IPv6 route is on lo. That file is missing where IPv6 is off.
if [ "$(wc -l </proc/net/route)" != 1 ] || grep -qv ' lo$' /proc/net/ipv6_route 2>/dev/null; then
  echo '[pipeline] refusing to run with a network: start the container with "--network none"'
  exit 2
fi

cd "$HOME/hlserver" || exit 1
# shellcheck source=pipeline/lib.sh
. pipeline/lib.sh

MAP=cp_process_f12
SM=$GAME/addons/sourcemod
INPUT=/tmp/console
problems=0
problem() { log "PROBLEM: $*"; problems=$((problems + 1)); }
ask() { echo "$1" >&3; }

# The same copying that matcha-runner.sh does at boot.
cp -RT /private/matcha-plugins-tf2 $SM || { log "cannot copy /private/matcha-plugins-tf2"; exit 1; }
cp -RT /private/matcha-cfgs-tf2 $GAME/cfg || { log "cannot copy /private/matcha-cfgs-tf2"; exit 1; }
rm -rf $SM/.git $GAME/cfg/.git
cp -RT $GAME/cfg/scripts $GAME/scripts || { log "cannot copy the scripts folder of matcha-cfgs-tf2"; exit 1; }

rm -f $CONSOLE
mkfifo $INPUT
# Open for reading too: with TF2 as the only reader, writing after it crashed
# would block for good, and the crash would never be reported.
exec 3<>$INPUT
tf2/srcds_run -game tf -norestart -condebug +sv_pure 1 +map $MAP +servercfgfile server.cfg +maxplayers 24 <$INPUT >/dev/null 2>&1 &
tf2=$!

end=$((SECONDS + ${MAP_LIMIT:-300}))
until grep -q "^map  *: $MAP" $CONSOLE 2>/dev/null; do
  if ! kill -0 $tf2 2>/dev/null; then problem "TF2 stopped while starting"; break; fi
  if [ $SECONDS -ge $end ]; then problem "TF2 did not load $MAP in time"; break; fi
  sleep 5
  ask status
done

if [ $problems = 0 ]; then
  log "TF2 $(tf2_version) loaded $MAP after ${SECONDS}s"
  sleep "${SETTLE:-20}" # late plugins and delayed crashes
  if ! kill -0 $tf2 2>/dev/null; then
    problem "TF2 stopped after loading the map"
  else
    ask "sm plugins list"
    sleep 3
    kill -0 $tf2 2>/dev/null || problem "TF2 stopped after loading the map"

    # The last list only: configs may have printed one earlier.
    tac $CONSOLE | sed '/\[SM\] Listing [0-9]* plugins:/q' | tac | grep -P '^ +\d+ ' >/tmp/plugins
    log "$(wc -l </tmp/plugins) plugins listed"

    names=$(grep -v '^ *\(#\|$\)' pipeline/required-plugins.txt)
    if [ -z "$names" ]; then
      problem "no required plugins listed"
    else
      while read -r name; do
        grep -qP "^ +\d+ \"\Q$name\E\"" /tmp/plugins || problem "plugin is missing or not running: $name"
      done <<<"$names"
    fi

    while IFS= read -r line; do
      name=$(grep -oP '"\K[^"]+' <<<"$line" | head -1)
      grep -qxF "$name" pipeline/allowed-failures.txt || problem "plugin failed:$line"
    done < <(grep -P '^ +\d+ <' /tmp/plugins)
  fi

  while IFS= read -r line; do problem "$line"; done < <(grep -aoP '\[SM\] Unable to load extension.*' $CONSOLE | sort -u)
fi

if [ $problems = 0 ]; then
  log "PASSED"
  exit 0
fi
log "FAILED with $problems problem(s). SourceMod said:"
# This repository's build logs are public, and the console can show passwords,
# so only SourceMod's own messages are printed, and none that look private.
grep -aP '\[SM\]|\[META\]|Segmentation fault' $CONSOLE |
  grep -aviE 'password|passwd|api[ _-]?key|secret|token|auth|bearer|webhook|rcon|mysql|://' | tail -60
exit 1
