# Schnell game server.
#
# build (from the repository root, so the image can see sim/ and src/):
#   docker build -t schnell-server .
# run (players.json is kept in the volume):
#   docker run -d --name schnell -p 7777:7777/udp -v schnell-data:/data schnell-server
#   docker run -d --name schnell -p 7777:7777/udp -v schnell-data:/data schnell-server -port:7777 -seed:1234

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
# only what the server imports: server -> sim -> src/noise, src/loaders
COPY server ./server
COPY sim ./sim
COPY src ./src
# .vox buildings are embedded into the server (sim/structures.odin)
COPY game/res ./game/res
# odin (LLVM) writes its object file next to -out, so the folder has to exist first
RUN mkdir -p /out && odin build server -o:speed -out:/out/schnell-server

# --- runtime -------------------------------------------------------------------------------
FROM debian:bookworm-slim

# libenet7: the ENet runtime library; tini: forwards docker stop's SIGTERM so the server exits promptly
RUN apt-get update \
 && apt-get install -y --no-install-recommends libenet7 tini \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home /data schnell \
 && mkdir -p /data && chown schnell /data

COPY --from=build /out/schnell-server /usr/local/bin/schnell-server

# the server writes players.json to its working directory
WORKDIR /data
VOLUME /data
USER schnell

EXPOSE 7777/udp
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/schnell-server"]
CMD ["-port:7777", "-seed:57"]
