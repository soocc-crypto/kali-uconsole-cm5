#!/usr/bin/env bash
# sdrpp-brown.sh – baut SDR++Brown (Fork von SDR++) für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# SDR++Brown (https://github.com/sannysanoff/SDRPlusPlusBrown, GPL-3.0) bringt mehr Decoder
# als das SDR++ aus Kali, u. a. DAB/DAB+, FT8, Pager, Meteor, Radiosonden. Es gibt kein
# Paket für Kali, deshalb bauen wir den Quellcode UNVERÄNDERT aus einem festen Commit.
#
# Ablauf: Kali-Container in arm64 (auf dem Laptop über qemu – langsam, dafür genau gegen
# die Kali-Bibliotheken der uConsole gebaut), cmake + make, Paket „sdrpp-brown“
# (ersetzt Kalis sdrpp: Provides/Conflicts/Replaces sdrpp). Zwischenspeicher (Quellen, ccache)
# unter $BUILD_DIR/cache/sdrpp-brown – der erste Build dauert lange (1–2 h), danach deutlich kürzer.
# Der DAB+-Decoder lädt beim Bauen seine Bausteine in festen Versionen von GitHub nach.
#
# Abgeschaltet: Discord-Anzeige (schickt Statusdaten an Discord), TETRA-Demodulator (holt den
# Sprach-Codec von ETSI – Weitergabe als fertiges Programm lizenzrechtlich unklar),
# SDRplay (braucht eine unfreie Herstellerbibliothek).
#
# Ergebnis: $BUILD_DIR/out/sdrpp-brown/sdrpp-brown_<version>_arm64.deb (repo.sh dev nimmt es mit)
#
# Aufruf:
#   ./build/sdrpp-brown.sh
#   BROWN_COMMIT=<hash> ./build/sdrpp-brown.sh     anderer Stand
#   JOBS=2 ./build/sdrpp-brown.sh                  weniger parallel (Laptop bleibt bedienbar)

set -euo pipefail

BROWN_REPO="${BROWN_REPO:-https://github.com/sannysanoff/SDRPlusPlusBrown}"
BROWN_COMMIT="${BROWN_COMMIT:-c4535db9403c85e0088496f609ed04aa1fba6feb}"   # 23.11.2026
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/sdrpp-brown"
CACHE="$BUILD_DIR/cache/sdrpp-brown"
MIN_FREE_GB="${MIN_FREE_GB:-10}"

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
    image="kali-uconsole-sdrpp-brown-arm64:$(sha256sum "$dir/Containerfile.sdrpp-brown" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.sdrpp-brown" "$dir" >/dev/null
    fi
    info "Baue SDR++Brown ${BROWN_COMMIT:0:12} (arm64 über qemu, $JOBS Jobs)"
    podman run --rm --platform linux/arm64 \
        -v "$dir/sdrpp-brown.sh:/sdrpp-brown.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e BROWN_REPO -e BROWN_COMMIT -e PKG_REVISION -e JOBS="$JOBS" \
        "$image" bash /sdrpp-brown.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------- im Container (arm64) ----------------
export DEBIAN_FRONTEND=noninteractive
export CCACHE_DIR=/cache/ccache CCACHE_MAXSIZE=5G
SRC=/cache/src
mkdir -p "$CCACHE_DIR"
[[ $(dpkg --print-architecture) == arm64 ]] || fehler "Container ist nicht arm64"

info "Quellen: $BROWN_COMMIT"
if [[ ! -d $SRC/.git ]]; then
    rm -rf "$SRC"; git init -q "$SRC"; git -C "$SRC" remote add origin "$BROWN_REPO"
fi
git -C "$SRC" fetch -q --depth 1 origin "$BROWN_COMMIT"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force FETCH_HEAD
git -C "$SRC" clean -qfdx
STAND=$(git -C "$SRC" show -s --format=%cd --date=format:%Y%m%d HEAD)
KURZ=$(git -C "$SRC" rev-parse --short=7 HEAD)
DEB_VERSION="1.2.1+brown.git${STAND}.${KURZ}-${PKG_REVISION}"
info "  Stand $STAND ($KURZ) → Version $DEB_VERSION"

info "Konfigurieren"
rm -rf /cache/build; mkdir -p /cache/build
cmake -S "$SRC" -B /cache/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
    -DOPT_BUILD_DISCORD_PRESENCE=OFF \
    -DOPT_BUILD_CH_TETRA_DEMODULATOR=OFF \
    -DOPT_BUILD_SDRPLAY_SOURCE=OFF \
    -DOPT_BUILD_OSA103_SOURCE=OFF \
    > /cache/cmake.log 2>&1 || { tail -40 /cache/cmake.log; fehler "cmake fehlgeschlagen (Log: cache/sdrpp-brown/cmake.log)"; }
grep -q 'DISCORD' /cache/build/CMakeCache.txt && grep -q 'OPT_BUILD_DISCORD_PRESENCE:BOOL=OFF' /cache/build/CMakeCache.txt \
    || fehler "Discord-Modul nicht abgeschaltet"

info "Bauen (das dauert)"
make -C /cache/build -j"$JOBS" > /cache/make.log 2>&1 || { tail -60 /cache/make.log; fehler "Bauen fehlgeschlagen (Log: cache/sdrpp-brown/make.log)"; }
ccache -s 2>/dev/null | grep -iE 'hits|misses' | head -3 || true

info "Paket sdrpp-brown $DEB_VERSION"
P=/cache/pkg; rm -rf "$P"; mkdir -p "$P"
make -C /cache/build install DESTDIR="$P" > /cache/install.log 2>&1 || { tail -30 /cache/install.log; fehler "make install fehlgeschlagen"; }
[[ -x $P/usr/bin/sdrpp ]] || fehler "/usr/bin/sdrpp fehlt im Paket"
file -b "$P/usr/bin/sdrpp" | grep -q 'ARM aarch64' || fehler "sdrpp ist nicht arm64"
ls "$P"/usr/lib/sdrpp/plugins/ 2>/dev/null | grep -q dabplus || fehler "DAB+-Decoder fehlt im Paket"
ls "$P"/usr/lib/sdrpp/plugins/ 2>/dev/null | grep -qi discord && fehler "Discord-Modul ist im Paket"
find "$P" -type f \( -name '*.so*' -o -perm -u+x \) -exec sh -c 'file -b "$1" | grep -q ELF && strip --strip-unneeded "$1"' _ {} \;
doc=$P/usr/share/doc/sdrpp-brown; mkdir -p "$doc"
cp "$SRC/license" "$doc/copyright"
[[ -f $SRC/decoder_modules/dabplus_decoder/THIRD_PARTY.md ]] && cp "$SRC/decoder_modules/dabplus_decoder/THIRD_PARTY.md" "$doc/THIRD_PARTY-dabplus.md"
cat > "$doc/README.uconsole" <<TXT
SDR++Brown für den ClockworkPi uConsole (CM5), unverändert gebaut
Quelle: $BROWN_REPO
Commit: $(git -C "$SRC" rev-parse HEAD) ($STAND)
Abgeschaltet: Discord-Anzeige, TETRA-Demodulator, SDRplay, OSA103
TXT

# Abhängigkeiten aus den gelinkten Bibliotheken (dpkg-shlibdeps)
mkdir -p /cache/shl/debian; echo "Source: sdrpp-brown" > /cache/shl/debian/control
mapfile -t elfs < <(find "$P" -type f -exec sh -c 'file -b "$1" | grep -q "^ELF" && echo "$1"' _ {} \;)
deps=$(cd /cache/shl && dpkg-shlibdeps -O -l"$P/usr/lib" -l"$P/usr/lib/sdrpp" "${elfs[@]}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')
[[ -n $deps ]] || fehler "Abhängigkeiten nicht ermittelbar (dpkg-shlibdeps)"

mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<CTL
Package: sdrpp-brown
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Depends: $deps
Provides: sdrpp
Conflicts: sdrpp
Replaces: sdrpp
Homepage: $BROWN_REPO
Description: SDR++Brown – SDR-Empfänger mit vielen Decodern (DAB+, FT8, Pager …)
 Fork von SDR++ mit zusätzlichen Decodern (u. a. DAB/DAB+, FT8, Pager,
 Meteor, Radiosonden), unverändert aus dem Quellcode gebaut für den
 ClockworkPi uConsole (CM5, arm64). Ersetzt das sdrpp-Paket von Kali.
 Abgeschaltet: Discord-Anzeige, TETRA-Demodulator, SDRplay.
CTL
rm -f /out/sdrpp-brown_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "/out/sdrpp-brown_${DEB_VERSION}_arm64.deb" >/dev/null
rm -rf "$P"
info "  $(du -h /out/sdrpp-brown_"${DEB_VERSION}"_arm64.deb | cut -f1)  sdrpp-brown_${DEB_VERSION}_arm64.deb"
