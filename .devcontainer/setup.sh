#!/usr/bin/env bash
# Codespaces post-create setup: pinned Foundry v1.11.0 + small tools.
# No secrets and no mainnet keys are handled here.
set -euo pipefail

FOUNDRY_VERSION="v1.11.0"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) ASSET_ARCH="amd64" ;;
  aarch64|arm64) ASSET_ARCH="arm64" ;;
  *) echo "unsupported arch: $ARCH" >&2; exit 1 ;;
esac

mkdir -p "$HOME/.foundry/bin"
curl -fsSL "https://github.com/foundry-rs/foundry/releases/download/${FOUNDRY_VERSION}/foundry_${FOUNDRY_VERSION}_linux_${ASSET_ARCH}.tar.gz" -o /tmp/foundry.tar.gz
tar -xzf /tmp/foundry.tar.gz -C "$HOME/.foundry/bin"

for bin in forge cast anvil chisel; do
  if [ -f "$HOME/.foundry/bin/$bin" ]; then
    sudo ln -sf "$HOME/.foundry/bin/$bin" "/usr/local/bin/$bin"
  fi
done

if ! command -v jq >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq jq >/dev/null
fi

forge --version
