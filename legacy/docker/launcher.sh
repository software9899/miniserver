#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin"
TASK="${1:-start}"
RESOURCES="$(cd "$(dirname "$0")" && pwd)"
APP_DATA="$HOME/Library/Application Support/MiniServe"
if [[ "$APP_DATA" == *"'"* ]]; then
  echo 'ชื่อโฟลเดอร์ผู้ใช้มี single quote ซึ่งยังไม่รองรับ'; exit 1
fi
mkdir -p "$APP_DATA"/{state,site-data,backups,projects}
chmod 700 "$APP_DATA"
cd "$APP_DATA"
if ! command -v docker >/dev/null 2>&1; then
  echo 'ไม่พบ Docker Desktop กรุณาติดตั้ง Docker Desktop for Apple Silicon แล้วเปิด MiniServe อีกครั้ง'; exit 2
fi
if ! docker info >/dev/null 2>&1; then
  echo 'กำลังเปิด Docker Desktop…'
  open -a Docker || { echo 'กรุณาติดตั้ง Docker Desktop ก่อน'; exit 2; }
  for ((i=0;i<90;i++)); do
    docker info >/dev/null 2>&1 && break
    sleep 2
  done
fi
docker info >/dev/null 2>&1 || { echo 'Docker ยังไม่พร้อม กรุณาเปิด Docker Desktop ให้พร้อม แล้วกดเริ่มอีกครั้ง'; exit 3; }
SOCKET_URL="$(docker context inspect --format '{{.Endpoints.docker.Host}}')"
case "$SOCKET_URL" in unix://*) ;; *) echo 'ต้องใช้ Docker Desktop บนเครื่องนี้ (Unix socket)'; exit 4;; esac
if [[ ! -f .env ]]; then
  umask 077
  ADMIN_SECRET="$(openssl rand -hex 24)"
  {
    printf 'ADMIN_PASSWORD=%s\n' "$ADMIN_SECRET"
    printf "HOST_DATA_ROOT='%s'\n" "$APP_DATA"
    printf "DOCKER_SOCKET_PATH='%s'\n" "${SOCKET_URL#unix://}"
    printf 'BACKUP_INTERVAL_HOURS=24\nCLOUDFLARE_TUNNEL_TOKEN=\n'
  } > .env
  unset ADMIN_SECRET
fi
if [[ "$TASK" == tunnel ]]; then
  if ! awk -F= '/^CLOUDFLARE_TUNNEL_TOKEN=/{if(length($2)>10) found=1}END{exit !found}' .env; then
    echo 'กรุณาใส่ CLOUDFLARE_TUNNEL_TOKEN ในไฟล์ .env ก่อน'; exit 5
  fi
  docker compose --profile public up -d tunnel
  echo 'เริ่ม Cloudflare Tunnel แล้ว ตรวจสอบการเชื่อมต่อใน Cloudflare Dashboard'
  exit 0
fi
# Only application files are upgraded. User projects, data and secrets are retained.
mkdir -p app
cp "$RESOURCES/server/compose.yaml" "$RESOURCES/server/Dockerfile" "$RESOURCES/server/gateway.json" "$RESOURCES/server/.dockerignore" "$RESOURCES/server/VERSION" .
cp -R "$RESOURCES/server/app/." app/
if [[ ! -d projects/welcome ]]; then cp -R "$RESOURCES/server/projects/welcome" projects/; fi
echo 'กำลังสร้างและเริ่ม MiniServe containers…'
docker compose config --quiet
docker compose up -d --build --wait --wait-timeout 180
echo 'กำลังเตรียมเว็บไซต์ตัวอย่าง…'
if ! docker compose exec -T manager python /app/bootstrap.py; then
  echo 'ยังสร้างเว็บตัวอย่างไม่สำเร็จ สามารถเพิ่ม welcome จากแดชบอร์ดได้'
fi
echo 'MiniServe พร้อมใช้งานที่ http://127.0.0.1:8080'
