# Schnell game server.
#
# build (from the repository root, so the image can see sim/ and engine/):
#   docker build -t schnell-server .
# run (players.json is kept in the volume; the developer docs are served on http://localhost:8080/docs/):
#   docker run -d --name schnell -p 7777:7777/udp -p 8080:8080 -v schnell-data:/data schnell-server
#   docker run -d --name schnell -p 7777:7777/udp -p 8080:8080 -v schnell-data:/data schnell-server -port:7777 -seed:1234

# --- build ---------------------------------------------------------------------------------
FROM debian:bookworm-slim AS build

# must match the compiler the code is developed with (`odin version`)
ARG ODIN_VERSION=dev-2026-10
ARG TARGETARCH=amd64

# clang links Odin programs on Linux; libenet-dev is the ENet library vendor:ENet links against
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl clang libc6-dev libenet-dev \
 && rm -rf /var/lib/apt/lists/*

RUN mkdir -p /opt/odin \
 && curl -fsSL "https://github.com/odin-lang/Odin/releases/download/${ODIN_VERSION}/odin-linux-${TARGETARCH}-${ODIN_VERSION}.tar.gz" \
    | tar xz --strip-components=1 -C /opt/odin
ENV PATH="/opt/odin:${PATH}"

WORKDIR /src
# only what the server imports: server -> sim -> engine/noise, engine/loaders
COPY server ./server
COPY sim ./sim
COPY engine ./engine
# .vox buildings are embedded into the server (sim/structures.odin)
COPY client/res ./client/res
# odin (LLVM) writes its object file next to -out, so the folder has to exist first
RUN mkdir -p /out && odin build server -o:speed -out:/out/schnell-server

# darkhttpd serves the developer docs; it's a single C file (not packaged in Debian), pinned to a release
ARG DARKHTTPD_VERSION=v1.16
RUN curl -fsSL "https://raw.githubusercontent.com/emikulic/darkhttpd/${DARKHTTPD_VERSION}/darkhttpd.c" -o /tmp/darkhttpd.c \
 && clang -O2 -o /out/darkhttpd /tmp/darkhttpd.c

# --- runtime -------------------------------------------------------------------------------
FROM debian:bookworm-slim

# libenet7: the ENet runtime library; tini: forwards docker stop's SIGTERM (-g: to the game server
# and the docs server) so they exit promptly
RUN apt-get update \
 && apt-get install -y --no-install-recommends libenet7 tini \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home /data schnell \
 && mkdir -p /data && chown schnell /data

COPY --from=build /out/schnell-server /usr/local/bin/schnell-server
COPY --from=build /out/darkhttpd /usr/local/bin/darkhttpd
COPY server/start.sh /usr/local/bin/start.sh

# developer docs at /docs/; the site root redirects there
COPY docs /srv/www/docs
RUN printf '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="0; url=/docs/"><title>Schnell</title><a href="/docs/">Schnell docs</a>\n' > /srv/www/index.html \
 && chmod +x /usr/local/bin/start.sh

# the server writes players.json to its working directory
WORKDIR /data
VOLUME /data
USER schnell

EXPOSE 7777/udp 8080/tcp
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/bin/start.sh"]
CMD ["-port:7777", "-seed:57"]
