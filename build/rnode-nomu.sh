#!/usr/bin/env bash
# rnode-nomu.sh – holt rnode-nomu (SX1262 als RNode für Reticulum) unverändert vom Hersteller
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# rnode-nomu (https://github.com/arader/rnode-nomu, GPL-3.0-or-later) steuert den SX1262 direkt
# über SPI und verhält sich gegenüber Reticulum wie ein RNode am USB-Anschluss. Referenzgerät des
# Projekts ist die uConsole CM5 mit AIO V2. Das Projekt liefert selbst ein arm64-Debian-Paket;
# wir übernehmen es UNVERÄNDERT aus dem festen Release. Dienst und Einstellungen für die
# uConsole kommen aus uconsole-reticulum.
#
# Kein Container nötig. Ergebnis: $BUILD_DIR/out/rnode-nomu/rnode-nomu_<version>_arm64.deb
#
# Aufruf:  ./build/rnode-nomu.sh

set -euo pipefail

RNODE_NOMU_REPO="${RNODE_NOMU_REPO:-https://github.com/arader/rnode-nomu}"
RNODE_NOMU_TAG="${RNODE_NOMU_TAG:-rnode-nomu-v0.3.2}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/rnode-nomu"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in curl dpkg-deb; do command -v $b >/dev/null || fehler "$b fehlt"; done
# In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
[ -n "${GITHUB_ACTIONS:-}" ] || mountpoint -q "$BUILD_DIR" \
    || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
mkdir -p "$OUT"
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT

info "Hole rnode-nomu $RNODE_NOMU_TAG"
curl -fsSL --retry 3 -o "$T/p.deb" "$RNODE_NOMU_REPO/releases/download/$RNODE_NOMU_TAG/rnode-nomu_arm64.deb" \
    || fehler "Paket nicht gefunden (Release $RNODE_NOMU_TAG)"
name=$(dpkg-deb -f "$T/p.deb" Package); ver=$(dpkg-deb -f "$T/p.deb" Version); arch=$(dpkg-deb -f "$T/p.deb" Architecture)
[[ $name == rnode-nomu && $arch == arm64 ]] || fehler "Unerwartetes Paket: $name $arch"
[[ ${ver%-*} == "${RNODE_NOMU_TAG#rnode-nomu-v}" ]] || fehler "Paket ist $ver, erwartet ${RNODE_NOMU_TAG#rnode-nomu-v}"
rm -f "${OUT:?}"/rnode-nomu_*.deb
install -m644 "$T/p.deb" "$OUT/${name}_${ver}_${arch}.deb"
info "Fertig: $OUT/${name}_${ver}_${arch}.deb ($(sha256sum "$T/p.deb" | cut -c1-16)…)"
