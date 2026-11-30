#!/usr/bin/env bash
# packages.sh – baut die eigenen Pakete (uconsole-base, uconsole-ctl, uconsole-tools, Kernel-Metapakete)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Läuft direkt auf dem Build-Rechner (nur dpkg-deb nötig, alle Pakete sind Architecture: all
# bzw. reine Metapakete). Ergebnis: $BUILD_DIR/out/packages/*.deb
# Version = Bauzeit, damit apt jeden neuen Build als Update erkennt.

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$BUILD_DIR/out/packages"
VERSION="${PAKET_VERSION:-$(date -u +%Y.%m.%d.%H%M)}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

command -v dpkg-deb >/dev/null || fehler "dpkg-deb fehlt"
mkdir -p "$OUT"
rm -f "$OUT"/*.deb
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# Paketbaum zusammenstellen und mit dpkg-deb bauen ($1 = Name, $2 = Quellbaum, $3 = DEBIAN-Ordner)
bauen() {
    local name=$1 baum=$2 debian=$3 ziel="$TMP/$1"
    rm -rf "$ziel"; mkdir -p "$ziel"
    [[ -n $baum ]] && cp -a "$baum"/. "$ziel"/
    cp -a "$debian" "$ziel/DEBIAN"
    sed -i "s/@VERSION@/$VERSION/" "$ziel/DEBIAN/control"
    find "$ziel" -name '__pycache__' -prune -exec rm -rf {} +
    # Rechte vereinheitlichen (umask des Build-Rechners darf nicht durchschlagen):
    # Ordner und Programme 755, alles andere 644
    chmod -R u=rwX,go=rX "$ziel"
    dpkg-deb --root-owner-group -Zxz --build "$ziel" "$OUT/${name}_${VERSION}_all.deb" >/dev/null
    info "$name $VERSION"
}

# --- uconsole-base ---------------------------------------------------------------
# Öffentlicher Schlüssel der Paketquelle kommt beim Bauen aus gpg (nur der öffentliche!)
GPG_KEY="${GPG_KEY:-soocc-crypto@users.noreply.github.com}"
baum="$TMP/base-baum"
cp -a "$REPO_DIR/packages/uconsole-base/files" "$baum"
if gpg --list-keys "$GPG_KEY" >/dev/null 2>&1; then
    mkdir -p "$baum/usr/share/keyrings"
    gpg --export "$GPG_KEY" > "$baum/usr/share/keyrings/uconsole-archive-keyring.gpg"
else
    printf '\033[1;33mWARNUNG:\033[0m kein GPG-Schlüssel %s – Paketquelle ohne Schlüssel (apt lehnt sie ab)\n' "$GPG_KEY" >&2
fi
bauen uconsole-base "$baum" "$REPO_DIR/packages/uconsole-base/DEBIAN"

# --- uconsole-ctl ------------------------------------------------------------------
baum="$TMP/ctl-baum"
install -D -m755 "$REPO_DIR/packages/uconsole-ctl/uconsole-ctl.py" "$baum/usr/bin/uconsole-ctl"
install -D -m644 "$REPO_DIR/packages/uconsole-ctl/pcb-board.png" "$baum/usr/share/uconsole-ctl/pcb-board.png"
bauen uconsole-ctl "$baum" "$REPO_DIR/packages/uconsole-ctl/DEBIAN"

# --- uconsole-tools ----------------------------------------------------------------
bauen uconsole-tools "$REPO_DIR/packages/uconsole-tools/files" "$REPO_DIR/packages/uconsole-tools/DEBIAN"

# --- Kernel-Metapakete: zeigen immer auf den neuesten gebauten Kernel ----------------
kdeb=$(ls "$BUILD_DIR"/out/kernel/linux-image-*-uconsole_*_arm64.deb 2>/dev/null | sort -V | tail -1 || true)
if [[ -n $kdeb ]]; then
    kpaket=$(dpkg-deb -f "$kdeb" Package)
    kversion=$(dpkg-deb -f "$kdeb" Version)
    for art in image headers; do
        paket=${kpaket/linux-image-/linux-$art-}
        [[ $art == headers ]] && ! ls "$BUILD_DIR"/out/kernel/"${paket}"_*.deb >/dev/null 2>&1 && continue
        d="$TMP/meta-$art/DEBIAN"; mkdir -p "$d"
        cat > "$d/control" <<EOF
Package: linux-$art-uconsole
Version: $kversion
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: kernel
Priority: optional
Depends: $paket (= $kversion)
Description: uConsole-Kernel ($art), immer die neueste Version
 Metapaket: zieht den aktuellen Kernel für den ClockworkPi uConsole (CM5) nach.
EOF
        chmod -R u=rwX,go=rX "$TMP/meta-$art"
        dpkg-deb --root-owner-group --build "$TMP/meta-$art" "$OUT/linux-${art}-uconsole_${kversion}_arm64.deb" >/dev/null
        info "linux-$art-uconsole $kversion → $paket"
    done
else
    info "Kein Kernel-Paket gefunden – Metapakete übersprungen"
fi

chown -R "$(stat -c %u:%g "$BUILD_DIR")" "$OUT" 2>/dev/null || true
ls -1 "$OUT"
