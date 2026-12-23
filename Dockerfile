# The updater passes the exact base image it has just built and checked.
ARG BASE_IMAGE=ghcr.io/matcha-bookable/docker-tf2-server:latest

# DepotDownloader lets a booked server update itself without downloading the stock
# maps again. With its own record of what is installed it touches only the files
# that changed. Making that record opens every file for writing, which copies all
# of TF2, so it happens in this stage and never enters the final image.
FROM ${BASE_IMAGE} AS self-update
ARG DEPOTDOWNLOADER=3.4.0
ARG DEPOTDOWNLOADER_SHA256=a999dec66b4850fc961bd50366696d23c2d0fad7b18790e6a5647b2f19097a53
RUN cd $SERVER \
	&& curl -fsSL --retry 5 --retry-connrefused --max-time 120 -o dd.zip "https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_${DEPOTDOWNLOADER}/DepotDownloader-linux-x64.zip" \
	&& echo "$DEPOTDOWNLOADER_SHA256  dd.zip" | sha256sum -c - \
	&& unzip -q dd.zip DepotDownloader \
	&& chmod +x DepotDownloader \
	&& rm dd.zip
ADD --chown=tf2:tf2 ./pipeline/tf2-files.txt $SERVER/pipeline/
# The record is true only if nothing had to be downloaded. Otherwise Steam already
# has a newer version than the base image, and a wrong record would leave old files
# in place, so none is shipped: the server then checks every file, which is slower.
RUN cd $SERVER \
	&& if timeout 10m ./DepotDownloader -app 232250 -os linux -dir tf2 -filelist pipeline/tf2-files.txt -validate -max-downloads 16 >/tmp/record.log 2>&1 \
		&& grep '^Total downloaded: 0 bytes' /tmp/record.log; then \
		echo "self-update: the record of the installed files is complete"; \
	else \
		grep -v '^Validating\|^ *[0-9.]*% ' /tmp/record.log | tail -n 20; \
		echo "self-update: NO RECORD of the installed files, servers will update the slow way"; \
		rm -rf tf2/.DepotDownloader; \
	fi \
	&& mkdir -p tf2/.DepotDownloader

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

# A server that updates itself needs both. The record is empty if it could not be made.
COPY --from=self-update --chown=tf2:tf2 $SERVER/DepotDownloader $SERVER/
COPY --from=self-update --chown=tf2:tf2 $SERVER/tf2/.DepotDownloader $SERVER/tf2/.DepotDownloader/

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