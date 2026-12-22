#!/bin/bash
# Checks the boot rules with fake versions of curl, DepotDownloader and git.
# shellcheck disable=SC2016,SC2329
cd "$(dirname "$0")/.." || exit 1
root=$PWD
failed=0

# world makes an empty server directory: TF2 at version $1, Steam wanting $2.
world() {
  dir=$(mktemp -d)
  export HOME=$dir STEAM_WANTS=$2 CALLS=$dir/calls
  mkdir -p "$dir/hlserver/tf2/tf" "$dir/bin"
  cp -R "$root/pipeline" "$dir/hlserver/"
  printf 'ClientVersion=1\r\nPatchVersion=%s\r\n' "$1" >"$dir/hlserver/tf2/tf/steam.inf"
  : >"$CALLS"

  cat >"$dir/bin/curl" <<'EOF'
#!/bin/bash
case "$*" in
  *UpToDateCheck*)
    [ "$STEAM_WANTS" = down ] && exit 28
    v=$(grep -oP 'version=\K[0-9]+' <<<"$*")
    if [ "$v" -ge "$STEAM_WANTS" ]; then echo '{"response":{"success":true,"up_to_date":true}}'
    else echo "{\"response\":{\"success\":true,\"up_to_date\":false,\"required_version\":$STEAM_WANTS}}"; fi ;;
  *ipify*) echo 203.0.113.9 ;;
  *updateserverstatus*)
    echo "end $(grep -oP '"address":"\K[^"]+' <<<"$*") $(cat)" >>"$CALLS"
    [ "$(grep -c '^end' "$CALLS")" -gt "${API_FAILS:-0}" ] && printf 200 || printf 500 ;;
esac
EOF
  cat >"$dir/hlserver/DepotDownloader" <<'EOF'
#!/bin/bash
echo download >>"$CALLS"
sleep "${DOWNLOAD_TAKES:-0}"
[ "$(grep -c "^download$" "$CALLS")" -gt "${DOWNLOAD_FAILS:-0}" ] || exit 8
printf 'PatchVersion=%s\r\n' "$STEAM_WANTS" >"$HOME/hlserver/tf2/tf/steam.inf"
EOF
  cat >"$dir/bin/git" <<'EOF'
#!/bin/bash
echo "git $*" >>"$CALLS"
[ -n "$GIT_FAILS" ] && exit 128
mkdir -p "${@: -1}/.git"
EOF
  echo 'echo runner >>"$CALLS"' >"$dir/hlserver/matcha-runner.sh"
  cat >"$dir/hlserver/tf2/srcds_run" <<'EOF'
#!/bin/bash
echo "tf2 $*" >>"$CALLS"
for _ in $(seq "${REPORTS:-0}"); do echo '[MatchaAPI] HTTP request successful with response code: 200'; done >>"$HOME/hlserver/tf2/tf/console.log"
sleep "${TF2_RUNS:-3}"
EOF
  chmod +x "$dir"/bin/* "$dir"/hlserver/{matcha-runner.sh,DepotDownloader} "$dir/hlserver/tf2/srcds_run"
}

boot() {
  PATH=$dir/bin:$PATH MATCHA_API_KEY=key GH_PAT=pat END_WAIT=0 CLONE_WAITS='0 0' PLUGIN_LIMIT=2 WATCH_EVERY=1 \
    bash "$dir/hlserver/pipeline/boot.sh" +map x >"$dir/out" 2>&1
}

expect() { # description, then a command that must succeed
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else
    echo "FAIL  $what"
    sed 's/^/      /' "$dir/out" "$CALLS"
    failed=1
  fi
}
called() { grep -q "$1" "$CALLS"; }
not() { ! "$@"; }
times() { [ "$(grep -c "$2" "$CALLS")" = "$1" ]; }

world 100 100; REPORTS=2 boot
expect "current version starts without a download" not called "^download$"
expect "arguments reach TF2, with a console file" called 'tf2 .*-condebug.*+map x'
expect "a server that reported is left alone" not called '^end'
expect "the token is not on a command line" not called pat

world 100 101; REPORTS=2 boot
expect "old version updates once, then starts" times 1 "^download$"
expect "it starts after the update" called '^tf2'

world 100 101; DOWNLOAD_FAILS=2 REPORTS=2 boot
expect "a failing update is tried three times" times 3 "^download$"
expect "the third try counts" called '^tf2'

world 100 101; DOWNLOAD_FAILS=9 boot
expect "a hopeless update ends the booking" called '^end 203.0.113.9 header = "Authorization: Bearer key"'
expect "and never starts TF2" not called '^tf2'

world 100 101; DOWNLOAD_TAKES=30 UPDATE_LIMIT=2 boot
expect "a hanging update is cut off" times 1 "^download$"
expect "and ends the booking" called '^end'

world 100 down; REPORTS=2 boot
expect "Steam being down does not stop a booking" called '^tf2'

world 100 100; GIT_FAILS=1 boot
expect "missing private plugins end the booking" called '^end'

world 100 100; REPORTS=1 TF2_RUNS=5 API_FAILS=2 boot
expect "a plugin that never reports ends the booking" called '^end'
expect "ending is repeated until v1 accepts it" times 3 '^end'

exit $failed
