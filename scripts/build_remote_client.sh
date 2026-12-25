#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p "$ROOT/resources/remote"

nim js -d:release --hints:off --out:"$ROOT/resources/remote/client.js" "$ROOT/src/remote_client/main.nim"
