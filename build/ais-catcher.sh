#!/usr/bin/env bash
# ais-catcher.sh – baut AIS-catcher (Schiffe per AIS) für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# AIS-catcher (https://github.com/jvde-github/AIS-catcher, GPL-3.0) ist ein Zweikanal-AIS-
# Empfänger mit eingebautem Webserver (Schiffskarte). Kali/Debian haben kein Paket dafür,
# darum bauen wir es aus einem festen Git-Tag. Es hat C++-Teile, die für arm64 kompiliert
# werden müssen – deshalb ein Kali-arm64-Container (qemu, wie SDR++Brown/URH).
#
# Im Container ist nur librtlsdr-dev vorhanden → CMake erkennt nur den RTL-SDR und kompiliert
# ausschließlich dessen Treiber ein (passend zum AIO-Board, schlankes Paket, hängt nur an
# librtlsdr). Die Weboberfläche ist im Programm eingebaut (keine extra Dateien nötig).
#
# Ergebnis: $BUILD_DIR/out/ais-catcher/ais-catcher_<version>_arm64.deb  (repo.sh dev nimmt es mit)
# Auf dem Gerät schaltet der Starter aus uconsole-ais den RTL-SDR ein/aus (SDR-Verriegelung).
#
# Aufruf:
#   ./build/ais-catcher.sh
#   AIS_TAG=v0.61 ./build/ais-catcher.sh      anderer Stand
#   JOBS=2 ./build/ais-catcher.sh             weniger parallel

set -euo pipefail

AIS_REPO="${AIS_REPO:-https://github.com/jvde-github/AIS-catcher}"
AIS_TAG="${AIS_TAG:-v0.61}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/ais-catcher"
CACHE="$BUILD_DIR/cache/ais-catcher"
MIN_FREE_GB="${MIN_FREE_GB:-4}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    # In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
    [[ -n ${GITHUB_ACTIONS:-} ]] || mountpoint -q "$BUILD_DIR" \
        || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    # Auf einem arm64-Rechner (GitHub-Actions-Runner) wird nativ gebaut, ohne Emulation.
    if [[ $(dpkg --print-architecture) != arm64 ]]; then
        bf=/proc/sys/fs/binfmt_misc/qemu-aarch64
        [[ -f $bf ]] || fehler "arm64-Emulation fehlt: sudo apt install qemu-user-binfmt"
        grep -q '^flags:.*F' "$bf" || fehler "arm64-Emulation ohne F-Flag – qemu-user-binfmt/qemu-user-static installieren"
    fi
    frei=$(df -BG --output=avail "$BUILD_DIR" | tail -1 | tr -dc 0-9)
    (( frei >= MIN_FREE_GB )) || fehler "Zu wenig Platz auf $BUILD_DIR: ${frei} GB frei, ${MIN_FREE_GB} GB nötig"
    mkdir -p "$OUT" "$CACHE"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    image="kali-uconsole-ais-arm64:$(sha256sum "$dir/Containerfile.ais-catcher" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.ais-catcher" "$dir" >/dev/null
    fi
    info "Baue AIS-catcher $AIS_TAG (arm64 über qemu, $JOBS Jobs) – kann eine Weile dauern"
    podman run --rm --platform linux/arm64 \
        -v "$dir/ais-catcher.sh:/ais-catcher.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e AIS_REPO -e AIS_TAG -e PKG_REVISION -e JOBS="$JOBS" \
        "$image" bash /ais-catcher.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
set -x
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"

SRC=/cache/ais-src
if [[ ! -d $SRC/.git ]]; then
    rm -rf "$SRC"; git init -q "$SRC"; git -C "$SRC" remote add origin "$AIS_REPO"
fi
git -C "$SRC" fetch -q --depth 1 origin "refs/tags/$AIS_TAG:refs/tags/$AIS_TAG"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "refs/tags/$AIS_TAG"
git -C "$SRC" clean -qfdx

VER=${AIS_TAG#v}
DEB_VERSION="${VER}-${PKG_REVISION}"
info "AIS-catcher $VER → $DEB_VERSION"

# Bauen – CMake erkennt nur die vorhandenen SDR-Bibliotheken (hier nur librtlsdr)
build=$SRC/build
rm -rf "$build"; mkdir -p "$build"; cd "$build"
cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_POLICY_VERSION_MINIMUM=3.5
make -j"$JOBS"

# Paketbaum: nur die Programmdatei (die Weboberfläche ist einkompiliert)
P=$(mktemp -d)
install -D -m755 "$build/AIS-catcher" "$P/usr/bin/AIS-catcher"
file "$P/usr/bin/AIS-catcher" | grep -q aarch64 || fehler "AIS-catcher ist nicht arm64"
# der RTL-SDR-Treiber muss dabei sein (sonst wurde librtlsdr nicht erkannt)
ldd "$P/usr/bin/AIS-catcher" | grep -q librtlsdr || fehler "AIS-catcher ist nicht gegen librtlsdr gebaut"

install -D -m644 "$SRC/LICENSE" "$P/usr/share/doc/ais-catcher/copyright" 2>/dev/null || \
    printf 'AIS-catcher – GPL-3.0, siehe https://github.com/jvde-github/AIS-catcher\n' > "$P/usr/share/doc/ais-catcher/copyright"
cat > "$P/usr/share/doc/ais-catcher/README.uconsole" <<TXT
AIS-catcher $VER, unverändert aus $AIS_REPO ($AIS_TAG) für arm64 gebaut.
Nur der RTL-SDR-Treiber ist einkompiliert (AIO-Board). Die Weboberfläche ist eingebaut.
Auf der uConsole schaltet der Starter aus uconsole-ais den RTL-SDR ein/aus (SDR-Verriegelung).
TXT

mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<CTL
Package: ais-catcher
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Homepage: https://github.com/jvde-github/AIS-catcher
Description: AIS-catcher – AIS-Empfänger für Schiffe (RTL-SDR) mit Weboberfläche
 Zweikanal-AIS-Empfänger (161,975 + 162,025 MHz) mit eingebautem Webserver,
 der die empfangenen Schiffe auf einer Karte zeigt. Unverändert aus den Quellen
 für arm64 gebaut (nur RTL-SDR-Treiber).
 .
 Auf der ClockworkPi uConsole schaltet der Starter aus uconsole-ais den RTL-SDR
 des AIO-Boards mit ein und aus (ein Programm am SDR gleichzeitig).
CTL

# Abhängigkeiten der Programmdatei automatisch ermitteln (librtlsdr, libusb, zlib, libc++ …)
( cd "$P" && dpkg-shlibdeps -O usr/bin/AIS-catcher 2>/dev/null ) >/tmp/shlibs || true
extra=$(sed -n 's/^shlibs:Depends=//p' /tmp/shlibs 2>/dev/null)
[[ -n $extra ]] && printf 'Depends: %s\n' "$extra" >> "$P/DEBIAN/control"

chmod -R u=rwX,go=rX "$P"
rm -f /out/ais-catcher_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "/out/ais-catcher_${DEB_VERSION}_arm64.deb" >/dev/null
info "Fertig: /out/ais-catcher_${DEB_VERSION}_arm64.deb ($(du -h "/out/ais-catcher_${DEB_VERSION}_arm64.deb" | cut -f1))"
