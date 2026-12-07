# LiveKit Setup

Self-host a **LiveKit** server on Ubuntu with a hardened Redis, NGINX + Let's Encrypt in front (`wss://`), and optional **Egress** for recording.

| Script | Runs on | What it does |
| --- | --- | --- |
| `01-setup-redis.sh` | Redis server (can be the LiveKit server) | Installs Redis; sets a generated password, private bind address, `protected-mode`, memory limit, disables dangerous commands, adds systemd sandboxing and (if UFW is on) limits port 6379 to the LiveKit server |
| `02-install-livekit.sh` | LiveKit server | Installs `livekit-server`, generates an API key and secret, writes `/etc/livekit/livekit.yaml`, raises UDP buffer limits and runs it with systemd |
| `03-setup-nginx-tls.sh` | LiveKit server | NGINX reverse proxy with WebSocket support and a Let's Encrypt certificate, so clients use `wss://<domain>` |
| `04-setup-egress.sh` | LiveKit server (or a separate one) | Runs LiveKit Egress with Docker Compose (`restart: unless-stopped`) using the same key and Redis |

## Before you start

- Ubuntu 22.04 or 24.04 with a public IP.
- A domain name, for example `livekit.example.com`, with a DNS A record pointing at the server.
- NGINX installed (see [Nginx-Setup](https://github.com/FINUSAM/Nginx-Setup)), and Docker with the Compose plugin if you want Egress (see [Docker-Setup](https://github.com/FINUSAM/Docker-Setup)).

### Ports

| Port / protocol | Open to | Used by |
| --- | --- | --- |
| TCP 80, 443 | Internet | NGINX (Let's Encrypt + `wss://` signaling) |
| TCP 7881 | Internet | WebRTC over TCP (fallback) |
| UDP 50000–60000 | Internet | WebRTC media |
| TCP 7880 | localhost only | LiveKit HTTP/WebSocket, reached via NGINX |
| TCP 6379 | LiveKit + Egress servers only | Redis |

## Install

```bash
git clone <this-repo-url>
cd LiveKit-Setup
chmod +x *.sh

# Redis on the same server
sudo ./01-setup-redis.sh 127.0.0.1

sudo ./02-install-livekit.sh 127.0.0.1:6379
sudo ./03-setup-nginx-tls.sh livekit.example.com admin@example.com

# optional: recording
sudo ./04-setup-egress.sh livekit.example.com
```

If Redis runs on its own server, run `sudo ./01-setup-redis.sh <redis-private-ip> <livekit-server-ip>` there. Then on the LiveKit server, run `sudo ./02-install-livekit.sh <redis-private-ip>:6379` and enter the password from `/etc/redis/livekit-redis.pass` when asked.

Script 02 prints the **API key**. The **secret** stays in `/etc/livekit/livekit.yaml` (mode 640, root and the `livekit` user only). Your app's backend needs both to create access tokens.

## Verify

```bash
systemctl status redis-server livekit
curl -s https://livekit.example.com          # prints: OK

# with the LiveKit CLI (https://github.com/livekit/livekit-cli)
export LIVEKIT_URL=wss://livekit.example.com
export LIVEKIT_API_KEY=<api-key>
export LIVEKIT_API_SECRET=<api-secret>
lk room list
```

Test a call end to end at https://meet.livekit.io → *Custom* (enter your URL and a token from `lk token create`).

### Test a recording (Egress)

```bash
cat > egress_request.json <<'EOF'
{"room_name": "test-room", "file": {"filepath": "/recordings/test-recording.mp4"}}
EOF
lk egress start --type room-composite egress_request.json
lk egress list
```

The file appears in `/var/lib/livekit-egress/recordings/` when the egress stops.

## Production checklist

What the scripts already do, and what's left for you:

| Area | Done by the scripts | Still to do |
| --- | --- | --- |
| Transport | `wss://` via NGINX + Let's Encrypt | Keep 7880 closed to the internet |
| Secrets | Generated key/secret and Redis password, root-only files | Move them to a secret manager (Vault, AWS Secrets Manager); rotate if they leak |
| Redis | Password, private bind, `protected-mode`, memory limit, dangerous commands disabled, systemd sandboxing | TLS if Redis is on another host; persistence choice (RDB vs AOF); a replica or Sentinel for HA |
| Egress | Compose with `restart: unless-stopped` | Upload recordings to S3 / GCS / Azure Blob instead of local disk |
| Scale | Single node | Several LiveKit nodes sharing Redis, behind a load balancer |
| Observability | `log_level: info` | Prometheus metrics (`prometheus_port` in `livekit.yaml`), dashboards, alerts on Redis memory and failed egress |

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Clients connect, but no audio/video | UDP 50000–60000 blocked | Open the UDP range in the firewall / security group |
| Works on some networks only | UDP blocked on the client's network | Make sure TCP 7881 is open; consider TURN (`turn:` in `livekit.yaml`) |
| `could not connect to redis` in `journalctl -u livekit` | Wrong address or password, or 6379 blocked | `REDISCLI_AUTH=<password> redis-cli -h <redis-ip> ping` from the LiveKit server |
| Startup warning about UDP receive buffer | sysctl not applied | `sudo sysctl --system`, restart LiveKit |
| Certbot fails | DNS not pointing here yet, or port 80 closed | `dig +short <domain>`; open port 80 |
| Egress jobs fail to start | Container not running or out of CPU | `docker compose -f /etc/livekit/egress/docker-compose.yml logs` |

## Notes

- Upstream docs: https://docs.livekit.io/home/self-hosting/vm/ and https://docs.livekit.io/home/egress/overview/
