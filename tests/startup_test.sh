#!/bin/bash
# Checks deploy/startup.sh with a fake docker.
# shellcheck disable=SC2016,SC2329
cd "$(dirname "$0")/.." || exit 1
failed=0
start() { # on-disk image? (yes|no), failed downloads
  dir=$(mktemp -d)
  export CALLS=$dir/calls ON_DISK=$1 PULL_FAILS=$2
  : >"$CALLS"
  printf '#!/bin/bash\n:\n' | tee "$dir/systemctl" "$dir/sleep" "$dir/iptables" >/dev/null
  cat >"$dir/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >>"$CALLS"
case "$1" in
  image) [ "$ON_DISK" = yes ] ;;
  pull) [ "$(grep -c '^docker pull' "$CALLS")" -gt "$PULL_FAILS" ] ;;
esac
EOF
  chmod +x "$dir"/*
  PATH=$dir:$PATH bash deploy/startup.sh >/dev/null 2>&1
}
expect() {
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; cat "$CALLS"; failed=1; fi
}
starts() { grep '^docker run' "$CALLS" | grep -q -- "MATCHA_PIPELINE=1 .* $1\$"; }
pulls() { [ "$(grep -c '^docker pull' "$CALLS")" = "$1" ]; }

start yes 0
expect "the image on the disk is used" starts matcha/tf2:local
expect "nothing is downloaded" pulls 0
start no 2
expect "a missing image is downloaded, with retries" pulls 3
expect "and used" starts ghcr.io/matcha-bookable/matcha-tf2:live
expect "keys are not on a command line" test -z "$(grep 'FILL-IN' "$CALLS")"
exit $failed
