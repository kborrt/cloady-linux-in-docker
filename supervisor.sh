#!/bin/sh
# Keep sshd, caddy, sing-box and cloudflared in one container.
# POSIX sh only (busybox ash) — the image ships without bash. A dead child is
# detected by polling /proc/<pid>/stat: kill -0 alone cannot distinguish a
# zombie from a live process, and `wait -n` support varies across busybox
# builds. Worst-case crash-detection delay is POLL_SECS seconds.
set -eu

POLL_SECS=2

stop_children() {
  [ -z "${CF_PID:-}" ] || kill "$CF_PID" 2>/dev/null || true
  [ -z "${SB_PID:-}" ] || kill "$SB_PID" 2>/dev/null || true
  [ -z "${CD_PID:-}" ] || kill "$CD_PID" 2>/dev/null || true
  [ -z "${SSHD_PID:-}" ] || kill "$SSHD_PID" 2>/dev/null || true
}

trap 'stop_children; exit 0' TERM INT

/usr/sbin/sshd -e -D &
SSHD_PID=$!
# Disguise gateway: serves /srv/site ( Warm Paws Rescue page + per-UUID
# subscription page) and reverse-proxies the secret WS path to sing-box.
caddy run --config /etc/caddy/Caddyfile --adapter caddyfile &
CD_PID=$!
sing-box run -c /etc/sing-box/config.json &
SB_PID=$!
# Token mode: ingress rules are managed remotely in the Cloudflare dashboard.
cloudflared tunnel --no-autoupdate run --token-file /run/cloudflared-token &
CF_PID=$!

# Any child exiting takes the whole container down so the platform restarts it.
proc_state() {
  line=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  line=${line#*) }
  printf '%s' "${line%% *}"
}

set +e
while :; do
  sleep "$POLL_SECS"
  for p in "$SSHD_PID" "$CD_PID" "$SB_PID" "$CF_PID"; do
    state=$(proc_state "$p")
    if [ -z "$state" ] || [ "$state" = "Z" ]; then
      wait "$p" 2>/dev/null
      status=$?
      set -e
      echo "FATAL: a service process exited (status ${status}); stopping container" >&2
      stop_children
      exit "$status"
    fi
  done
done
