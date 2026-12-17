#!/usr/bin/env bash
# tempest-sdr.sh – baut Tempest-SDR (Bildschirm-Abstrahlung sichtbar machen) für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Tempest-SDR (deltj/TempestSDR, GPL-3.0) rekonstruiert aus der unbeabsichtigten Funkabstrahlung
# von Bildschirmen grob deren Bild (van-Eck-Phreaking). Es ist eine Java-GUI (Swing) mit nativen
# JNI-Bibliotheken. Weder in Kali noch in Debian → wir bauen es aus einem festen Git-Commit im
# Kali-arm64-Container (qemu, wie SatDump/URH). Nur das RTL-SDR-Plugin wird mitgebaut.
#
# arm64-Port (das originale Makefile kennt nur X86/X64):
#   - Der Java-Lader (TSDRLibrary.java) bildet aus os.arch: enthält "arm" → ARM, sonst enthält
#     "64" → X64. Auf arm64 ist os.arch = "aarch64" → er sucht die Libs unter lib/LINUX/X64/.
#   - Darum bauen wir mit ARCHNAME=X64 (richtiger Ablageort), aber COMPILATION_TYPE= leer, damit
#     NICHT -m64 gesetzt wird (das lehnt aarch64-gcc ab). Beide Variablen werden per Kommandozeile
#     gesetzt und von make an alle Unter-Makefiles vererbt.
#   - Airspy/HackRF/BladeRF aus der PLUGINS-Liste im JavaGUI-Makefile entfernen (nur RTL-SDR).
#
# Ergebnis: $BUILD_DIR/out/tempest-sdr/tempest-sdr_<version>_arm64.deb  (repo.sh dev nimmt es mit).
# Installiert /usr/share/tempest-sdr/JTempestSDR.jar + /usr/bin/tempest-sdr (Starter: java -jar).
# Auf dem Gerät schaltet der Starter aus uconsole-tempest den RTL-SDR ein/aus (SDR-Verriegelung).
#
# Aufruf:
#   ./build/tempest-sdr.sh

set -euo pipefail

TEMPEST_REPO="${TEMPEST_REPO:-https://github.com/deltj/TempestSDR}"
TEMPEST_COMMIT="${TEMPEST_COMMIT:-99afe0536a92db20f48afeff32e8027d9c11cfec}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/tempest-sdr"
CACHE="$BUILD_DIR/cache/tempest-sdr"
MIN_FREE_GB="${MIN_FREE_GB:-2}"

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
    image="kali-uconsole-tempest-arm64:$(sha256sum "$dir/Containerfile.tempest-sdr" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.tempest-sdr" "$dir" >/dev/null
    fi
    info "Baue Tempest-SDR (arm64 über qemu) – klein, geht schnell"
    podman run --rm --platform linux/arm64 \
        -v "$dir/tempest-sdr.sh:/tempest-sdr.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e TEMPEST_REPO -e TEMPEST_COMMIT -e PKG_REVISION \
        "$image" bash /tempest-sdr.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
set -x
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"

SRC=/cache/tempestsdr-src
if [[ ! -d $SRC/.git ]]; then
    rm -rf "$SRC"; git init -q "$SRC"; git -C "$SRC" remote add origin "$TEMPEST_REPO"
fi
git -C "$SRC" fetch -q --depth 1 origin "$TEMPEST_COMMIT"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "$TEMPEST_COMMIT"
git -C "$SRC" clean -qfdx

VER=1.0
DEB_VERSION="${VER}+git${PKG_REVISION}"
info "Tempest-SDR $TEMPEST_COMMIT → $DEB_VERSION"

# Nur RTL-SDR: die anderen Linux-Plugins aus der PLUGINS-Liste des JavaGUI-Makefiles entfernen.
sed -i '/^PLUGINS += TSDRPlugin_Airspy/d; /^PLUGINS += TSDRPlugin_HackRF/d; /^PLUGINS += TSDRPlugin_BladeRF/d' \
    "$SRC/JavaGUI/makefile"

JAVA_HOME=$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")
[[ -f $JAVA_HOME/include/jni.h ]] || fehler "jni.h nicht gefunden unter $JAVA_HOME (default-jdk?)"
export JAVA_HOME

# Bauen: ARCHNAME=X64 (richtiger Ablageort für den Lader), COMPILATION_TYPE= leer (kein -m64).
make -C "$SRC" clean >/dev/null 2>&1 || true
make -C "$SRC" all ARCHNAME=X64 COMPILATION_TYPE= JAVA_HOME="$JAVA_HOME"

jarfile="$SRC/JavaGUI/JTempestSDR.jar"
libdir="$SRC/JavaGUI/lib/LINUX/X64"
[[ -f $jarfile ]] || fehler "JTempestSDR.jar wurde nicht gebaut"
[[ -f $libdir/libTSDRLibraryNDK.so ]] || fehler "native JNI-Bibliothek fehlt (libTSDRLibraryNDK.so)"
[[ -f $libdir/libTSDRPlugin_librtlsdr.so ]] || fehler "RTL-SDR-Plugin fehlt (libTSDRPlugin_librtlsdr.so)"
file "$libdir/libTSDRLibraryNDK.so" | grep -q aarch64 || fehler "native Bibliothek ist nicht arm64"

STAGE=$(mktemp -d)
install -D -m644 "$jarfile" "$STAGE/usr/share/tempest-sdr/JTempestSDR.jar"
install -D -m755 /dev/stdin "$STAGE/usr/bin/tempest-sdr" <<'LAUNCH'
#!/bin/bash
# tempest-sdr – startet die Tempest-SDR-GUI. Die nativen Bibliotheken liegen im JAR und werden
# zur Laufzeit entpackt. Paket tempest-sdr (deltj/TempestSDR, GPL-3.0, unverändert gebaut).
exec java -jar /usr/share/tempest-sdr/JTempestSDR.jar "$@"
LAUNCH

install -D -m644 "$SRC/license.txt" "$STAGE/usr/share/doc/tempest-sdr/copyright" 2>/dev/null || \
    printf 'Tempest-SDR (deltj/TempestSDR) – GPL-3.0, siehe https://github.com/deltj/TempestSDR\n' \
        > "$STAGE/usr/share/doc/tempest-sdr/copyright"

mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CTL
Package: tempest-sdr
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Homepage: https://github.com/deltj/TempestSDR
Description: Tempest-SDR – Bildschirm-Abstrahlung sichtbar machen (RTL-SDR)
 Rekonstruiert aus der unbeabsichtigten Funkabstrahlung von Bildschirmen grob
 deren Bildinhalt (van-Eck-Phreaking). Java-GUI mit nativen Bibliotheken,
 unverändert aus den Quellen für arm64 gebaut (nur RTL-SDR-Plugin).
 .
 Auf der ClockworkPi uConsole schaltet der Starter aus uconsole-tempest den
 RTL-SDR des AIO-Boards mit ein und aus (ein Programm am SDR gleichzeitig).
CTL

# Laufzeit-Abhängigkeiten der nativen Bibliotheken (librtlsdr, boost …) aus den .so ermitteln
# (robust, wie bei satdump) + default-jre für die Swing-GUI.
declare -A dep_pkgs
while read -r so; do
    [[ -z $so ]] && continue
    libpath=$(ldconfig -p | awk -v s="$so" '$1==s {print $NF; exit}')
    [[ -z $libpath ]] && continue
    pkg=$(dpkg -S "$libpath" 2>/dev/null | head -n1 | cut -d: -f1)
    [[ -n $pkg ]] && dep_pkgs[$pkg]=1
done < <(find "$SRC/JavaGUI/lib" -name '*.so' -exec objdump -p {} + 2>/dev/null | awk '/NEEDED/{print $2}' | sort -u)
deps=$(printf '%s\n' "${!dep_pkgs[@]}" | sort | paste -sd, - | sed 's/,/, /g')
info "Ermittelte Depends: default-jre${deps:+, $deps}"
printf 'Depends: default-jre%s\n' "${deps:+, $deps}" >> "$STAGE/DEBIAN/control"

chmod -R u=rwX,go=rX "$STAGE"
rm -f /out/tempest-sdr_*.deb
dpkg-deb --root-owner-group -Zxz --build "$STAGE" "/out/tempest-sdr_${DEB_VERSION}_arm64.deb" >/dev/null
info "Fertig: /out/tempest-sdr_${DEB_VERSION}_arm64.deb ($(du -h "/out/tempest-sdr_${DEB_VERSION}_arm64.deb" | cut -f1))"
