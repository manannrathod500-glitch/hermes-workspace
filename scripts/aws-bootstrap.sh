#!/usr/bin/env bash
# aws-bootstrap.sh — one-shot host prep for a fresh AWS EC2 VM (Ubuntu).
#
# Installs Docker Engine + the Compose plugin, and — because the AWS free-tier
# t3.micro only has 1 GiB of RAM — adds a swap file so the Hermes Workspace +
# Agent stack doesn't get OOM-killed. We reach the app via a Cloudflare Tunnel
# (outbound only), so NO inbound security-group ports are opened.
#
# Run on the VM after `git clone`:
#   chmod +x scripts/aws-bootstrap.sh
#   ./scripts/aws-bootstrap.sh
#   newgrp docker   # or log out/in, so your user can run docker without sudo
#
# Then follow docs/deploy/AWS.md from step 5.
set -euo pipefail

log() { printf '\n\033[1;36m▸ %s\033[0m\n' "$*"; }

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "This script targets the Linux EC2 VM, not your laptop." >&2
  exit 1
fi

# ── Swap ─────────────────────────────────────────────────────────────────────
# The free-tier t3.micro has only 1 GiB RAM, which is not enough to run the
# workspace + agent + cloudflared comfortably. A 4 GiB swap file keeps the stack
# alive under memory pressure (slower, but no OOM kills). Skip if swap exists.
SWAPFILE=/swapfile
if swapon --show | grep -q "$SWAPFILE" 2>/dev/null || [[ -f "$SWAPFILE" ]]; then
  log "Swap already present:"
  swapon --show || true
else
  log "Creating 4 GiB swap file (t3.micro has only 1 GiB RAM)"
  sudo fallocate -l 4G "$SWAPFILE" || sudo dd if=/dev/zero of="$SWAPFILE" bs=1M count=4096
  sudo chmod 600 "$SWAPFILE"
  sudo mkswap "$SWAPFILE"
  sudo swapon "$SWAPFILE"
  if ! grep -q "$SWAPFILE" /etc/fstab; then
    echo "$SWAPFILE none swap sw 0 0" | sudo tee -a /etc/fstab >/dev/null
  fi
  # Prefer RAM, fall back to swap only when needed (better latency).
  sudo sysctl -w vm.swappiness=10 >/dev/null
  grep -q '^vm.swappiness' /etc/sysctl.conf \
    || echo 'vm.swappiness=10' | sudo tee -a /etc/sysctl.conf >/dev/null
fi

# ── Docker ───────────────────────────────────────────────────────────────────
log "Updating apt and installing prerequisites"
sudo apt-get update -y
sudo apt-get install -y ca-certificates curl git

if command -v docker >/dev/null 2>&1; then
  log "Docker already installed: $(docker --version)"
else
  log "Installing Docker Engine (get.docker.com)"
  curl -fsSL https://get.docker.com | sudo sh
fi

log "Enabling + starting docker service"
sudo systemctl enable --now docker

log "Adding $USER to the docker group (takes effect on next login / 'newgrp docker')"
sudo usermod -aG docker "$USER" || true

log "Architecture: $(uname -m)  (free-tier t3.micro is x86_64 — prebuilt images work)"

cat <<'EOF'

✅ Host ready.

Next steps (see docs/deploy/AWS.md):
  1. cp .env.prod.example .env   &&  edit .env  (provider key, HERMES_PASSWORD,
     API_SERVER_KEY, CF_TUNNEL_TOKEN)
  2. Start the stack:
       docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d
  3. Tail logs:
       docker compose -f docker-compose.yml -f docker-compose.prod.yml logs -f

EOF
