#!/bin/bash
# Does the work of matcha-runner.sh for pipeline images, after boot.sh has
# fetched the private repositories: puts them in place, downloads what changes
# often, and starts the webhook server. Nothing here stops the boot. If our
# plugin cannot work after this, the watchdog in boot.sh ends the booking.
cd "$HOME/hlserver" || exit 1
# shellcheck source=pipeline/lib.sh
. pipeline/lib.sh

# fetch downloads $2 to the file $1. It keeps the old file, if there is one,
# unless the new one arrives whole and in time.
fetch() {
  if curl -fsSL --max-time 20 --retry 1 -o "$1.part" "$2" && [ -s "$1.part" ]; then
    mv "$1.part" "$1"
  else
    rm -f "$1.part"
    log "${1##*/} could not be downloaded, going on without it"
  fi
}

copy_private matcha || log "some private files are missing, going on without them"

fetch $SM/plugins/matcha-host.smx https://github.com/Matcha-Bookable/sourcepawn-matcha-host/raw/main/plugins/matcha-host.smx
fetch $GAME/cfg/comp/maps.txt https://fastdl.avanlcy.hk/_maps.txt # for the map downloader

ip=$(public_ip)
answer=$(ask_v1 -f --max-time 15 --retry 2 "$MATCHA_API/instance/details/$ip")
booking=$(grep -oP '"bookingid": *\K[0-9]+' <<<"$answer")
instance=$(grep -oP '"instance": *"\K[^"]+' <<<"$answer")

# ozfortress requires its ban list on servers in Australia and New Zealand.
case $instance in
  syd* | mel* | per* | nzl*)
    [ -f $SM/plugins/ozf_bans.smx ] ||
      fetch $SM/plugins/ozf_bans.smx https://github.com/ozfortress/ozf-bans-enforcement/raw/refs/heads/main/plugins/ozf_bans.smx
    ;;
esac

# v1 calls this server when the booking ends, to store the logs and demos. It
# reads the API key from the environment.
if [ -n "$booking" ]; then
  log "This is booking $booking on $instance, address $ip"
  python3 webhook_server.py "$booking" >>webhook.log 2>&1 &
else
  log "v1 did not tell the booking of address $ip: its logs and demos will not be stored"
fi
