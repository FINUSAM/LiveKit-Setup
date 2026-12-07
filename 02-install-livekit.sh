#!/usr/bin/env bash
# =============================================================================
# 02-install-livekit.sh
# Install LiveKit server, generate an API key/secret, write the config and
# run it with systemd.
# Usage: sudo ./02-install-livekit.sh <redis-address>
#   e.g. sudo ./02-install-livekit.sh 127.0.0.1:6379
# The Redis password is read from /etc/redis/livekit-redis.pass if it exists,
# otherwise you are asked for it.
# =============================================================================
set -Eeuo pipefail
trap 'echo "ERROR (exit $?) at line $LINENO: $BASH_COMMAND" >&2' ERR

REDIS_ADDR="${1:-}"
CONF_DIR="/etc/livekit"
CONF="$CONF_DIR/livekit.yaml"
PASS_FILE="/etc/redis/livekit-redis.pass"

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0 <redis-address>"; exit 1; }
[[ "$REDIS_ADDR" =~ ^[^:]+:[0-9]+$ ]] || { echo "Usage: sudo $0 <redis-host>:<port>   e.g. 127.0.0.1:6379"; exit 1; }
[[ ! -e "$CONF" ]] || { echo "$CONF already exists. Remove it to start over (this creates a NEW API key)."; exit 1; }

if [[ -s "$PASS_FILE" ]]; then
  REDIS_PASS="$(cat "$PASS_FILE")"
else
  read -rsp "Redis password: " REDIS_PASS; echo
fi

echo "==> Installing livekit-server"
apt-get update -qq
apt-get install -y -qq curl
curl -sSL https://get.livekit.io | bash
command -v livekit-server >/dev/null 2>&1 || { echo "livekit-server was not installed."; exit 1; }
livekit-server --version

id livekit >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin livekit

echo "==> Generating an API key and secret"
KEYS="$(livekit-server generate-keys)"
API_KEY="$(awk -F': *' '/API Key/ {print $2}' <<<"$KEYS" | tr -d '[:space:]')"
API_SECRET="$(awk -F': *' '/API Secret/ {print $2}' <<<"$KEYS" | tr -d '[:space:]')"
[[ -n "$API_KEY" && -n "$API_SECRET" ]] || { echo "Could not read the generated keys."; exit 1; }

echo "==> Writing $CONF (readable by root and livekit only)"
mkdir -p "$CONF_DIR"
install -m 640 -o root -g livekit /dev/null "$CONF"
cat > "$CONF" <<EOF
port: 7880                  # HTTP/WebSocket, reached through nginx (script 03)
rtc:
  tcp_port: 7881            # ICE over TCP fallback
  port_range_start: 50000   # ICE over UDP
  port_range_end: 60000
  use_external_ip: true     # find the public IP with STUN
redis:
  address: ${REDIS_ADDR}
  password: ${REDIS_PASS}
keys:
  ${API_KEY}: ${API_SECRET}
logging:
  level: info
EOF

echo "==> Raising UDP buffer limits"
cat > /etc/sysctl.d/99-livekit.conf <<'EOF'
net.core.rmem_max = 5000000
net.core.wmem_max = 5000000
EOF
sysctl -q --system

echo "==> Creating the systemd service"
cat > /etc/systemd/system/livekit.service <<EOF
[Unit]
Description=LiveKit server
After=network-online.target redis-server.service
Wants=network-online.target

[Service]
Type=simple
User=livekit
Group=livekit
ExecStart=$(command -v livekit-server) --config ${CONF}
Restart=on-failure
RestartSec=5
LimitNOFILE=500000

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now livekit
sleep 3
systemctl is-active --quiet livekit || { echo "LiveKit did not start. Check: sudo journalctl -u livekit -n 50"; exit 1; }

echo
echo "LiveKit is running on 127.0.0.1:7880."
echo "API key:    $API_KEY"
echo "API secret: stored in $CONF (sudo cat it when you need it; don't commit it anywhere)"
echo "Next: sudo ./03-setup-nginx-tls.sh <livekit-domain> <email>"
