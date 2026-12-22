#!/bin/bash
# Starts a booked server, on Google Cloud and on AWS. Fill in the two values in a
# copy outside this repository, which is public, then store the copy with:
#   base64 -w0 startup.sh | gh secret set GCP_PIPELINE_STARTUP -R Matcha-Bookable/matcha-api
#   base64 -w0 startup.sh | gh secret set AWS_PIPELINE_STARTUP -R Matcha-Bookable/matcha-api
export GH_PAT='FILL-IN'
export MATCHA_API_KEY='FILL-IN'

image=matcha/tf2:local # put on the disk by the updater
backup=ghcr.io/matcha-bookable/matcha-tf2:live

for wait in 5 10 20 0; do command -v docker >/dev/null || timeout 5m dnf install -y docker && break; sleep $wait; done
timeout 2m systemctl start docker
for _ in $(seq 30); do docker info >/dev/null 2>&1 && break; sleep 2; done

# Someone looking into a problem may run this script again. That must not end a
# match, so a running server is left alone. After a restart it is not running.
[ "$(docker inspect -f '{{.State.Running}}' tf2 2>/dev/null)" = true ] && exit 0

# Google's system blocks incoming traffic until it is told otherwise.
if command -v iptables >/dev/null; then
  iptables -w -A INPUT -p udp -m multiport --dports 27015,27020 -j ACCEPT
  iptables -w -A INPUT -p tcp -m multiport --dports 27015,27021,8080 -j ACCEPT
fi

# end_booking tells v1 to close this booking, which also deletes this machine. It
# is a copy of the one in pipeline/lib.sh: here the image may be what is missing.
end_booking() {
  local ip code
  for _ in $(seq 20); do
    ip=$(curl -fsS --max-time 15 https://api.ipify.org || curl -fsS --max-time 15 https://checkip.amazonaws.com)
    # curl reads the key from stdin, so "ps" never shows it.
    code=$(printf 'header = "Authorization: Bearer %s"\n' "$MATCHA_API_KEY" |
      curl -sS -K - -o /dev/null -w '%{http_code}' --connect-timeout 15 --max-time 120 -H 'Content-Type: application/json' \
        -d "{\"address\":\"$ip\",\"status\":\"1\"}" https://api.matcha-bookable.com/v1/instance/updateserverstatus)
    [ "$code" = 200 ] && echo "v1 closed the booking" && return
    echo "v1 answered $code, trying again"
    sleep 30
  done
  echo "v1 did not accept the end of the booking, giving up"
}

if ! docker image inspect $image >/dev/null 2>&1; then
  echo "No image on this disk, downloading it"
  image=$backup
  for wait in 20 40 0; do timeout 10m docker pull -q $image && break; sleep $wait; done
fi
# This fails without docker or without an image. It also fails when this machine
# was restarted: Google runs this script again then, and the name is still taken.
# Starting the old container instead would not help, because our plugin would set
# new passwords that nobody knows. Nobody can play here in any of these cases.
if ! docker run --pull never -dit --name tf2 --network host --log-opt max-size=50m --log-opt max-file=2 \
  -e MATCHA_PIPELINE=1 -e GH_PAT -e MATCHA_API_KEY $image; then
  # When this script runs twice at the same moment, this run fails because the
  # other one has started the server. That booking is fine.
  [ "$(docker inspect -f '{{.State.Running}}' tf2 2>/dev/null)" = true ] && exit 0
  echo "The server could not be started, ending the booking"
  end_booking
fi
