#!/usr/bin/env bash
# =============================================================================
# 03-setup-nginx-tls.sh
# Put LiveKit behind NGINX with a Let's Encrypt certificate (wss://).
# Usage: sudo ./03-setup-nginx-tls.sh <livekit-domain> <email>
#   e.g. sudo ./03-setup-nginx-tls.sh livekit.example.com admin@example.com
# Needs: NGINX installed, the domain's DNS A record pointing at this server,
#        and ports 80 + 443 open.
# =============================================================================
set -Eeuo pipefail
trap 'echo "ERROR (exit $?) at line $LINENO: $BASH_COMMAND" >&2' ERR

DOMAIN="${1:-}"
EMAIL="${2:-}"
SITE="/etc/nginx/conf.d/livekit.conf"

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0 <livekit-domain> <email>"; exit 1; }
[[ -n "$DOMAIN" && -n "$EMAIL" ]] || { echo "Usage: sudo $0 <livekit-domain> <email>"; exit 1; }
command -v nginx >/dev/null 2>&1 || { echo "NGINX is not installed. See the Nginx-Setup repo, or: sudo apt-get install -y nginx"; exit 1; }

echo "==> Writing $SITE"
cat > "$SITE" <<EOF
map \$http_upgrade \$livekit_connection_upgrade {
  default upgrade;
  ''      close;
}

server {
  listen 80;
  server_name ${DOMAIN};

  location / {
    proxy_pass http://127.0.0.1:7880;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$livekit_connection_upgrade;
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_read_timeout 86400s;
    proxy_send_timeout 86400s;
  }
}
EOF
nginx -t
systemctl reload nginx

echo "==> Getting a certificate from Let's Encrypt"
apt-get update -qq
apt-get install -y -qq certbot python3-certbot-nginx
certbot --nginx -d "$DOMAIN" -m "$EMAIL" --agree-tos --no-eff-email --redirect -n

nginx -t
systemctl reload nginx

echo
if curl -fsS --max-time 10 "https://${DOMAIN}" >/dev/null; then
  echo "OK: https://${DOMAIN} answers."
else
  echo "https://${DOMAIN} did not answer from this server. Check DNS and port 443."
fi
echo "Clients connect to: wss://${DOMAIN}"
