# The updater passes the exact base image it has just built and checked.
ARG BASE_IMAGE=ghcr.io/matcha-bookable/docker-tf2-server:latest
FROM ${BASE_IMAGE}
LABEL maintainer="avan"

USER root
# A dropped download is retried instead of failing the whole build.
RUN echo 'Acquire::Retries "3";' >/etc/apt/apt.conf.d/80-retries \
	&& printf 'tries = 3\nwaitretry = 5\ntimeout = 60\nretry_connrefused = on\nretry_on_http_error = 429,500,502,503,504\n' >/etc/wgetrc.build \
	&& apt-get update \
	&& apt-get install -y python3 python3-pip curl \
	&& pip install requests \
	&& rm -rf /var/lib/apt/lists/* /etc/apt/apt.conf.d/80-retries
# wget reads this file while building only, because an ARG is not part of the finished image.
ARG WGETRC=/etc/wgetrc.build

USER tf2
ENV GH_PAT=""
ENV MATCHA_API_KEY=""

# Lets a booked server update itself without downloading the stock maps again.
ARG DEPOTDOWNLOADER=3.4.0
ARG DEPOTDOWNLOADER_SHA256=a999dec66b4850fc961bd50366696d23c2d0fad7b18790e6a5647b2f19097a53
RUN cd $SERVER \
	&& wget -nv -O dd.zip "https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_${DEPOTDOWNLOADER}/DepotDownloader-linux-x64.zip" \
	&& echo "$DEPOTDOWNLOADER_SHA256  dd.zip" | sha256sum -c - \
	&& unzip -q dd.zip DepotDownloader \
	&& chmod +x DepotDownloader \
	&& rm dd.zip

ADD --chown=tf2:tf2 ./pipeline $SERVER/pipeline/
ADD --chown=tf2:tf2 ./sourcemod.sh ./matcha-build.sh ./matcha-runner.sh ./webhook_server.py ./tf.sh ./parse_demo $SERVER/

RUN chmod +x $SERVER/sourcemod.sh \
	$SERVER/matcha-build.sh \
	$SERVER/matcha-runner.sh \
	$SERVER/tf.sh \
	$SERVER/parse_demo 
	
RUN echo "=== Starting sourcemod.sh ===" && \
	$SERVER/sourcemod.sh && \
	echo "=== Starting matcha-build.sh ===" && \
	$SERVER/matcha-build.sh && \
	echo "=== Completed ==="

EXPOSE 27015/udp 27015/tcp 27021/tcp 27020/udp 8080/tcp

WORKDIR /home/$USER/hlserver

ENTRYPOINT ["./tf.sh"]
CMD ["+sv_pure", "1", "+map", "cp_process_f12", "+servercfgfile", "server.cfg", "+maxplayers", "24", "-enablefakeip"]