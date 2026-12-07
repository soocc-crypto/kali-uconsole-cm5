#!/usr/bin/env bash
# acars.sh – baut acarsdec (ACARS) + dumpvdl2 (VDL2) + libacars für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# ACARS/VDL2 sind digitale Flugfunk-Textnachrichten. Decoder:
#   - acarsdec (https://github.com/TLeconte/acarsdec, GPL) – ACARS auf ~131 MHz
#   - dumpvdl2 (https://github.com/szpajder/dumpvdl2, GPL-3.0) – VDL Mode 2 auf ~136,975 MHz
# Beide brauchen libacars (https://github.com/szpajder/libacars, Nachrichten-Zerlegung).
# Keins liegt in Kali/Debian-apt, darum bauen wir alle drei aus festen Git-Tags im Kali-arm64-
# Container (qemu, wie SDR++Brown/URH). Nur der RTL-SDR-Treiber ist einkompiliert (AIO-Board).
#
# Ergebnis (repo.sh dev nimmt sie mit):
#   $BUILD_DIR/out/acars/libacars2_<ver>_arm64.deb
#   $BUILD_DIR/out/acars/acarsdec_<ver>_arm64.deb
#   $BUILD_DIR/out/acars/dumpvdl2_<ver>_arm64.deb
# Auf dem Gerät schalten die Starter aus uconsole-acars den RTL-SDR ein/aus (SDR-Verriegelung).
#
# Aufruf:
#   ./build/acars.sh
#   ACARS_TAG=acarsdec-3.7 VDL2_TAG=v2.7.0 LIBACARS_TAG=v2.2.3 ./build/acars.sh

set -euo pipefail

LIBACARS_REPO="${LIBACARS_REPO:-https://github.com/szpajder/libacars}"
LIBACARS_TAG="${LIBACARS_TAG:-v2.2.3}"
ACARS_REPO="${ACARS_REPO:-https://github.com/TLeconte/acarsdec}"
ACARS_TAG="${ACARS_TAG:-acarsdec-3.7}"
VDL2_REPO="${VDL2_REPO:-https://github.com/szpajder/dumpvdl2}"
VDL2_TAG="${VDL2_TAG:-v2.7.0}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/acars"
CACHE="$BUILD_DIR/cache/acars"
MIN_FREE_GB="${MIN_FREE_GB:-4}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    mountpoint -q "$BUILD_DIR" || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    bf=/proc/sys/fs/binfmt_misc/qemu-aarch64
    [[ -f $bf ]] || fehler "arm64-Emulation fehlt: sudo apt install qemu-user-binfmt"
    grep -q '^flags:.*F' "$bf" || fehler "arm64-Emulation ohne F-Flag – qemu-user-binfmt/qemu-user-static installieren"
    frei=$(df -BG --output=avail "$BUILD_DIR" | tail -1 | tr -dc 0-9)
    (( frei >= MIN_FREE_GB )) || fehler "Zu wenig Platz auf $BUILD_DIR: ${frei} GB frei, ${MIN_FREE_GB} GB nötig"
    mkdir -p "$OUT" "$CACHE"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    image="kali-uconsole-acars-arm64:$(sha256sum "$dir/Containerfile.acars" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.acars" "$dir" >/dev/null
    fi
    info "Baue libacars $LIBACARS_TAG, acarsdec $ACARS_TAG, dumpvdl2 $VDL2_TAG (arm64 über qemu, $JOBS Jobs)"
    podman run --rm --platform linux/arm64 \
        -v "$dir/acars.sh:/acars.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e LIBACARS_REPO -e LIBACARS_TAG -e ACARS_REPO -e ACARS_TAG -e VDL2_REPO -e VDL2_TAG \
        -e PKG_REVISION -e JOBS="$JOBS" \
        "$image" bash /acars.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
set -x
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"

hole() {   # $1 = Repo, $2 = Tag, $3 = Zielordner im Cache
    local repo=$1 tag=$2 ziel=/cache/$3
    if [[ ! -d $ziel/.git ]]; then
        rm -rf "$ziel"; git init -q "$ziel"; git -C "$ziel" remote add origin "$repo"
    fi
    git -C "$ziel" fetch -q --depth 1 origin "refs/tags/$tag:refs/tags/$tag"
    git -C "$ziel" -c advice.detachedHead=false checkout -q --force "refs/tags/$tag"
    git -C "$ziel" clean -qfdx
    printf '%s' "$ziel"
}

# --- libacars bauen und ins System installieren (acarsdec/dumpvdl2 linken dagegen) -----------
LA_SRC=$(hole "$LIBACARS_REPO" "$LIBACARS_TAG" libacars-src)
LA_VER=${LIBACARS_TAG#v}
rm -rf "$LA_SRC/build"; mkdir -p "$LA_SRC/build"; cd "$LA_SRC/build"
cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_POLICY_VERSION_MINIMUM=3.5
make -j"$JOBS"
make install           # ins Container-System, damit die Decoder dagegen bauen
ldconfig
# noch einmal in einen sauberen Baum, um die Dateien fürs Paket zu greifen
LA_STAGE=$(mktemp -d)
make install DESTDIR="$LA_STAGE"

# --- acarsdec bauen -------------------------------------------------------------------------
AC_SRC=$(hole "$ACARS_REPO" "$ACARS_TAG" acarsdec-src)
AC_VER=${ACARS_TAG#acarsdec-}
# acarsdec setzt add_compile_options(-Ofast -march=native). Im qemu-Container zielt „native“
# auf die Build-CPU, nicht auf den Cortex-A76 des CM5 → der echte Chip bekommt eine illegale
# Instruktion (SIGILL in initRtl, Absturz beim Start). Auf die CPU des CM5 festnageln.
sed -i 's/-march=native/-mcpu=cortex-a76/g' "$AC_SRC/CMakeLists.txt"
rm -rf "$AC_SRC/build"; mkdir -p "$AC_SRC/build"; cd "$AC_SRC/build"
cmake .. -DCMAKE_BUILD_TYPE=Release -Drtl=ON -DCMAKE_POLICY_VERSION_MINIMUM=3.5
make -j"$JOBS"
AC_BIN=$(find "$AC_SRC/build" -maxdepth 2 -type f -name acarsdec | head -1)
[[ -n $AC_BIN ]] || fehler "acarsdec-Programm nicht gefunden"

# --- dumpvdl2 bauen -------------------------------------------------------------------------
VD_SRC=$(hole "$VDL2_REPO" "$VDL2_TAG" dumpvdl2-src)
VD_VER=${VDL2_TAG#v}
rm -rf "$VD_SRC/build"; mkdir -p "$VD_SRC/build"; cd "$VD_SRC/build"
cmake .. -DCMAKE_BUILD_TYPE=Release -DRTLSDR=ON -DCMAKE_POLICY_VERSION_MINIMUM=3.5
make -j"$JOBS"
VD_BIN=$(find "$VD_SRC/build" -maxdepth 2 -type f -name dumpvdl2 | head -1)
[[ -n $VD_BIN ]] || fehler "dumpvdl2-Programm nicht gefunden"

# --- Pakete schnüren ------------------------------------------------------------------------
baue_deb() {   # $1 = Paketname, $2 = Version, $3 = Depends, $4 = Beschreibungsdatei, $P wird genutzt
    local name=$1 ver=$2 deps=$3 beschr=$4
    mkdir -p "$P/DEBIAN"
    {
        printf 'Package: %s\n' "$name"
        printf 'Version: %s\n' "$ver"
        printf 'Architecture: arm64\n'
        printf 'Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>\n'
        printf 'Section: hamradio\nPriority: optional\n'
        [[ -n $deps ]] && printf 'Depends: %s\n' "$deps"
        cat "$beschr"
    } > "$P/DEBIAN/control"
    chmod -R u=rwX,go=rX "$P"
    rm -f "/out/${name}_"*.deb
    dpkg-deb --root-owner-group -Zxz --build "$P" "/out/${name}_${ver}_arm64.deb" >/dev/null
    info "Fertig: /out/${name}_${ver}_arm64.deb ($(du -h "/out/${name}_${ver}_arm64.deb" | cut -f1))"
}

# libacars2: nur die Laufzeit-Bibliothek (keine Header/Entwicklerdateien)
LA_DEB_VER="${LA_VER}-${PKG_REVISION}"
P=$(mktemp -d)
libso=$(find "$LA_STAGE" -name 'libacars-2.so.*' | head -1)
[[ -n $libso ]] || fehler "libacars-Laufzeitbibliothek nicht gefunden"
libdir=$(dirname "${libso#$LA_STAGE}")
mkdir -p "$P$libdir"
# echte .so-Datei + SONAME-Symlink übernehmen
cp -a "$LA_STAGE$libdir"/libacars-2.so.* "$P$libdir/"
install -D -m644 "$LA_SRC/LICENSE.md" "$P/usr/share/doc/libacars2/copyright" 2>/dev/null || \
    printf 'libacars – siehe https://github.com/szpajder/libacars\n' > "$P/usr/share/doc/libacars2/copyright"
install -D -m755 /dev/stdin "$P/DEBIAN/postinst" <<'SH'
#!/bin/sh
set -e
ldconfig || true
exit 0
SH
install -D -m755 /dev/stdin "$P/DEBIAN/postrm" <<'SH'
#!/bin/sh
set -e
ldconfig 2>/dev/null || true
exit 0
SH
cat > /tmp/d-libacars <<'TXT'
Description: libacars – Zerlegung von ACARS-/VDL2-Nachrichten (Laufzeitbibliothek)
 Gemeinsame Bibliothek für acarsdec und dumpvdl2, unverändert aus den Quellen
 für arm64 gebaut. Zeigt den Inhalt von ACARS- und VDL-Mode-2-Nachrichten lesbar an.
TXT
# Abhängigkeiten der Bibliothek automatisch (zlib, libxml2, libjansson …)
( cd "$P" && dpkg-shlibdeps -O --ignore-missing-info "$P$libdir"/libacars-2.so.* 2>/dev/null ) >/tmp/s || true
ladeps=$(sed -n 's/^shlibs:Depends=//p' /tmp/s 2>/dev/null)
baue_deb libacars2 "$LA_DEB_VER" "$ladeps" /tmp/d-libacars

# acarsdec
AC_DEB_VER="${AC_VER}-${PKG_REVISION}"
P=$(mktemp -d)
install -D -m755 "$AC_BIN" "$P/usr/bin/acarsdec"
file "$P/usr/bin/acarsdec" | grep -q aarch64 || fehler "acarsdec ist nicht arm64"
install -D -m644 "$AC_SRC/COPYING" "$P/usr/share/doc/acarsdec/copyright" 2>/dev/null || \
    printf 'acarsdec – GPL, siehe https://github.com/TLeconte/acarsdec\n' > "$P/usr/share/doc/acarsdec/copyright"
cat > /tmp/d-acarsdec <<'TXT'
Homepage: https://github.com/TLeconte/acarsdec
Description: acarsdec – ACARS-Decoder für den RTL-SDR
 Dekodiert ACARS-Flugfunk-Textnachrichten (~131 MHz) über den RTL-SDR, mehrere
 Kanäle gleichzeitig. Unverändert aus den Quellen für arm64 gebaut (nur RTL-SDR).
 .
 Auf der ClockworkPi uConsole schalten die Starter aus uconsole-acars den RTL-SDR
 des AIO-Boards mit ein und aus (ein Programm am SDR gleichzeitig).
TXT
( cd "$P" && dpkg-shlibdeps -O --ignore-missing-info usr/bin/acarsdec 2>/dev/null ) >/tmp/s || true
acdeps=$(sed -n 's/^shlibs:Depends=//p' /tmp/s 2>/dev/null)
baue_deb acarsdec "$AC_DEB_VER" "libacars2 (>= $LA_DEB_VER)${acdeps:+, $acdeps}" /tmp/d-acarsdec

# dumpvdl2
VD_DEB_VER="${VD_VER}-${PKG_REVISION}"
P=$(mktemp -d)
install -D -m755 "$VD_BIN" "$P/usr/bin/dumpvdl2"
file "$P/usr/bin/dumpvdl2" | grep -q aarch64 || fehler "dumpvdl2 ist nicht arm64"
install -D -m644 "$VD_SRC/LICENSE" "$P/usr/share/doc/dumpvdl2/copyright" 2>/dev/null || \
    printf 'dumpvdl2 – GPL-3.0, siehe https://github.com/szpajder/dumpvdl2\n' > "$P/usr/share/doc/dumpvdl2/copyright"
cat > /tmp/d-dumpvdl2 <<'TXT'
Homepage: https://github.com/szpajder/dumpvdl2
Description: dumpvdl2 – VDL-Mode-2-Decoder für den RTL-SDR
 Dekodiert digitalen Flugfunk (VDL Mode 2, ~136,975 MHz) über den RTL-SDR.
 Unverändert aus den Quellen für arm64 gebaut (nur RTL-SDR).
 .
 Auf der ClockworkPi uConsole schalten die Starter aus uconsole-acars den RTL-SDR
 des AIO-Boards mit ein und aus (ein Programm am SDR gleichzeitig).
TXT
( cd "$P" && dpkg-shlibdeps -O --ignore-missing-info usr/bin/dumpvdl2 2>/dev/null ) >/tmp/s || true
vddeps=$(sed -n 's/^shlibs:Depends=//p' /tmp/s 2>/dev/null)
baue_deb dumpvdl2 "$VD_DEB_VER" "libacars2 (>= $LA_DEB_VER)${vddeps:+, $vddeps}" /tmp/d-dumpvdl2
