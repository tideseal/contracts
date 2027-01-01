#!/usr/bin/env bash
# Build the last published Aderyn CLI from source.
# Official binaries were withdrawn when the tool was retired; source tags remain.
set -euo pipefail

ADERYN_REV="${ADERYN_REV:-a288420403cb1ae5f38ce606c3a6d4e605b9c81d}"
PREFIX="${ADERYN_PREFIX:-${GITHUB_WORKSPACE:-$PWD}/.cache/aderyn}"
SRC="$PREFIX/src"
BIN="$PREFIX/bin/aderyn"

if [ -x "$BIN" ]; then
  "$BIN" --version
  exit 0
fi

mkdir -p "$PREFIX/bin"
if [ ! -d "$SRC/.git" ]; then
  # rust-cache may restore target/ under SRC without a git checkout.
  rm -rf "$SRC"
  git clone --depth 1 --branch aderyn-v0.6.8 https://github.com/Cyfrin/aderyn.git "$SRC"
fi
cd "$SRC"
test "$(git rev-parse HEAD)" = "$ADERYN_REV"
cargo build --release -p aderyn
cp target/release/aderyn "$BIN"
"$BIN" --version
