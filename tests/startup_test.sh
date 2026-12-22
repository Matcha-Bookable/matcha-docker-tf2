#!/bin/bash
# Checks deploy/startup.sh with a fake docker.
# shellcheck disable=SC2016,SC2329
cd "$(dirname "$0")/.." || exit 1
failed=0
ROOT_TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$ROOT_TMP"' EXIT
start() { # on-disk image? (yes|no), failed downloads, [failed docker installs: docker is missing]
  dir=$(mktemp -d "$ROOT_TMP/start.XXXX")
  export CALLS=$dir/calls ON_DISK=$1 PULL_FAILS=$2 DNF_FAILS=${3:-0}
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
  cat >"$dir/dnf" <<'EOF'
#!/bin/bash
echo "dnf $*" >>"$CALLS"
[ "$(grep -c '^dnf' "$CALLS")" -gt "$DNF_FAILS" ] && mv "${0%/*}/docker.new" "${0%/*}/docker"
EOF
  chmod +x "$dir"/*
  [ -z "$3" ] || mv "$dir/docker" "$dir/docker.new"
  # Only the fakes and these tools can be found, never the real docker or dnf.
  for tool in seq grep mv; do ln -s "$(command -v $tool)" "$dir/$tool"; done
  PATH=$dir "$BASH" deploy/startup.sh >/dev/null 2>&1
}
expect() {
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; cat "$CALLS"; failed=1; fi
}
starts() { grep '^docker run' "$CALLS" | grep -q -- "MATCHA_PIPELINE=1 .* $1\$"; }
pulls() { [ "$(grep -c '^docker pull' "$CALLS")" = "$1" ]; }
installs() { [ "$(grep -c '^dnf install -y docker$' "$CALLS")" = "$1" ]; }
hands_over() { grep '^docker run' "$CALLS" | grep -q -- " -e $1 "; }

start yes 0
expect "the image on the disk is used" starts matcha/tf2:local
expect "nothing is downloaded" pulls 0
start no 2
expect "a missing image is downloaded, with retries" pulls 3
expect "and used" starts ghcr.io/matcha-bookable/matcha-tf2:live
expect "keys are not on a command line" test -z "$(grep 'FILL-IN' "$CALLS")"
expect "the GitHub token is handed to the server" hands_over GH_PAT
expect "and the API key" hands_over MATCHA_API_KEY
start yes 0 2
expect "a missing docker is installed, with retries" installs 3
expect "and the server starts" starts matcha/tf2:local
exit $failed
