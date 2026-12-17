#!/usr/bin/env bash
# urh.sh – baut Universal Radio Hacker (URH) für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# URH (https://github.com/jopohl/urh, GPL-3.0) ist ein Werkzeug zum Aufnehmen, Dekodieren und
# Analysieren unbekannter Funkprotokolle. Kali/Debian haben kein Paket dafür (nur pip/snap),
# darum bauen wir es aus einem festen Git-Tag. URH hat Cython-Erweiterungen (C++) und native
# SDR-Treiber, die für arm64 kompiliert werden müssen – deshalb ein Kali-arm64-Container (qemu).
#
# Es wird nur der RTL-SDR-Treiber einkompiliert (passend zum AIO-Board); so bleibt das Paket
# schlank und hängt nur von librtlsdr ab. Mehr Treiber ließen sich über weitere -dev-Pakete im
# Containerfile ergänzen. Die reinen Python-/Qt-Teile kommen zur Laufzeit aus Kali (python3-pyqt6,
# python3-numpy, python3-psutil). Weil die kompilierten Teile an die Python-Version gebunden sind,
# muss URH nach einem Python-Versionssprung in Kali neu gebaut werden (später per GitHub Actions).
#
# Ergebnis: $BUILD_DIR/out/urh/urh_<version>_arm64.deb  (repo.sh dev nimmt es mit)
# Danach greift der Starter aus uconsole-sdr-analysis (SDR-Verriegelung) über dpkg-divert.
#
# Aufruf:
#   ./build/urh.sh
#   URH_TAG=v2.10.0 ./build/urh.sh      anderer Stand
#   JOBS=2 ./build/urh.sh               weniger parallel

set -euo pipefail

URH_REPO="${URH_REPO:-https://github.com/jopohl/urh}"
URH_TAG="${URH_TAG:-v2.10.0}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/urh"
CACHE="$BUILD_DIR/cache/urh"
MIN_FREE_GB="${MIN_FREE_GB:-6}"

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
    image="kali-uconsole-urh-arm64:$(sha256sum "$dir/Containerfile.urh" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.urh" "$dir" >/dev/null
    fi
    info "Baue URH $URH_TAG (arm64 über qemu, $JOBS Jobs) – kann eine Weile dauern"
    podman run --rm --platform linux/arm64 \
        -v "$dir/urh.sh:/urh.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e URH_REPO -e URH_TAG -e PKG_REVISION -e JOBS="$JOBS" \
        "$image" bash /urh.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
set -x
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"

SRC=/cache/urh-src
if [[ ! -d $SRC/.git ]]; then
    rm -rf "$SRC"; git init -q "$SRC"; git -C "$SRC" remote add origin "$URH_REPO"
fi
git -C "$SRC" fetch -q --depth 1 origin "refs/tags/$URH_TAG:refs/tags/$URH_TAG"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "refs/tags/$URH_TAG"
git -C "$SRC" clean -qfdx

VER=$(sed -n 's/^VERSION *= *"\([0-9.]*\)".*/\1/p' "$SRC/src/urh/version.py" | head -1)
[[ -n $VER ]] || fehler "URH-Version nicht gefunden (src/urh/version.py)"
DEB_VERSION="${VER}-${PKG_REVISION}"
info "URH $VER → $DEB_VERSION"

# Nur den RTL-SDR-Treiber bauen (librtlsdr-dev ist im Container, die anderen nicht)
mkdir -p /cache/wheel
rm -f /cache/wheel/urh-*.whl
export MAKEFLAGS="-j$JOBS"
pip3 wheel --no-deps --no-build-isolation --no-cache-dir -w /cache/wheel "$SRC"
whl=$(ls /cache/wheel/urh-*.whl) || fehler "kein Wheel gebaut"
[[ $whl == *aarch64* || $whl == *arm64* ]] || fehler "Wheel ist nicht arm64: $(basename "$whl")"

# Paketbaum aufbauen
P=$(mktemp -d)
LIB=$P/usr/lib/urh
mkdir -p "$LIB"
pip3 install --no-deps --no-index --target "$LIB" "$whl"
find "$LIB" -name '__pycache__' -prune -exec rm -rf {} +
# Die kompilierten Treiber prüfen: der RTL-SDR muss dabei sein
ls "$LIB"/urh/dev/native/lib/*.so >/dev/null 2>&1 || fehler "keine kompilierten SDR-Treiber im Paket"
ls "$LIB"/urh/dev/native/lib/rtlsdr*.so >/dev/null 2>&1 || fehler "RTL-SDR-Treiber fehlt im Paket"
ls "$LIB"/urh/cythonext/*.so >/dev/null 2>&1 || fehler "Cython-Erweiterungen fehlen im Paket"

# Starter: URH über die gebündelten Quellen starten (python3 -m läuft über den Einstiegspunkt)
install -D -m755 /dev/stdin "$P/usr/bin/urh" <<'SH'
#!/bin/sh
# Universal Radio Hacker – Quellen liegen unverändert in /usr/lib/urh
export PYTHONPATH="/usr/lib/urh${PYTHONPATH:+:$PYTHONPATH}"
exec python3 -c 'from urh.main import main; main()' "$@"
SH
install -D -m755 /dev/stdin "$P/usr/bin/urh_cli" <<'SH'
#!/bin/sh
export PYTHONPATH="/usr/lib/urh${PYTHONPATH:+:$PYTHONPATH}"
exec python3 -c 'from urh.cli.urh_cli import main; main()' "$@"
SH
# Startmenü-Eintrag und Symbol aus den Quellen übernehmen, falls vorhanden
if [[ -f $SRC/data/urh.desktop ]]; then
    install -D -m644 "$SRC/data/urh.desktop" "$P/usr/share/applications/urh.desktop"
fi
for px in 16 24 32 48 64 128 256; do
    icon=$SRC/data/icons/appicon.png
    [[ -f $icon ]] && install -D -m644 "$icon" "$P/usr/share/icons/hicolor/${px}x${px}/apps/urh.png" && break
done

# Lizenz
install -D -m644 "$SRC/LICENSE" "$P/usr/share/doc/urh/copyright" 2>/dev/null || \
    printf 'URH – GPL-3.0, siehe https://github.com/jopohl/urh\n' > "$P/usr/share/doc/urh/copyright"
cat > "$P/usr/share/doc/urh/README.uconsole" <<TXT
Universal Radio Hacker $VER, unverändert aus $URH_REPO ($URH_TAG) für arm64 gebaut.
Nur der RTL-SDR-Treiber ist einkompiliert (AIO-Board). Python-/Qt-Teile kommen aus Kali.
/usr/bin/urh startet „python3 -m urh“ über /usr/lib/urh. Auf der uConsole schaltet der
Starter aus uconsole-sdr-analysis zusätzlich den RTL-SDR ein/aus (SDR-Verriegelung).
TXT

# Abhängigkeiten der kompilierten Treiber ermitteln (librtlsdr, libusb …)
mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<CTL
Package: urh
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Homepage: https://github.com/jopohl/urh
Depends: python3 (>= 3.9), python3-pyqt6, python3-numpy, python3-psutil, python3-setuptools
Description: Universal Radio Hacker – Funkprotokolle untersuchen
 Aufnehmen, Dekodieren und Analysieren unbekannter Funkprotokolle, mit grafischer
 Oberfläche. Unverändert aus den Quellen für arm64 gebaut (nur RTL-SDR-Treiber).
 .
 Auf der ClockworkPi uConsole schaltet der Starter aus uconsole-sdr-analysis den
 RTL-SDR des AIO-Boards mit ein und aus (ein Programm am SDR gleichzeitig).
CTL

# shlibdeps für die .so der Treiber/Cython-Teile (ergänzt librtlsdr usw. automatisch)
( cd "$P" && dpkg-shlibdeps -O usr/lib/urh/urh/dev/native/lib/*.so usr/lib/urh/urh/cythonext/*.so 2>/dev/null ) >/tmp/shlibs || true
extra=$(sed -n 's/^shlibs:Depends=//p' /tmp/shlibs 2>/dev/null)
if [[ -n $extra ]]; then
    sed -i "s/^\(Depends: .*\)$/\1, $extra/" "$P/DEBIAN/control"
fi

chmod -R u=rwX,go=rX "$P"
rm -f /out/urh_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "/out/urh_${DEB_VERSION}_arm64.deb" >/dev/null
info "Fertig: /out/urh_${DEB_VERSION}_arm64.deb ($(du -h "/out/urh_${DEB_VERSION}_arm64.deb" | cut -f1))"
