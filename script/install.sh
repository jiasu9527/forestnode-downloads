#!/usr/bin/env bash
# Compatibility entry point for existing panel installation commands.
set -euo pipefail
installer=$(mktemp)
trap 'rm -f -- "$installer"' EXIT
curl -fsSL --retry 3 https://raw.githubusercontent.com/jiasu9527/forestnode-downloads/v0.4.1-monitor.1/install.sh -o "$installer"
bash "$installer" "$@"
