#!/bin/bash
# Checks the boot rules with fake versions of everything that contacts a service.
# shellcheck disable=SC2016,SC2329
cd "$(dirname "$0")/.." || exit 1
root=$PWD
failed=0
unset MATCHA_PIPELINE
ROOT_TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$ROOT_TMP"' EXIT

# world makes an empty server directory: TF2 at version $1, Steam wanting $2.
world() {
  dir=$(mktemp -d "$ROOT_TMP/world.XXXX")
  export HOME=$dir STEAM_WANTS=$2 CALLS=$dir/calls COMMANDS=$dir/commands REAL_PATH=$PATH
  game=$dir/hlserver/tf2/tf
  mkdir -p "$game"/{addons/sourcemod/plugins,cfg,scripts} "$dir/bin"
  cp -R "$root/pipeline" "$dir/hlserver/"
  cp "$root/tf.sh" "$dir/hlserver/"
  printf 'ClientVersion=1\r\nPatchVersion=%s\r\n' "$1" >"$game/steam.inf"
  : >"$CALLS"
  : >"$COMMANDS"

  # The boot finds no program outside this folder. Each one, fake or real, writes
  # down its command line, which is what "ps" shows to everyone on the machine.
  cat >"$dir/bin/record" <<'EOF'
#!/bin/bash
name=${0##*/}
echo "$name $*" >>"$COMMANDS"
real=$(PATH=$REAL_PATH type -P "$name")
# Only these start other programs of the boot, which must be found here too.
case $name in bash | sh | timeout) ;; *) PATH=$REAL_PATH ;; esac
exec "$real" "$@"
EOF
  for tool in bash cat chmod cp grep mkdir mv rm sed seq sh sleep tee timeout tr; do
    ln -s record "$dir/bin/$tool"
  done
  cat >"$dir/bin/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >>"$COMMANDS"
echo "curl $*" >>"$CALLS"
case "$*" in
  *UpToDateCheck*)
    [ "$STEAM_WANTS" = down ] && exit 28
    [ -n "$STEAM_DOWN_AFTER" ] && [ "$(grep -c "^download" "$CALLS")" -ge "$STEAM_DOWN_AFTER" ] && exit 28
    v=$(grep -oP 'version=\K[0-9]+' <<<"$*")
    if [ "$v" -ge "$STEAM_WANTS" ]; then echo '{"response":{"success":true,"up_to_date":true}}'
    else echo "{\"response\":{\"success\":true,\"up_to_date\":false,\"required_version\":$STEAM_WANTS}}"; fi ;;
  *ipify*) echo 203.0.113.9 ;;
  *updateserverstatus*)
    echo "end $(grep -oP '"address":"\K[^"]+' <<<"$*") $(cat)" >>"$CALLS"
    [ "$(grep -c '^end' "$CALLS")" -gt "${API_FAILS:-0}" ] && printf 200 || printf 500 ;;
  *instance/details/*)
    echo "details $(grep -oP 'details/\K\S+' <<<"$*") $(cat)" >>"$CALLS"
    [ -z "$NO_BOOKING" ] || exit 22
    echo "{\"bookingid\":42,\"instance\":\"${INSTANCE:-sgp-test}\",\"address\":\"203.0.113.9\",\"status\":\"starting\",\"caller\":\"1\"}" ;;
  *.smx | *maps.txt)
    file=$(grep -oP -- '-o \K\S+' <<<"$*")
    if [[ -n $SILENT && $* == *$SILENT* ]]; then echo half >"$file"; exit 28; fi
    echo new >"$file" ;;
esac
EOF
  cat >"$dir/hlserver/DepotDownloader" <<'EOF'
#!/bin/bash
echo "DepotDownloader $*" >>"$COMMANDS"
echo download >>"$CALLS"
sleep "${DOWNLOAD_TAKES:-0}"
n=$(grep -c "^download$" "$CALLS")
# A broken download writes the new steam.inf before it stops, as DepotDownloader can.
if [ "$n" -le "${DOWNLOAD_BREAKS:-0}" ]; then
  printf 'PatchVersion=%s\r\n' "$STEAM_WANTS" >"$HOME/hlserver/tf2/tf/steam.inf"
  exit 8
fi
# DepotDownloader can skip a whole depot and still exit 0, printing why.
if [ "$n" -le "${DEPOT_SKIPS:-0}" ]; then
  printf 'PatchVersion=%s\r\n' "$STEAM_WANTS" >"$HOME/hlserver/tf2/tf/steam.inf"
  echo "${DEPOT_LINE:-No valid depot key for 232256, unable to download.}"
  exit 0
fi
[ "$n" -gt "${DOWNLOAD_FAILS:-0}" ] || exit 8
printf 'PatchVersion=%s\r\n' "$STEAM_WANTS" >"$HOME/hlserver/tf2/tf/steam.inf"
EOF
  cat >"$dir/bin/git" <<'EOF'
#!/bin/bash
echo "git $*" >>"$COMMANDS"
echo "git $*" >>"$CALLS"
[ -n "$GIT_FAILS" ] && exit 128
[ -n "$GIT_HANGS" ] && sleep 30
repo=${*: -1}
mkdir -p "$repo"/{.git,plugins,comp,scripts}
case $repo in
  *plugins*) echo private >"$repo/plugins/private.smx" ;;
  *cfgs*)
    echo private >"$repo/server.cfg"
    echo private >"$repo/scripts/private.nut"
    echo old >"$repo/comp/maps.txt" ;;
esac
EOF
  cat >"$dir/bin/python3" <<'EOF'
#!/bin/bash
echo "python3 $*" >>"$COMMANDS"
echo "webhook $* key=$MATCHA_API_KEY" >>"$CALLS"
EOF
  echo 'echo runner >>"$CALLS"' >"$dir/hlserver/matcha-runner.sh"
  cat >"$dir/hlserver/tf2/srcds_run" <<'EOF'
#!/bin/bash
echo "srcds_run $*" >>"$COMMANDS"
echo "tf2 $*" >>"$CALLS"
sleep 0.5 # TF2 creates its console file a moment after it starts
{
  for _ in $(seq "${ERRORS:-0}"); do echo '[MatchaAPI] HTTP request successful with response code: 500'; done
  for _ in $(seq "${REPORTS:-0}"); do echo '[MatchaAPI] HTTP request successful with response code: 200'; done
} >>"$HOME/hlserver/tf2/tf/console.log"
sleep "${TF2_RUNS:-0}"
echo "tf2 ended" >>"$CALLS"
[ -z "$CTRL_C" ] || kill -INT 0 # reaches every program of this terminal
kill -INT $$ # Valve's script ends itself like this, also after a normal exit
EOF
  chmod +x "$dir"/bin/* "$dir"/hlserver/{matcha-runner.sh,DepotDownloader} "$dir/hlserver/tf2/srcds_run"
}

boot() {
  # The limit is short only where it has to run out. A plugin that reports ends the
  # wait itself, and on a slow machine its report can take longer than 2 seconds.
  local limit=2
  [ "${REPORTS:-0}" -lt 2 ] || limit=30
  PATH=$dir/bin MATCHA_PIPELINE=1 MATCHA_API_KEY=fake-api-key GH_PAT=fake-github-token \
    END_WAIT=0 CLONE_WAITS='0 0' UPDATE_WAITS="${UPDATE_WAITS:-0 0 0}" PLUGIN_LIMIT=$limit WATCH_EVERY=1 \
    MATCHA_API=http://127.0.0.1:9 DOWNLOAD_LOG="$dir/download.log" \
    "$(command -v setsid)" --wait "$BASH" "$dir/hlserver/tf.sh" +map x </dev/null >"$dir/out" 2>&1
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
logged() { grep -q "$1" "$dir/out"; }
ran() { grep -q -- "$1" "$COMMANDS"; }
while_running() { sed '/^tf2 ended/q' "$CALLS" | grep -q "$1"; }
holds() { [ "$(cat "$game/$1" 2>/dev/null)" = "$2" ]; }

world 100 100; REPORTS=2 TF2_RUNS=3 boot
expect "current version starts without a download" not called "^download$"
expect "arguments reach TF2, with a console file" called 'tf2 .*-condebug.*+map x'
expect "a server that reported is left alone while it runs" not while_running '^end'
expect "and the watchdog has seen the report" logged 'plugin has reported'
expect "when TF2 stops for good, the booking ends once" times 1 '^end 203.0.113.9 header = "Authorization: Bearer fake-api-key"'
expect "and the reason is logged" logged 'Ending the booking: TF2 stopped'

# What the old runner did, on the same boot.
expect "the old runner is not used" not called '^runner'
expect "the private plugins are in place" holds addons/sourcemod/plugins/private.smx private
expect "the private configs are in place" holds cfg/server.cfg private
expect "and their scripts folder" holds scripts/private.nut private
expect "no .git folder is copied" test ! -e "$game/cfg/.git" -a ! -e "$game/addons/sourcemod/.git"
expect "matcha-host is downloaded" holds addons/sourcemod/plugins/matcha-host.smx new
expect "the map list is downloaded" holds cfg/comp/maps.txt new
expect "the ozfortress plugin stays out of other regions" not called 'ozf_bans'
expect "v1 is asked for the booking" called '^details 203.0.113.9 header = "Authorization: Bearer fake-api-key"'
expect "the webhook server gets the number, and the key from the environment" called '^webhook webhook_server.py 42 key=fake-api-key$'

# Every program of a boot that also updates TF2.
world 100 101; REPORTS=2 INSTANCE=syd-test boot
for name in curl git python3 DepotDownloader srcds_run timeout cp; do
  expect "the command line of $name was recorded" ran "^$name "
done
expect "the GitHub token is on no command line" not ran fake-github-token
expect "the API key is on no command line" not ran fake-api-key
expect "every curl call has a time limit" test -z "$(grep '^curl' "$COMMANDS" | grep -v -- '--max-time')"
expect "old version updates once, then starts" times 1 "^download$"
expect "it starts after the update" called '^tf2'
expect "the update opens only files that changed" not ran 'DepotDownloader .*-validate'
expect "the boot output has no warnings" not logged 'integer expression\|: line [0-9]*:'
expect "a server in Sydney gets the ozfortress plugin" holds addons/sourcemod/plugins/ozf_bans.smx new

for region in mel per nzl; do
  world 100 100; REPORTS=2 INSTANCE=$region-test boot
  expect "and one in $region" holds addons/sourcemod/plugins/ozf_bans.smx new
done

world 100 100; SILENT=maps.txt REPORTS=2 boot
expect "a map list that breaks off keeps the old one" holds cfg/comp/maps.txt old
expect "and leaves no half file" test -z "$(find "$game" -name 'maps.txt?*')"
expect "and is logged" logged 'maps.txt'
expect "the next steps still run" called '^webhook'
expect "and TF2 starts" called '^tf2'

world 100 100; SILENT=matcha-host.smx REPORTS=2 boot
expect "a plugin that breaks off is not loaded" test ! -e "$game/addons/sourcemod/plugins/matcha-host.smx"
expect "and TF2 starts" called '^tf2'

world 100 100; NO_BOOKING=1 REPORTS=2 boot
expect "without an answer from v1 there is no webhook server" not called '^webhook'
expect "and that is logged" logged 'v1 .*booking'
expect "and TF2 starts" called '^tf2'

world 100 101; DOWNLOAD_FAILS=2 REPORTS=2 boot
expect "a failing update is tried three times" times 3 "^download$"
expect "the third try counts" called '^tf2'

world 100 101; DOWNLOAD_FAILS=9 UPDATE_WAITS='0 1 1' boot
expect "a hopeless update ends the booking" called '^end 203.0.113.9 header = "Authorization: Bearer fake-api-key"'
expect "and never starts TF2" not called '^tf2'
expect "with a pause before each new try" test "$(grep -c '^sleep 1$' "$COMMANDS")" = 2

world 100 101; DOWNLOAD_TAKES=30 UPDATE_LIMIT=2 boot
expect "a hanging update is cut off" times 1 "^download$"
expect "and ends the booking" called '^end'

world 100 down; REPORTS=2 boot
expect "Steam being down does not stop a booking" called '^tf2'

world 100 100; GIT_FAILS=1 boot
expect "missing private plugins end the booking" called '^end'
expect "and never start TF2" not called '^tf2'

world 100 100; SECONDS=0; GIT_HANGS=1 CLONE_LIMIT=1 boot
expect "a hanging GitHub is cut off" test $SECONDS -lt 20
expect "and tried again" times 2 '^git'
expect "and ends the booking" called '^end'

world 100 100; REPORTS=1 TF2_RUNS=5 API_FAILS=2 boot
expect "a plugin that never reports ends the booking" while_running '^end'
expect "ending is repeated until v1 accepts it, and not again when TF2 stops" times 3 '^end'

world 100 100; REPORTS=1 ERRORS=3 TF2_RUNS=4 boot
expect "an answer of 500 is no report" while_running '^end'

world 100 100; REPORTS=1 TF2_RUNS=5 API_FAILS=99 END_TRIES=2 boot
expect "a booking end that v1 never accepts is logged as given up" logged 'giving up'
expect "and is tried again when TF2 stops, only the set number of times" times 4 '^end'

world 100 100; REPORTS=1 boot
sleep 3 # longer than the watchdog waits
expect "TF2 stopping before the report ends the booking once" times 1 '^end'
expect "with TF2 as the reason" logged 'Ending the booking: TF2 stopped'

world 100 100; REPORTS=2 CTRL_C=1 boot
expect "TF2 stopped with Ctrl-C ends the booking once" times 1 '^end'

world 100 100; rm "$dir/hlserver/tf2/srcds_run"; boot
expect "a missing TF2 program ends the booking once" times 1 '^end'

# A download that breaks off after writing the new steam.inf must not count as done.
world 100 101; DOWNLOAD_BREAKS=1 REPORTS=2 boot
expect "a broken download is followed by a second download" times 2 "^download$"
expect "and then TF2 starts" called '^tf2'

world 100 101; DOWNLOAD_BREAKS=9 REPORTS=2 boot
expect "a download that always breaks is tried three times" times 3 "^download$"
expect "and the booking is ended" called '^end'
expect "and TF2 never starts" not called '^tf2'

world 100 101; DOWNLOAD_BREAKS=1 STEAM_DOWN_AFTER=1 REPORTS=2 boot
expect "a broken download with Steam down still downloads again" times 2 "^download$"
expect "and then TF2 starts" called '^tf2'

# DepotDownloader exits 0 after skipping a depot: that is a broken download too.
world 100 101; DEPOT_SKIPS=1 REPORTS=2 boot
expect "a skipped depot is followed by a second download" times 2 "^download$"
expect "and then TF2 starts" called '^tf2'

world 100 101; DEPOT_SKIPS=9 REPORTS=2 boot
expect "a depot that is always skipped is tried three times" times 3 "^download$"
expect "and the booking is ended" called '^end'
expect "and TF2 never starts" not called '^tf2'

for line in 'Depot 232256 is not available from this account.' \
  'Depot 232256 missing public subsection or manifest section.' \
  'No valid depot key for 232256, unable to download.' \
  'Error: Unable to create install directories!'; do
  world 100 101; DEPOT_SKIPS=1 DEPOT_LINE=$line REPORTS=2 boot
  expect "a second download follows: $line" times 2 "^download$"
done

# Without MATCHA_PIPELINE, tf.sh runs the server as before and touches nothing else.
world 100 100
env -u MATCHA_PIPELINE HOME="$dir" SERVER="$dir/hlserver" PATH="$dir/bin" \
  sh "$dir/hlserver/tf.sh" +map x >"$dir/out" 2>&1
expect "tf.sh without the variable runs the runner" called '^runner'
expect "and starts srcds with the arguments, without -condebug" called '^tf2 -game tf .*+map x'
expect "and no console file is asked for" not called 'tf2 .*-condebug'
expect "and makes no curl, git or DepotDownloader call" not called '^curl\|^git\|^download'
expect "and ends no booking" not called '^end'

# webhook_server.py itself. Its log upload is caught before it leaves.
webhook() { # the arguments it is started with
  python3 - "$root/webhook_server.py" "$@" >"$dir/out" 2>&1 <<'EOF'
import io, os, runpy, subprocess, sys, types

sys.argv = sys.argv[1:]
sys.modules["requests"] = types.ModuleType("requests")
server = runpy.run_path(sys.argv[0], run_name="webhook_server")
os.chdir = lambda path: None
os.listdir = lambda path: ["test.log"]
os.path.isfile = lambda path: True
subprocess.run = lambda args, **more: print("args", *args, "\nstdin", more.get("input"))
request = types.SimpleNamespace(
    path="/upload-storage",
    headers={"Authorization": "Bearer " + os.environ["CALLER_KEY"]},
    wfile=io.BytesIO(), send_response=lambda code: print("answer", code),
    send_header=lambda *header: None, end_headers=lambda: None,
)
server["Handler"].do_POST(request)
EOF
}
world 100 100
CALLER_KEY=key-from-env MATCHA_API_KEY=key-from-env webhook 42
expect "the webhook server takes the key from the environment" logged '^answer 200'
expect "and uploads the logs of its booking" logged '^args curl .*bookingID=42 .*file=@test.log'
expect "with the key for curl on stdin" logged '^stdin Authorization: Bearer key-from-env$'
expect "and not on its command line" not logged '^args .*key-from-env'
CALLER_KEY=key-from-argument MATCHA_API_KEY=key-from-env webhook 42 key-from-argument
expect "a key given as second argument still counts" logged '^answer 200'
expect "and is used for the upload" logged '^stdin Authorization: Bearer key-from-argument$'

exit $failed
