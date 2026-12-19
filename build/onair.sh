#!/usr/bin/env bash
# onair.sh – übernimmt OnAir (on-air.dev) als fertiges arm64-Paket in unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# OnAir (https://github.com/adswill/OnAir-SDR, GPL-3.0-or-later mit Namensnennung nach
# GPL §7b, siehe ADDITIONAL-TERMS.md) dekodiert sehr viele Funkdienste (DAB+, UKW, ADS-B,
# AIS, Pager, Sensoren, LoRa/Meshtastic, Satelliten …). Der Hersteller baut fertige .deb für
# arm64; laut TRADEMARKS.md dürfen unveränderte Releases unter dem Namen OnAir weitergegeben
# werden. Wir laden eine feste Version, prüfen sie gegen SHA256SUMS des Releases und legen
# das Paket UNVERÄNDERT nach out/onair. Kein Container nötig.
# Das Paket ist ca. 180 MB groß – zu groß für GitHub Pages (max. 100 MB pro Datei): repo.sh legt
# es in die Paketquelle für große Pakete (GitHub Releases, siehe repo.sh).
#
# Aufruf:  ./build/onair.sh            bzw.  ONAIR_VERSION=5.2 ./build/onair.sh

set -euo pipefail

ONAIR_VERSION="${ONAIR_VERSION:-5.3}"                       # 06.12.2026
ONAIR_REPO="${ONAIR_REPO:-https://github.com/adswill/OnAir}"
ONAIR_RELEASES="${ONAIR_RELEASES:-$ONAIR_REPO/releases/download}"
DEB="onair_${ONAIR_VERSION}_arm64.deb"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do mountpoint -q "$BUILD_DIR" && [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/onair"
CACHE="$BUILD_DIR/cache/onair"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in curl sha256sum dpkg-deb; do command -v $b >/dev/null || fehler "$b fehlt"; done
# In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
[ -n "${GITHUB_ACTIONS:-}" ] || mountpoint -q "$BUILD_DIR" \
    || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
mkdir -p "$OUT" "$CACHE"

info "OnAir $ONAIR_VERSION ($DEB)"
holen() {   # Datei aus dem Release in den Zwischenspeicher (nur wenn noch nicht da)
    [[ -s $CACHE/$2 ]] && return 0
    curl -fL --retry 3 -o "$CACHE/$2.tmp" "$ONAIR_RELEASES/v$ONAIR_VERSION/$1" || fehler "Download fehlgeschlagen: $1"
    mv "$CACHE/$2.tmp" "$CACHE/$2"
}
holen SHA256SUMS "SHA256SUMS-$ONAIR_VERSION"
holen "$DEB" "$DEB"

soll=$(awk -v f="$DEB" '{n=$2; sub(/^\*/,"",n)} n==f {print $1}' "$CACHE/SHA256SUMS-$ONAIR_VERSION")
[[ -n $soll ]] || fehler "$DEB steht nicht in SHA256SUMS"
ist=$(sha256sum "$CACHE/$DEB" | cut -d' ' -f1)
if [[ $soll != "$ist" ]]; then
    rm -f "$CACHE/$DEB"
    fehler "Prüfsumme falsch ($DEB) – Datei gelöscht, bitte erneut starten"
fi
info "  Prüfsumme in Ordnung"

[[ $(dpkg-deb -f "$CACHE/$DEB" Package) == onair ]] || fehler "Paketname ist nicht onair"
[[ $(dpkg-deb -f "$CACHE/$DEB" Architecture) == arm64 ]] || fehler "Paket ist nicht arm64"
# Inhalt erst ganz lesen (grep -q bricht die Pipe sonst ab – mit pipefail ein falscher Fehler)
inhalt=$(dpkg-deb -c "$CACHE/$DEB")
grep -qE ' \./usr/bin/onair( ->.*)?$' <<< "$inhalt" || fehler "/usr/bin/onair fehlt im Paket (anderer Aufbau?)"
info "  $(dpkg-deb -f "$CACHE/$DEB" Version) · Depends: $(dpkg-deb -f "$CACHE/$DEB" Depends | cut -c1-120)…"

rm -f "$OUT"/onair_*.deb
cp "$CACHE/$DEB" "$OUT/"
info "Fertig: $OUT/$DEB ($(du -h "$OUT/$DEB" | cut -f1))"
