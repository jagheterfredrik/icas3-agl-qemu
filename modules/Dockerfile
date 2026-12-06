# Build environment for out-of-tree modules against the AGL 4.4.162 kernel.
# gcc 8 (buster) is new enough for arm64 and old enough for 4.4's build system.
FROM debian:buster-slim
RUN printf 'deb http://archive.debian.org/debian buster main\ndeb http://archive.debian.org/debian buster-updates main\ndeb http://archive.debian.org/debian-security buster/updates main\n' > /etc/apt/sources.list \
 && apt-get -o Acquire::Check-Valid-Until=false update \
 && apt-get install -y --no-install-recommends gcc libc6-dev make bc bison flex libssl-dev xz-utils curl ca-certificates kmod \
 && rm -rf /var/lib/apt/lists/*
