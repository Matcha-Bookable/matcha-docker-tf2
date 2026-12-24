#!/bin/bash
# Proves that an image works: TF2 loads a map, every plugin and extension runs,
# and StAC can report a player while a demo is recorded. Run it with "--network
# none", so it can never touch a real booking, and with the private repositories
# mounted in /private.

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
INPUT=/tmp/console
problems=0
problem() { log "PROBLEM: $*"; problems=$((problems + 1)); }
ask() { echo "$1" >&3; }

copy_private /private || { log "cannot copy everything from /private"; exit 1; }

# This outdated extension in matcha-plugins-tf2 switches StAC off: it replaces the
# one in the image, and StAC cannot load with it. Servers then run without StAC, so
# that must not hold up a TF2 update. Once the file is gone, StAC has to work.
STAC="Steph's AntiCheat [StAC]"
STAC_OFF=e250b58c1b0176e1535c780993613e66c062dce991a16512feaeed362ada7ad2
stac=on
if echo "$STAC_OFF  $SM/extensions/connect.ext.2.tf2.so" | sha256sum -c --status 2>/dev/null; then
  stac=off
  log "StAC is switched off in matcha-plugins-tf2, so it is not tested"
fi

rm -f $CONSOLE
mkfifo $INPUT
# Open for reading too: with TF2 as the only reader, writing after it crashed
# would block for good, and the crash would never be reported.
exec 3<>$INPUT
# TF2 ignores what it is told unless it has a terminal, so "script" gives it one.
script -qefc "tf2/srcds_run -game tf -norestart -condebug +tv_enable 1 +sv_pure 1 +map $MAP +servercfgfile server.cfg +maxplayers 24" \
  /dev/null <$INPUT >/dev/null 2>&1 &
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
        [ "$stac$name" != "off$STAC" ] || continue
        grep -qP "^ +\d+ \"\Q$name\E\"" /tmp/plugins || problem "plugin is missing or not running: $name"
      done <<<"$names"
    fi

    while IFS= read -r line; do
      name=$(grep -oP '"\K[^"]+' <<<"$line" | head -1)
      [ "$stac$name" != "off$STAC" ] || continue
      grep -qxF "$name" pipeline/allowed-failures.txt || problem "plugin failed:$line"
    done < <(grep -P '^ +\d+ <' /tmp/plugins)

    # Loading is not enough: with an outdated extension, StAC crashed TF2 in the
    # middle of games, whenever it reported a player. It also reports that it is
    # being unloaded, which needs no player. So this has to be the last check.
    if [ $stac = on ]; then
      ask "tv_record smoke"
      sleep 5
      ask "sm plugins unload stac"
      sleep 5
      if ! kill -0 $tf2 2>/dev/null; then
        problem "TF2 crashed when StAC reported something"
      elif ! grep -qs 'Demo file: smoke' $SM/logs/stac/*.log; then
        problem "StAC did not name the demo in its report, so this check proved nothing"
      fi
    fi
  fi

  while IFS= read -r line; do
    [[ $stac$line != 'off'*'Unable to load extension "connect.ext"'* ]] || continue
    problem "$line"
  done < <(grep -aoP '\[SM\] Unable to load extension.*' $CONSOLE | sort -u)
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
