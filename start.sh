#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
PORT="${PORT:-3000}"
echo "Starting Kabooz on http://localhost:${PORT}"
exec ruby server.rb
