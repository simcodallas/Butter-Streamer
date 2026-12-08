FROM ubuntu:24.04
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends icecast2 \
    && rm -rf /var/lib/apt/lists/*
COPY icecast.xml /etc/icecast.xml
EXPOSE 8000
# The package binary refuses some root-only paths; the dev config logs to /tmp and does not drop privileges.
CMD ["icecast2", "-c", "/etc/icecast.xml"]
