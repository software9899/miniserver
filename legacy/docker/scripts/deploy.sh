#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
python3 scripts/setup.py
docker info >/dev/null
docker compose config --quiet
docker compose up -d --build --wait --wait-timeout 120
docker compose exec -T manager python /app/bootstrap.py
printf '%s\n' 'MiniServe: http://127.0.0.1:8080'
