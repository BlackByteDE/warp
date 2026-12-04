#!/usr/bin/env bash
# Build Warp for AMD RDNA2 (gfx1030, e.g. RX 6800/6900/6950 XT) against the
# system ROCm of an Arch-based distribution (Arch, Manjaro) and produce a wheel.
#
# The distro ROCm packages ship rocPRIM but the hipCUB headers that Warp needs
# are in a separate package. This script downloads the hipcub package that
# matches the installed ROCm version, unpacks it into a local directory (no
# root, nothing is installed system-wide) and builds with CPATH pointing there.
#
# Usage:
#   ./build-gfx1030.sh                 # build native libs + wheel into dist/
#
# Environment overrides:
#   ROCM_PATH        ROCm install root           (default: /opt/rocm)
#   HIP_ARCH         target architecture         (default: gfx1030)
#   ROCM_EXTRA_DIR   where hipcub is unpacked    (default: <repo>/_rocm_extra)
#   JOBS             parallel build jobs         (default: nproc)

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROCM_PATH="${ROCM_PATH:-/opt/rocm}"
HIP_ARCH="${HIP_ARCH:-gfx1030}"
ROCM_EXTRA_DIR="${ROCM_EXTRA_DIR:-$REPO_DIR/_rocm_extra}"
JOBS="${JOBS:-$(nproc)}"

die() { echo "build-gfx1030: $*" >&2; exit 1; }

command -v uv >/dev/null || die "uv not found (https://docs.astral.sh/uv/)"
[ -x "$ROCM_PATH/bin/hipcc" ] || die "hipcc not found under $ROCM_PATH"

# --- ROCm version of the system --------------------------------------------
if command -v pacman >/dev/null && pacman -Q rocm-core >/dev/null 2>&1; then
    ROCM_VERSION="$(pacman -Q rocm-core | awk '{print $2}' | cut -d- -f1)"
elif [ -f "$ROCM_PATH/.info/version" ]; then
    ROCM_VERSION="$(cut -d- -f1 < "$ROCM_PATH/.info/version")"
else
    die "cannot determine ROCm version"
fi
echo "System ROCm: $ROCM_VERSION ($ROCM_PATH), target: $HIP_ARCH"

# --- hipCUB headers ------------------------------------------------------------
HIPCUB_INCLUDE=""
if [ -f "$ROCM_PATH/include/hipcub/hipcub.hpp" ]; then
    echo "hipCUB found in $ROCM_PATH/include, no download needed"
else
    HIPCUB_INCLUDE="$ROCM_EXTRA_DIR/opt/rocm/include"
    STAMP="$ROCM_EXTRA_DIR/hipcub.version"
    if [ -f "$HIPCUB_INCLUDE/hipcub/hipcub.hpp" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$ROCM_VERSION" ]; then
        echo "hipCUB $ROCM_VERSION already unpacked in $ROCM_EXTRA_DIR"
    else
        command -v pacman >/dev/null || die "hipCUB missing and no pacman: install hipcub $ROCM_VERSION headers and set CPATH yourself"
        # Prefer the sync database (current mirror); fall back to the Arch archive
        # if the repo already carries a different version than the installed ROCm.
        URL="$(pacman -Sp hipcub 2>/dev/null | head -n1 || true)"
        PKG_VERSION="$(basename "${URL:-x}" | sed -E 's/^hipcub-([0-9.]+)-.*/\1/')"
        if [ -z "$URL" ] || [ "$PKG_VERSION" != "$ROCM_VERSION" ]; then
            echo "Repo has hipcub '${PKG_VERSION:-none}', need $ROCM_VERSION: trying archive.archlinux.org"
            URL=""
            for rel in 1 2 3 4; do
                cand="https://archive.archlinux.org/packages/h/hipcub/hipcub-${ROCM_VERSION}-${rel}-x86_64.pkg.tar.zst"
                if curl -fsIL "$cand" >/dev/null; then URL="$cand"; fi
            done
            [ -n "$URL" ] || die "no hipcub package for ROCm $ROCM_VERSION found"
        fi
        echo "Downloading $URL"
        rm -rf "$ROCM_EXTRA_DIR"
        mkdir -p "$ROCM_EXTRA_DIR"
        curl -fL --retry 3 -o "$ROCM_EXTRA_DIR/hipcub.pkg.tar.zst" "$URL"
        # Only the headers are needed; never install the package.
        tar --zstd -xf "$ROCM_EXTRA_DIR/hipcub.pkg.tar.zst" -C "$ROCM_EXTRA_DIR" opt/rocm/include
        [ -f "$HIPCUB_INCLUDE/hipcub/hipcub.hpp" ] || die "hipcub.hpp missing after unpacking"
        echo "$ROCM_VERSION" > "$STAMP"
    fi
fi

# --- Build -------------------------------------------------------------------
cd "$REPO_DIR"
if [ -n "$HIPCUB_INCLUDE" ]; then
    export CPATH="$HIPCUB_INCLUDE${CPATH:+:$CPATH}"
fi

uv run build_lib.py --rocm-path "$ROCM_PATH" --hip-arch="$HIP_ARCH" --jobs "$JOBS"
uv build --wheel --out-dir dist

echo
echo "Done. Install with:"
ls -1 dist/warp_lang-*.whl | tail -n1 | sed 's/^/  pip install --no-deps /'
