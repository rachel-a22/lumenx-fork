#!/usr/bin/env bash
# Deploy LumenX on Alibaba Cloud ECS (Ubuntu 22.04/24.04 recommended).
#
# Usage on ECS:
#   export DASHSCOPE_API_KEY="sk-..."
#   curl -fsSL https://raw.githubusercontent.com/alibaba/lumenx/main/scripts/deploy-alibaba-ecs.sh | bash
# Or, after cloning:
#   DASHSCOPE_API_KEY="sk-..." ./scripts/deploy-alibaba-ecs.sh
#
# Prerequisites (console):
#   - ECS: 2 vCPU / 4 GB RAM minimum (8 GB recommended for video work)
#   - Security group: TCP 22 (SSH), TCP 3000 (app UI)
#   - Optional: Elastic IP for a stable public address

set -euo pipefail

APP_DIR="${APP_DIR:-$HOME/lumenx}"
REPO_URL="${REPO_URL:-https://github.com/alibaba/lumenx.git}"
BRANCH="${BRANCH:-main}"

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

require_rootless_docker() {
  if command -v docker >/dev/null 2>&1; then
    return 0
  fi

  log "Installing Docker..."
  curl -fsSL https://get.docker.com | sh
  sudo usermod -aG docker "$USER" || true
  log "Docker installed. If this is a fresh install, re-login then re-run this script."
}

ensure_compose() {
  if docker compose version >/dev/null 2>&1; then
    return 0
  fi
  die "docker compose is required. Install Docker Engine 24+ or the compose plugin."
}

prepare_repo() {
  if [ -d "$APP_DIR/.git" ]; then
    log "Updating existing repo at $APP_DIR"
    git -C "$APP_DIR" fetch origin
    git -C "$APP_DIR" checkout "$BRANCH"
    git -C "$APP_DIR" pull --ff-only origin "$BRANCH"
  else
    log "Cloning $REPO_URL into $APP_DIR"
    git clone --branch "$BRANCH" --depth 1 "$REPO_URL" "$APP_DIR"
  fi
}

fix_output_dir() {
  cd "$APP_DIR"
  if [ -L output ] || [ ! -d output ]; then
    log "Replacing broken output symlink with a real directory"
    rm -rf output
    mkdir -p output
  fi
}

write_env() {
  cd "$APP_DIR"
  if [ ! -f .env ]; then
    cp .env.example .env
  fi

  if [ -z "${DASHSCOPE_API_KEY:-}" ]; then
    die "Set DASHSCOPE_API_KEY before running. Example: export DASHSCOPE_API_KEY='sk-...'"
  fi

  if grep -q '^DASHSCOPE_API_KEY=your_dashscope_api_key_here' .env; then
    sed -i.bak "s|^DASHSCOPE_API_KEY=.*|DASHSCOPE_API_KEY=${DASHSCOPE_API_KEY}|" .env
    rm -f .env.bak
  elif ! grep -q "^DASHSCOPE_API_KEY=${DASHSCOPE_API_KEY}$" .env; then
    if grep -q '^DASHSCOPE_API_KEY=' .env; then
      sed -i.bak "s|^DASHSCOPE_API_KEY=.*|DASHSCOPE_API_KEY=${DASHSCOPE_API_KEY}|" .env
      rm -f .env.bak
    else
      printf '\nDASHSCOPE_API_KEY=%s\n' "$DASHSCOPE_API_KEY" >> .env
    fi
  fi

  # Optional OSS — pass through if provided
  for var in ALIBABA_CLOUD_ACCESS_KEY_ID ALIBABA_CLOUD_ACCESS_KEY_SECRET OSS_BUCKET_NAME OSS_ENDPOINT OSS_BASE_PATH; do
    val="${!var:-}"
    if [ -n "$val" ] && grep -q "^${var}=" .env; then
      sed -i.bak "s|^${var}=.*|${var}=${val}|" .env
      rm -f .env.bak
    fi
  done
}

deploy_stack() {
  cd "$APP_DIR"
  log "Building and starting containers (first run may take several minutes)..."
  docker compose down || true
  docker compose up -d --build
}

wait_for_health() {
  local tries=30
  log "Waiting for backend health check..."
  while [ "$tries" -gt 0 ]; do
    if curl -fsS "http://127.0.0.1:17177/health" >/dev/null 2>&1; then
      log "Backend is healthy"
      return 0
    fi
    tries=$((tries - 1))
    sleep 5
  done
  die "Backend did not become healthy. Run: docker compose logs backend"
}

print_summary() {
  local ip
  ip="$(curl -fsS --max-time 3 http://100.100.100.200/latest/meta-data/eipv4 2>/dev/null || true)"
  if [ -z "$ip" ]; then
    ip="$(curl -fsS --max-time 3 ifconfig.me 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}')"
  fi

  cat <<EOF

LumenX is running.

  Studio UI:      http://${ip:-YOUR_ECS_IP}:3000
  Playground:     http://${ip:-YOUR_ECS_IP}:3000/#/playground
  API docs:       http://${ip:-YOUR_ECS_IP}:17177/docs
  Health:         http://${ip:-YOUR_ECS_IP}:17177/health

Useful commands (run inside $APP_DIR):
  docker compose logs -f
  docker compose restart
  docker compose down

If the UI does not load, open TCP port 3000 in the ECS security group.
EOF
}

main() {
  require_rootless_docker
  ensure_compose
  prepare_repo
  fix_output_dir
  write_env
  deploy_stack
  wait_for_health
  print_summary
}

main "$@"
