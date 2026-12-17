#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$SCRIPT_DIR/ii_link_src/Cargo.toml"
CACHE_TARGET="${XDG_CACHE_HOME:-$HOME/.cache}/ii-link/target"
INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/ii-link"
INSTALL_BIN="$INSTALL_DIR/ii_link"

if ! command -v cargo >/dev/null 2>&1 && [[ -x "$HOME/.cargo/bin/cargo" ]]; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi

if ! command -v cargo >/dev/null 2>&1; then
    echo "Error: cargo not found on PATH or in ~/.cargo/bin." >&2
    echo "Install Rust toolchain (cargo + rustc) or provide ii_link on PATH." >&2
    exit 1
fi

if [[ ! -f "$MANIFEST" ]]; then
    echo "Error: Cargo.toml not found at $MANIFEST" >&2
    exit 1
fi

mkdir -p "$CACHE_TARGET" "$INSTALL_DIR"

echo "Building ii_link (release) into $CACHE_TARGET ..."
cargo build --release --locked --manifest-path "$MANIFEST" --target-dir "$CACHE_TARGET"

BUILT_BIN="$CACHE_TARGET/release/ii_link"
if [[ ! -x "$BUILT_BIN" ]]; then
    echo "Error: expected binary missing at $BUILT_BIN" >&2
    exit 1
fi

TMP_BIN="$INSTALL_BIN.tmp.$$"
cp "$BUILT_BIN" "$TMP_BIN"
chmod 755 "$TMP_BIN"
mv -f "$TMP_BIN" "$INSTALL_BIN"

echo "Installed ii_link -> $INSTALL_BIN"
