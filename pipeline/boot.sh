#!/bin/bash
# Starts a booked server from a pipeline image: update TF2 if Valve released a
# newer version, start it, and end the booking if our plugin never reports or
# TF2 stops for good.
cd "$HOME/hlserver" || exit 1
# shellcheck source=pipeline/lib.sh
. pipeline/lib.sh

if ! update_tf2; then
  end_booking "TF2 could not be updated"
  exit 1
fi
if ! get_private matcha-plugins-tf2 || ! get_private matcha-cfgs-tf2; then
  end_booking "the private plugins could not be downloaded"
  exit 1
fi
bash pipeline/prepare.sh

rm -f $CONSOLE
watch_plugin &
watchdog=$!
trap : INT # Ctrl-C in this terminal stops TF2, not this script
# -condebug writes the console to the file the watchdog reads. TF2 keeps this
# terminal. srcds_run starts TF2 again after a crash, so when it returns, TF2 has
# stopped for good. Nothing starts this container again, so the booking is over.
tf2/srcds_run -game tf -condebug -steam_dir ~/hlserver -steamcmd_script ~/hlserver/tf2_ds.txt "$@"

{ kill $watchdog; wait $watchdog; } 2>/dev/null
[ $? = 3 ] || end_booking "TF2 stopped" # 3: the watchdog has ended it already
