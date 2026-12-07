#!/usr/bin/env bash
# =============================================================================
# 04-setup-egress.sh
# Run LiveKit Egress (recording) with Docker Compose, restarting on failure
# and on boot. Reads the API key, secret and Redis settings from livekit.yaml.
# Usage: sudo ./04-setup-egress.sh <livekit-domain>
#   e.g. sudo ./04-setup-egress.sh livekit.example.com
# Needs: Docker with the Compose plugin (see the Docker-Setup repo).
# =============================================================================
set -Eeuo pipefail
trap 'echo "ERROR (exit $?) at line $LINENO: $BASH_COMMAND" >&2' ERR

DOMAIN="${1:-}"
LK_CONF="/etc/livekit/livekit.yaml"
EG_DIR="/etc/livekit/egress"
REC_DIR="/var/lib/livekit-egress/recordings"

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0 <livekit-domain>"; exit 1; }
[[ -n "$DOMAIN" ]] || { echo "Usage: sudo $0 <livekit-domain>"; exit 1; }
[[ -r "$LK_CONF" ]] || { echo "$LK_CONF not found. Run 02-install-livekit.sh first."; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "Docker Compose not found. Install Docker first."; exit 1; }

# Pull values out of livekit.yaml
KEY_LINE="$(awk '/^keys:/ {getline; print; exit}' "$LK_CONF")"
API_KEY="$(awk -F': *' '{gsub(/^ +/, "", $1); print $1}' <<<"$KEY_LINE")"
API_SECRET="$(awk -F': *' '{print $2}' <<<"$KEY_LINE")"
REDIS_ADDR="$(awk '/^redis:/ {f=1; next} f && /address:/ {print $2; exit}' "$LK_CONF")"
REDIS_PASS="$(awk '/^redis:/ {f=1; next} f && /password:/ {print $2; exit}' "$LK_CONF")"
[[ -n "$API_KEY" && -n "$API_SECRET" && -n "$REDIS_ADDR" ]] || { echo "Could not read keys/redis from $LK_CONF."; exit 1; }

mkdir -p "$EG_DIR" "$REC_DIR"
chmod 700 "$EG_DIR"
# The egress container writes as a non-root user
chmod 777 "$REC_DIR"

echo "==> Writing $EG_DIR/egress.yaml"
install -m 600 /dev/null "$EG_DIR/egress.yaml"
cat > "$EG_DIR/egress.yaml" <<EOF
log_level: info
api_key: ${API_KEY}
api_secret: ${API_SECRET}
ws_url: wss://${DOMAIN}
redis:
  address: ${REDIS_ADDR}
  password: ${REDIS_PASS}
cpu_cost:
  room_composite: 1.0
  track_composite: 0.5
  track: 0.1
  web: 1.0
EOF

echo "==> Writing $EG_DIR/docker-compose.yml"
cat > "$EG_DIR/docker-compose.yml" <<EOF
services:
  egress:
    image: livekit/egress:latest
    restart: unless-stopped
    network_mode: host
    cap_add:
      - SYS_ADMIN
    environment:
      - EGRESS_CONFIG_FILE=/out/egress.yaml
    volumes:
      - ${EG_DIR}:/out:ro
      - ${REC_DIR}:/recordings
EOF

docker compose -f "$EG_DIR/docker-compose.yml" up -d
sleep 5
docker compose -f "$EG_DIR/docker-compose.yml" ps
echo
echo "Egress is running. Logs: sudo docker compose -f $EG_DIR/docker-compose.yml logs -f"
echo "Recordings saved with a filepath under /recordings/ land in $REC_DIR"
