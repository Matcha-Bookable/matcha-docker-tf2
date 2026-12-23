#!/bin/bash
set -e

cd $HOME/hlserver/tf2/tf

mm_url=$(wget -q -O - "https://www.metamodsource.net/downloads.php?branch=stable" | grep -oP -m1 "https://[a-z.]+/mmsdrop/[0-9.]+/mmsource-(.*)-linux.tar.gz")
sm_url=$(wget -q -O - "https://www.sourcemod.net/downloads.php?branch=stable" | grep -oP -m1 'https://github\.com/alliedmodders/sourcemod/releases/download/[0-9.]+/sourcemod-.*?-linux\.tar\.gz')

wget -nv $mm_url
wget -nv $sm_url

# Shown on the build page, so a bad SourceMod release can be traced.
sha256sum ./*.tar.gz | tee "$HOME/hlserver/versions.txt"

tar -xvzf mmsource-*-linux.tar.gz
tar -xvzf sourcemod-*-linux.tar.gz

rm *.tar.gz

# prevent automatic map switch
rm addons/sourcemod/plugins/{nextmap.smx,funcommands.smx,funvotes.smx}