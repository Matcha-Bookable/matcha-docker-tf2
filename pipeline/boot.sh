#!/bin/bash
# Starts a booked server from a pipeline image: update TF2 if Valve released a
# newer version, start it, and end the booking if our plugin never reports.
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
bash matcha-runner.sh

rm -f $CONSOLE
watch_plugin &
# -condebug writes the console to the file the watcher reads.
exec tf2/srcds_run -game tf -condebug -steam_dir ~/hlserver -steamcmd_script ~/hlserver/tf2_ds.txt "$@"
