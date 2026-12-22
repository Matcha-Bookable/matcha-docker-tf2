#!/bin/sh
cd $HOME/hlserver

# Set by the startup script of regions that use the new images.
[ "$MATCHA_PIPELINE" = 1 ] && exec bash pipeline/boot.sh "$@"

bash matcha-runner.sh

$SERVER/tf2/srcds_run -game tf -steam_dir ~/hlserver -steamcmd_script ~/hlserver/tf2_ds.txt $@