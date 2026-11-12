#!/bin/sh
# container entry point: the developer docs over HTTP on 8080 (https://schnell.fly.dev/docs/ on Fly.io)
# and the game server on UDP; arguments are passed to the game server (e.g. -port:7777 -seed:57)
darkhttpd /srv/www --port 8080 &
exec /usr/local/bin/schnell-server "$@"
