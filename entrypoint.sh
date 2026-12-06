#!/bin/sh
# entrypoint: validate env vars -> provision SSH user/keys -> render configs
# (sshd / sing-box / subscription page) -> hand off to the supervisor.
# Protocol & disguise follow the singbox-cf-node reference project:
# VLESS+WS on 127.0.0.1:10000 behind a Caddy disguise gateway.
# Every service parameter is injected via environment variables at container
# creation time; nothing is baked into the image.
set -eu

log() { printf '[entrypoint] %s\n' "$*"; }
fatal() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

# ---------- required variables ----------
[ -n "${SINGBOX_UUID:-}" ] || fatal "SINGBOX_UUID env var is required"
# A malformed UUID would make sing-box refuse to start while SSH keeps
# working — a confusing half-alive state. Fail fast instead.
printf '%s' "$SINGBOX_UUID" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' \
  || fatal "SINGBOX_UUID is not a valid UUID: ${SINGBOX_UUID}"

# SSH needs at least one credential source; otherwise the container would be
# unreachable over SSH no matter how healthy it looks.
[ -n "${SSH_PASSWORD:-}" ] || [ -n "${SSH_PUBKEY:-}" ] \
  || fatal "provide SSH_PASSWORD and/or SSH_PUBKEY (at least one)"

# Tunnel: token mode only. The token is the single Cloudflare credential;
# routing rules (Public Hostname) live in the Cloudflare dashboard.
[ -n "${TUNNEL_TOKEN:-}" ] \
  || fatal "TUNNEL_TOKEN is required (copy the tunnel token from the Cloudflare Zero Trust dashboard)"

SSH_PORT="${SSH_PORT:-22}"
SSH_USER="${SSH_USER:-root}"
# Reference project default: secret WebSocket path /ray.
WS_PATH="${WS_PATH:-/ray}"
case "$WS_PATH" in
  /*) ;;
  *) WS_PATH="/$WS_PATH" ;;
esac
WS_PATH=$(printf '%s' "$WS_PATH" | tr -cd 'A-Za-z0-9/._-')
[ -n "$WS_PATH" ] || WS_PATH="/ray"

# Caddy gateway port (disguise site + subscription page + WS routing).
GATEWAY_PORT="${PORT:-3000}"
# Aliases consumed by the Caddyfile {$...} placeholders at Caddy start.
PORT="$GATEWAY_PORT"
UUID="$SINGBOX_UUID"
export PORT UUID WS_PATH

# ---------- SSH host keys (persist via the /etc/ssh volume) ----------
if [ ! -f /etc/ssh/ssh_host_ed25519_key ]; then
  log "generating SSH host keys"
  ssh-keygen -A
fi

# ---------- SSH user / auth ----------
if [ "$SSH_USER" != "root" ]; then
  if ! id "$SSH_USER" >/dev/null 2>&1; then
    adduser -D -s /bin/sh "$SSH_USER"
  fi
  if [ "${SSH_SUDO:-yes}" = "yes" ]; then
    printf '%s ALL=(ALL) NOPASSWD:ALL\\n' "$SSH_USER" > "/etc/sudoers.d/${SSH_USER}"
    chmod 440 "/etc/sudoers.d/${SSH_USER}"
  fi
fi
if [ -n "${SSH_PASSWORD:-}" ]; then
  printf '%s:%s\n' "$SSH_USER" "$SSH_PASSWORD" | chpasswd
fi
if [ -n "${SSH_PUBKEY:-}" ]; then
  HOME_DIR=$(getent passwd "$SSH_USER" | cut -d: -f6)
  mkdir -p "${HOME_DIR}/.ssh"
  printf '%s\n' "$SSH_PUBKEY" > "${HOME_DIR}/.ssh/authorized_keys"
  chmod 700 "${HOME_DIR}/.ssh"
  chmod 600 "${HOME_DIR}/.ssh/authorized_keys"
  chown -R "$SSH_USER" "$HOME_DIR/.ssh"
fi

# ---------- render sshd_config ----------
PASS_AUTH="no"
if [ -n "${SSH_PASSWORD:-}" ]; then PASS_AUTH="yes"; fi
PERMIT_ROOT="no"
if [ "$SSH_USER" = "root" ]; then PERMIT_ROOT="yes"; fi
sed -e "s|__SSH_PORT__|${SSH_PORT}|g" \
    -e "s|__PASSWORD_AUTH__|${PASS_AUTH}|g" \
    -e "s|__PERMIT_ROOT__|${PERMIT_ROOT}|g" \
    -e "s|__ALLOW_USERS__|${SSH_USER}|g" \
    /templates/sshd_config.template > /etc/ssh/sshd_config

# ---------- render sing-box config (VLESS+WS, reference-project parity) ----------
mkdir -p /etc/sing-box
cat > /etc/sing-box/config.json <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "127.0.0.1",
      "listen_port": 10000,
      "tcp_fast_open": true,
      "users": [ { "uuid": "${SINGBOX_UUID}" } ],
      "transport": { "type": "ws", "path": "${WS_PATH}", "early_data_header_name": "Sec-WebSocket-Protocol" }
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct", "tcp_fast_open": true } ]
}
EOF

# ---------- render the subscription page under /srv/site/<UUID>/ ----------
# Caddy serves it at /<UUID> (noindex header via the Caddyfile @sub rule);
# the page builds the vless:// import link in the browser.
mkdir -p "/srv/site/${SINGBOX_UUID}"
sed -e "s|__UUID__|${SINGBOX_UUID}|g" \
    -e "s|__WS_PATH__|${WS_PATH}|g" \
    /app/sub-template.html > "/srv/site/${SINGBOX_UUID}/index.html"

# ---------- cloudflared (token mode only) ----------
# Token is written to a root-only file so it never appears in process args.
mkdir -p /etc/cloudflared /run
umask 077
TUNNEL_TOKEN=$(printf '%s' "$TUNNEL_TOKEN" | tr -d '\\r\\n')
printf '%s' "$TUNNEL_TOKEN" > /run/cloudflared-token
unset TUNNEL_TOKEN
umask 022

mkdir -p /run/sshd

log "ssh=${SSH_USER}@0.0.0.0:${SSH_PORT} singbox=127.0.0.1:10000 ws_path=${WS_PATH} gateway=127.0.0.1:${GATEWAY_PORT}"
exec /usr/local/bin/supervisor.sh
