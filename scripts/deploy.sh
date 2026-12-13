#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-mac.sh
open "dist/install/MiniServe Launcher.app"
