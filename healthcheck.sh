#!/bin/sh
# Container health: sshd port, Caddy gateway port and sing-box port reachable,
# cloudflared process alive. Used by the Docker HEALTHCHECK.
set -e

nc -z 127.0.0.1 "${SSH_PORT:-22}" || exit 1
nc -z 127.0.0.1 "${PORT:-3000}" || exit 1
nc -z 127.0.0.1 10000 || exit 1
pgrep cloudflared >/dev/null 2>&1 || exit 1
exit 0
