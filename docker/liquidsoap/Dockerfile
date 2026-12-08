FROM ubuntu:24.04
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends liquidsoap \
    && rm -rf /var/lib/apt/lists/*
COPY harbor.liq /harbor.liq
EXPOSE 18005
CMD ["liquidsoap", "/harbor.liq"]
