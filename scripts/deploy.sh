#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-mac.sh
open "app/MiniServe Launcher.app"
