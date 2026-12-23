#!/bin/bash
# Shared by boot.sh, prepare.sh and smoke.sh. Runs in ~/hlserver.

GAME=tf2/tf
SM=$GAME/addons/sourcemod
CONSOLE=$GAME/console.log
STEAM_CHECK=https://api.steampowered.com/ISteamApps/UpToDateCheck/v1/
MATCHA_API=${MATCHA_API:-https://api.matcha-bookable.com/v1}
required=0 # the version Steam last asked for

log() { echo "[pipeline] $*"; }

tf2_version() { tr -d '\r' <$GAME/steam.inf | sed -n 's/^PatchVersion=//p'; }

# ask_steam: 0 = up to date, 1 = outdated, 2 = no usable answer
ask_steam() {
  local answer version
  version=$(tf2_version)
  answer=$(curl -fsS --max-time 15 --retry 2 "$STEAM_CHECK?appid=440&version=$version&format=json")
  case $answer in
    *'"up_to_date":true'*) return 0 ;;
    *'"up_to_date":false'*)
      required=$(grep -oP '"required_version":\K[0-9]+' <<<"$answer" || echo 0)
      return 1
      ;;
  esac
  # Steam went quiet after an update: trust the version it asked for before.
  if [ "$required" -gt 0 ]; then
    [ "$version" -ge "$required" ]
    return
  fi
  return 2
}

# download_tf2 fetches only what changed. steamcmd cannot be used here: it would
# put back every stock map that the image leaves out, 9.7 GB, and fill the disk.
# Never add -validate: it opens every file for writing, so Docker copies all of
# TF2 first, for half an hour on a slow disk. DepotDownloader knows from its
# record in tf2/.DepotDownloader which files changed, and validates by itself
# when that record is missing or a download broke off.
download_tf2() {
  local result output=${DOWNLOAD_LOG:-/tmp/download-tf2.log}
  ./DepotDownloader -app 232250 -os linux -dir tf2 -filelist pipeline/tf2-files.txt -max-downloads 16 |
    grep --line-buffered -v '^Validating\|^ *[0-9.]*% ' | tee "$output"
  result=${PIPESTATUS[0]}
  # It also exits with 0 after skipping a whole part of TF2, which would leave
  # the new version number with the old game code.
  if grep -q 'unable to download\|not available from this account\|missing public subsection\|Unable to create install' "$output"; then
    return 1
  fi
  return "$result"
}
export -f download_tf2

# update_tf2 succeeds unless TF2 is known to be out of date and stays that way.
update_tf2() {
  local end=$((SECONDS + ${UPDATE_LIMIT:-360})) left answer wait broken=0
  # The number is the pause before a try. A try with nothing to download takes only
  # seconds, and Steam may offer the version it asks for a little later.
  for wait in ${UPDATE_WAITS:-0 30 60}; do
    ask_steam
    answer=$?
    # A download that broke off leaves old and new files side by side, whatever
    # steam.inf says, so only a complete download ends the loop after that.
    if [ $broken = 0 ]; then
      case $answer in
        0) log "TF2 $(tf2_version) is current"; return 0 ;;
        2) log "Steam does not answer, starting with TF2 $(tf2_version)"; return 0 ;;
      esac
    fi
    sleep "$wait"
    left=$((end - SECONDS))
    [ "$left" -gt 0 ] || break
    log "Updating TF2 $(tf2_version), Steam wants $required"
    if timeout -k 10 "$left" bash -c download_tf2; then
      broken=0
    else
      log "the download failed ($?)"
      broken=1
    fi
  done
  [ $broken = 0 ] && ask_steam
}

# get_private clones a private repository without leaving the token anywhere.
get_private() {
  local dir=matcha/$1
  [ -d "$dir/.git" ] && return
  for wait in ${CLONE_WAITS:-2 5 10 0}; do
    rm -rf "$dir"
    # shellcheck disable=SC2016 # git expands GH_PAT itself, so "ps" never shows it
    timeout -k 10 "${CLONE_LIMIT:-60}" \
      git -c credential.helper='!f() { echo username=x; echo "password=$GH_PAT"; }; f' \
      clone -q "https://github.com/Matcha-Bookable/$1.git" "$dir" && return
    sleep "$wait"
  done
  return 1
}

# copy_private puts the two private repositories in folder $1 over SourceMod and
# the game's configs. It copies what it can, and fails if anything was missing.
copy_private() {
  local result=0
  cp -RT "$1/matcha-plugins-tf2" $SM || result=1
  cp -RT "$1/matcha-cfgs-tf2" $GAME/cfg || result=1
  rm -rf $SM/.git $GAME/cfg/.git # nothing in the game's folders should be a repository
  cp -RT $GAME/cfg/scripts $GAME/scripts || result=1
  return $result
}

# public_ip prints this machine's address, by which v1 knows the booking.
public_ip() {
  curl -fsS --max-time 15 https://api.ipify.org || curl -fsS --max-time 15 https://checkip.amazonaws.com
}

# ask_v1 calls our API with these curl arguments. curl reads the key from stdin,
# so "ps" never shows it.
ask_v1() {
  printf 'header = "Authorization: Bearer %s"\n' "$MATCHA_API_KEY" | curl -sS -K - "$@"
}

# plugin_reported is true once v1 has accepted both the server details and the
# "started" status. The plugin prints one of these lines for each, also when v1
# answered with an error, so only the answer 200 counts.
plugin_reported() {
  local count
  count=$(grep -c '\[MatchaAPI\] HTTP request successful with response code: 200' $CONSOLE 2>/dev/null)
  [ "${count:-0}" -ge 2 ]
}

# end_booking tells v1 to close this booking, which also deletes this machine.
# v1 answers after it has collected the logs and demos and deleted the machine;
# asking again in the meantime would store the demos twice, so give it time.
# deploy/startup.sh has a copy of this for a machine without a usable image.
end_booking() {
  local code tries=${END_TRIES:-20}
  log "Ending the booking: $1"
  for _ in $(seq "$tries"); do
    code=$(ask_v1 -o /dev/null -w '%{http_code}' --connect-timeout 15 --max-time 120 -H 'Content-Type: application/json' \
      -d "{\"address\":\"$(public_ip)\",\"status\":\"1\"}" "$MATCHA_API/instance/updateserverstatus")
    [ "$code" = 200 ] && log "v1 closed the booking" && return
    log "v1 answered $code, trying again"
    sleep "${END_WAIT:-30}"
  done
  log "v1 did not accept the end of the booking after $tries tries, giving up"
  return 1
}

# watch_plugin returns 3 when it has ended the booking.
watch_plugin() {
  local end=$((SECONDS + ${PLUGIN_LIMIT:-480}))
  while [ $SECONDS -lt $end ]; do
    plugin_reported && log "The Matcha plugin has reported" && return
    sleep "${WATCH_EVERY:-5}"
  done
  end_booking "the Matcha plugin did not report in time" && return 3
}
