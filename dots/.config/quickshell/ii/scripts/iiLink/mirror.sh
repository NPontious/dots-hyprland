#!/usr/bin/env bash
set -eu

# Keep the same PID through exec so the embedded display can identify its client.
if command -v scrcpy >/dev/null; then
    bin=scrcpy
elif [[ -e /etc/NIXOS ]] && command -v nix >/dev/null; then
    path=$(nix build --no-link --print-out-paths nixpkgs#scrcpy)
    bin="$path/bin/scrcpy"
else
    echo "ERROR: Install scrcpy to mirror your Android screen." >&2
    exit 1
fi

# The nested Wayland display can't import VA-API frames on some systems.
# Earlier scrcpy versions already use software decoding.
args=()
if "$bin" --help | grep -q -- '--hwdec='; then
    args+=(--hwdec=disabled)
fi

exec "$bin" --serial "$1" --window-borderless --no-audio --no-clipboard-autosync \
    --max-size=1280 --max-fps=45 "${args[@]}"
