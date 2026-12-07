#!/usr/bin/env bash
# =============================================================================
# 01-setup-redis.sh
# Install and harden Redis for LiveKit (and LiveKit Egress).
# Usage: sudo ./01-setup-redis.sh <bind-ip> [allowed-client-ip]
#   Redis on the same server as LiveKit:   sudo ./01-setup-redis.sh 127.0.0.1
#   Redis on its own server:               sudo ./01-setup-redis.sh <redis-private-ip> <livekit-server-ip>
# The generated password is saved to /etc/redis/livekit-redis.pass (root only).
# =============================================================================
set -Eeuo pipefail
trap 'echo "ERROR (exit $?) at line $LINENO: $BASH_COMMAND" >&2' ERR

MAXMEMORY="256mb"          # LiveKit keeps room state in Redis; this is plenty for most setups
BIND_IP="${1:-}"
CLIENT_IP="${2:-}"
PASS_FILE="/etc/redis/livekit-redis.pass"
EXTRA_CONF="/etc/redis/redis-livekit.conf"

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0 <bind-ip> [allowed-client-ip]"; exit 1; }
[[ -n "$BIND_IP" ]] || { echo "Usage: sudo $0 <bind-ip> [allowed-client-ip]"; exit 1; }
if [[ "$BIND_IP" != "127.0.0.1" ]] && ! ip -o addr | grep -qw "$BIND_IP"; then
  echo "$BIND_IP is not an address of this server (see: ip -br addr)."; exit 1
fi

echo "==> Installing Redis"
apt-get update -qq
apt-get install -y -qq redis-server openssl

if [[ ! -s "$PASS_FILE" ]]; then
  echo "==> Generating a password"
  install -m 600 -o root -g root /dev/null "$PASS_FILE"
  openssl rand -base64 48 | tr -d '/+=\n' | cut -c1-40 > "$PASS_FILE"
fi
REDIS_PASS="$(cat "$PASS_FILE")"

BIND_LINE="127.0.0.1"
[[ "$BIND_IP" != "127.0.0.1" ]] && BIND_LINE="127.0.0.1 $BIND_IP"

echo "==> Writing $EXTRA_CONF"
install -m 640 -o redis -g redis /dev/null "$EXTRA_CONF"
cat > "$EXTRA_CONF" <<EOF
# Hardening for LiveKit. Loaded last from redis.conf, so it wins.
bind ${BIND_LINE}
protected-mode yes
requirepass ${REDIS_PASS}

maxmemory ${MAXMEMORY}
# Never evict: losing room state silently is worse than a clear error
maxmemory-policy noeviction

# Commands LiveKit never needs
rename-command FLUSHALL ""
rename-command FLUSHDB ""
rename-command CONFIG ""
rename-command SHUTDOWN ""
EOF
grep -qxF "include $EXTRA_CONF" /etc/redis/redis.conf || echo "include $EXTRA_CONF" >> /etc/redis/redis.conf

echo "==> systemd sandboxing (only adds what the packaged unit doesn't set)"
DROPIN_DIR=/etc/systemd/system/redis-server.service.d
mkdir -p "$DROPIN_DIR"
{
  echo "[Service]"
  [[ "$(systemctl show redis-server -p ProtectSystem --value)" == "no" ]] && echo "ProtectSystem=full"
  [[ "$(systemctl show redis-server -p ProtectHome --value)" == "no" ]] && echo "ProtectHome=yes"
  [[ "$(systemctl show redis-server -p PrivateTmp --value)" == "no" ]] && echo "PrivateTmp=yes"
  [[ "$(systemctl show redis-server -p NoNewPrivileges --value)" == "no" ]] && echo "NoNewPrivileges=yes"
  true
} > "$DROPIN_DIR/hardening.conf"

systemctl daemon-reload
systemctl enable redis-server
systemctl restart redis-server

if [[ -n "$CLIENT_IP" ]] && command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  echo "==> UFW: allowing 6379 only from $CLIENT_IP"
  ufw allow from "$CLIENT_IP" to any port 6379 proto tcp
  ufw deny 6379/tcp
fi

echo "==> Testing"
REDISCLI_AUTH="$REDIS_PASS" redis-cli -h 127.0.0.1 ping | grep -qx PONG
echo "    PONG with password: OK"
if redis-cli -h 127.0.0.1 ping 2>&1 | grep -q NOAUTH; then
  echo "    Without password: refused (NOAUTH) - OK"
fi

echo
echo "Redis address for LiveKit: ${BIND_IP}:6379"
echo "Password file:             $PASS_FILE  (copy it to the LiveKit server if Redis is separate)"
