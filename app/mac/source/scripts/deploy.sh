#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-mac.sh
open "../MiniServe Launcher.app"
