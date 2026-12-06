# Lightweight Linux-in-Docker: OpenSSH + Caddy (disguise gateway) + sing-box
# + Cloudflare Tunnel.
# Protocol & disguise follow the singbox-cf-node reference project:
#   - multi-stage build: copy static binaries from official images into alpine
#   - Caddy serves the disguise site + per-UUID subscription page and routes
#     the secret WebSocket path to sing-box (VLESS+WS on 127.0.0.1:10000)
#   - tini as PID 1, POSIX sh entrypoint, env-var-driven config rendering
#   - no secrets baked into the image; everything is injected at runtime
FROM ghcr.io/sagernet/sing-box:v1.14.4 AS singbox
FROM cloudflare/cloudflared:2026.11.0 AS cloudflaredimg
FROM caddy:2.11.9-alpine AS caddyimg

FROM alpine:3.20

RUN apk add --no-cache \
      ca-certificates tzdata tini \
      openssh-server openssh-sftp-server openssh-keygen \
      sudo \
 && mkdir -p /run/sshd /etc/sing-box /etc/cloudflared /templates /srv/site

COPY --from=singbox /usr/local/bin/sing-box /usr/local/bin/sing-box
# Cloudflare builds cloudflared with CGO_ENABLED=0; its static Go binary runs on Alpine/musl.
COPY --from=cloudflaredimg /usr/local/bin/cloudflared /usr/local/bin/cloudflared
COPY --from=caddyimg /usr/bin/caddy /usr/local/bin/caddy

COPY Caddyfile /etc/caddy/Caddyfile
COPY site/ /srv/site/
COPY sub-template.html /app/sub-template.html
COPY templates/sshd_config.template /templates/sshd_config.template
COPY entrypoint.sh supervisor.sh healthcheck.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/supervisor.sh /usr/local/bin/healthcheck.sh

# Everything is reachable only through the Cloudflare Tunnel:
#   ssh.<domain>   -> sshd            (SSH service, container port 22)
#   proxy.<domain> -> Caddy gateway   (HTTP service, container port 3000)
EXPOSE 22 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD /usr/local/bin/healthcheck.sh

ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
