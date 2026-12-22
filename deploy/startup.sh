#!/bin/bash
# Starts a booked server, on Google Cloud and on AWS. Fill in the two values in a
# copy outside this repository, which is public, then store the copy with:
#   base64 -w0 startup.sh | gh secret set GCP_PIPELINE_STARTUP -R Matcha-Bookable/matcha-api
#   base64 -w0 startup.sh | gh secret set AWS_PIPELINE_STARTUP -R Matcha-Bookable/matcha-api
export GH_PAT='FILL-IN'
export MATCHA_API_KEY='FILL-IN'

image=matcha/tf2:local # put on the disk by the updater
backup=ghcr.io/matcha-bookable/matcha-tf2:live

for wait in 5 10 20 0; do command -v docker >/dev/null || dnf install -y docker && break; sleep $wait; done
systemctl start docker
for _ in $(seq 30); do docker info >/dev/null 2>&1 && break; sleep 2; done

# Google's system blocks incoming traffic until it is told otherwise.
if command -v iptables >/dev/null; then
  iptables -w -A INPUT -p udp -m multiport --dports 27015,27020 -j ACCEPT
  iptables -w -A INPUT -p tcp -m multiport --dports 27015,27021,8080 -j ACCEPT
fi

if ! docker image inspect $image >/dev/null 2>&1; then
  echo "No image on this disk, downloading it"
  image=$backup
  for wait in 5 10 20 40 0; do docker pull -q $image && break; sleep $wait; done
fi
docker run -dit --name tf2 --network host --log-opt max-size=50m --log-opt max-file=2 \
  -e MATCHA_PIPELINE=1 -e GH_PAT -e MATCHA_API_KEY $image
