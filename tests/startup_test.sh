#!/bin/bash
# Checks deploy/startup.sh with fake versions of every program it calls.
# shellcheck disable=SC2016,SC2329
cd "$(dirname "$0")/.." || exit 1
failed=0
ROOT_TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$ROOT_TMP"' EXIT
start() { # on-disk image? (yes|no), failed downloads, [failed docker installs: docker is missing]
  dir=$(mktemp -d "$ROOT_TMP/start.XXXX")
  export CALLS=$dir/calls ON_DISK=$1 PULL_FAILS=$2 DNF_FAILS=${3:-0}
  : >"$CALLS"
  printf '#!/bin/bash\necho "${0##*/} $*" >>"$CALLS"\n' | tee "$dir/systemctl" "$dir/sleep" "$dir/iptables" >/dev/null
  cat >"$dir/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >>"$CALLS"
case "$1" in
  inspect) # is the container tf2 running?
    [ "$*" = 'inspect -f {{.State.Running}} tf2' ] && [ -n "$CONTAINER$OTHER_RUN" ] || exit 1
    # OTHER_RUN: a second run of the script starts the server after the first check.
    [ "$CONTAINER" = running ] || { [ -n "$OTHER_RUN" ] && grep -q '^docker run' "$CALLS"; } && echo true || echo false ;;
  image) [ "$ON_DISK" = yes ] ;;
  pull) [ "$(grep -c '^docker pull' "$CALLS")" -gt "$PULL_FAILS" ] ;;
  run)
    [ -z "$RUN_FAILS$CONTAINER$OTHER_RUN" ] || exit 125 # also when the name is taken
    # Like the real one, it cannot start an image that is not there.
    [ "$ON_DISK" = yes ] || [ "$(grep -c '^docker pull' "$CALLS")" -gt "$PULL_FAILS" ] || exit 125 ;;
esac
EOF
  cat >"$dir/dnf" <<'EOF'
#!/bin/bash
echo "dnf $*" >>"$CALLS"
[ "$(grep -c '^dnf' "$CALLS")" -gt "$DNF_FAILS" ] && mv "${0%/*}/docker.new" "${0%/*}/docker"
EOF
  cat >"$dir/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >>"$CALLS"
case "$*" in
  *ipify*) [ -z "$IPIFY_DOWN" ] && echo 203.0.113.9 ;;
  *checkip.amazonaws.com*) echo 203.0.113.9 ;;
  *updateserverstatus*)
    read -r key
    echo "$key" >>"$CALLS.stdin"
    [ "$(grep -c '^curl .*updateserverstatus' "$CALLS")" -gt "${API_FAILS:-0}" ] && printf 200 || printf 500 ;;
esac
EOF
  cat >"$dir/timeout" <<'EOF'
#!/bin/bash
echo "timeout $*" >>"$CALLS"
shift
"$@"
EOF
  chmod +x "$dir"/*
  [ -z "$3" ] || mv "$dir/docker" "$dir/docker.new"
  # Only the fakes and these tools can be found, never the real docker or dnf.
  for tool in seq grep mv; do ln -s "$(command -v $tool)" "$dir/$tool"; done
  PATH=$dir "$BASH" deploy/startup.sh </dev/null >/dev/null 2>&1
}
expect() {
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; cat "$CALLS"; failed=1; fi
}
not() { ! "$@"; }
starts() { grep '^docker run' "$CALLS" | grep -q -- "MATCHA_PIPELINE=1 .* $1\$"; }
pulls() { [ "$(grep -c '^docker pull' "$CALLS")" = "$1" ]; }
installs() { [ "$(grep -c '^dnf install -y docker$' "$CALLS")" = "$1" ]; }
hands_over() { grep '^docker run' "$CALLS" | grep -q -- " -e $1 "; }
calls_v1() { grep -q '^curl .*matcha-bookable' "$CALLS"; }
# The request that ends the booking of this address, sent $1 times.
ends() { [ "$(grep -c '^curl .*{"address":"203.0.113.9","status":"1"}.*/v1/instance/updateserverstatus$' "$CALLS")" = "$1" ]; }
no_key_shown() { ! grep -q 'FILL-IN' "$CALLS"; }
key_on_stdin() { grep -q '^header = "Authorization: Bearer FILL-IN"$' "$CALLS.stdin"; }

start yes 0
expect "the image on the disk is used" starts matcha/tf2:local
expect "nothing is downloaded" pulls 0
expect "a normal start calls nothing at v1" not calls_v1
start no 2
expect "a missing image is downloaded, with retries" pulls 3
expect "and used" starts ghcr.io/matcha-bookable/matcha-tf2:live
expect "each download has a time limit" test "$(grep -c '^timeout 10m docker pull' "$CALLS")" = 3
expect "and docker run does not download by itself" grep -q '^docker run --pull never ' "$CALLS"
expect "keys are not on a command line" no_key_shown
expect "the GitHub token is handed to the server" hands_over GH_PAT
expect "and the API key" hands_over MATCHA_API_KEY
expect "a start after a download calls nothing at v1" not calls_v1
start yes 0 2
expect "a missing docker is installed, with retries" installs 3
expect "each install has a time limit" test "$(grep -c '^timeout 5m dnf install' "$CALLS")" = 3
expect "and so has starting docker" grep -q '^timeout 2m systemctl start docker$' "$CALLS"
expect "and the server starts" starts matcha/tf2:local
expect "and nothing is called at v1" not calls_v1

# Running the script by hand on a live server must not end the match.
CONTAINER=running start yes 0
expect "a running server is not started again" not grep -q '^docker run' "$CALLS"
expect "and its booking goes on" not calls_v1
expect "and the firewall is not changed again" not grep -q '^iptables' "$CALLS"
CONTAINER=stopped start yes 0
expect "a restarted machine, with its server stopped, ends the booking once" ends 1

OTHER_RUN=1 start yes 0
expect "a second run at the same moment tries to start the server" grep -q '^docker run' "$CALLS"
expect "and leaves the other one's booking alone" not calls_v1

# A machine that cannot start the server ends its booking.
start no 99
expect "no image: three downloads are tried" pulls 3
expect "no image: the booking ends once" ends 1
expect "with the key on stdin" key_on_stdin
expect "and on no command line" no_key_shown
start yes 0 99
expect "no docker: the booking ends once" ends 1
expect "with the key on no command line" no_key_shown
RUN_FAILS=1 API_FAILS=2 start yes 0
expect "docker run fails: ending is repeated until v1 accepts it" ends 3
expect "30 seconds apart" test "$(grep -c '^sleep 30$' "$CALLS")" = 2
expect "with the key on no command line" no_key_shown
RUN_FAILS=1 API_FAILS=99 start yes 0
expect "and given up after 20 tries" ends 20
RUN_FAILS=1 IPIFY_DOWN=1 start yes 0
expect "the address also comes from the second service" ends 1
exit $failed
