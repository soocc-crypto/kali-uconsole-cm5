#!/usr/bin/env bash
# satdump.sh – baut SatDump (Wettersatelliten-Empfang/Bilder) für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# SatDump (https://github.com/SatDump/SatDump, GPL-3.0) empfängt und dekodiert Wetter- und
# andere Satelliten (NOAA APT, Meteor LRPT, …) über den RTL-SDR und erzeugt Bilder. Es war in
# Kali, wurde aber im Nov 2026 entfernt → wir bauen es aus einem festen Git-Tag im Kali-arm64-
# Container (qemu, wie SDR++Brown/URH). Nur librtlsdr ist drin → SatDump kompiliert nur den
# RTL-SDR-Treiber ein (andere Backends überspringt es, wenn deren -dev-Pakete fehlen). GUI an.
#
# Ergebnis: $BUILD_DIR/out/satdump/satdump_<version>_arm64.deb  (repo.sh dev nimmt es mit; bei
# >95 MB landet es automatisch in der großen Paketquelle). /usr/bin/satdump (Konsole) +
# /usr/bin/satdump-ui (Oberfläche) + Daten unter /usr/share/satdump.
# Auf dem Gerät schaltet der Starter aus uconsole-satdump den RTL-SDR ein/aus (SDR-Verriegelung).
#
# Aufruf:
#   ./build/satdump.sh
#   SATDUMP_TAG=1.2.2 ./build/satdump.sh

set -euo pipefail

SATDUMP_REPO="${SATDUMP_REPO:-https://github.com/SatDump/SatDump}"
SATDUMP_TAG="${SATDUMP_TAG:-1.2.2}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/satdump"
CACHE="$BUILD_DIR/cache/satdump"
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
    image="kali-uconsole-satdump-arm64:$(sha256sum "$dir/Containerfile.satdump" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.satdump" "$dir" >/dev/null
    fi
    info "Baue SatDump $SATDUMP_TAG (arm64 über qemu, $JOBS Jobs) – kann lange dauern"
    podman run --rm --platform linux/arm64 \
        -v "$dir/satdump.sh:/satdump.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e SATDUMP_REPO -e SATDUMP_TAG -e PKG_REVISION -e JOBS="$JOBS" -e KEEP_BUILD \
        "$image" bash /satdump.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
set -x
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"

SRC=/cache/satdump-src
if [[ ! -d $SRC/.git ]]; then
    rm -rf "$SRC"; git init -q "$SRC"; git -C "$SRC" remote add origin "$SATDUMP_REPO"
fi
if [[ -z ${KEEP_BUILD:-} ]]; then
    git -C "$SRC" fetch -q --depth 1 origin "refs/tags/$SATDUMP_TAG:refs/tags/$SATDUMP_TAG"
    git -C "$SRC" -c advice.detachedHead=false checkout -q --force "refs/tags/$SATDUMP_TAG"
    git -C "$SRC" clean -qfdx
fi

VER=${SATDUMP_TAG#v}
DEB_VERSION="${VER}-${PKG_REVISION}"
info "SatDump $VER → $DEB_VERSION"

# Quell-Patches – nur anfassen, wenn wirklich nötig. (sed -i schreibt die Datei sonst bei jedem
# Lauf neu und setzt den Zeitstempel → make baut alles neu, was den Header einbindet; v. a.
# calibration.h ist weit eingebunden. Darum vorher per grep prüfen, ob noch etwas zu ändern ist.)
# (1) -march=native rauswerfen (zielt im qemu-Container auf die falsche CPU → SIGILL auf dem CM5).
# grep ohne Treffer liefert Exit 1 → mit set -e/pipefail würde das Skript hier abbrechen → || true
{ grep -rlZ -- '-march=native' "$SRC" --include=CMakeLists.txt --include='*.cmake' 2>/dev/null || true; } \
    | xargs -0 -r sed -i 's/-march=native/-mcpu=cortex-a76/g'
# (2) GCC 15 / libvolk-Kollision: calibration.h definiert c1/c2/e_num als Makros; die neuere
#     volk_common.h benutzt c1/c2 als Bezeichner in ihren Polynom-Funktionen → "expected
#     unqualified-id". Fix wie im Upstream/AUR-Patch: aus den #define-Makros getypte
#     constexpr-Konstanten machen, dann lecken sie nicht mehr in volk-Header.
cal="$SRC/src-core/common/calibration.h"
if [[ -f $cal ]] && grep -q '^#define c1 ' "$cal"; then
    sed -i -E 's/^#define (c1|c2|e_num) (.+)$/constexpr double \1 = \2;/' "$cal"
fi

build=$SRC/build
# KEEP_BUILD=1 behält das Build-Verzeichnis (Wiederaufnahme nach Abbruch, spart den Neuaufbau).
# Mit JOBS=1 läuft der Rest dann seriell → ein Compilerfehler steht sauber als letzte Zeile.
[[ -n ${KEEP_BUILD:-} ]] || rm -rf "$build"
mkdir -p "$build"; cd "$build"
# Kali rolling hat GCC 15. Der prüft Template-Rümpfe strenger: das mitgelieferte sol2 hat eine
# nie benutzte, kaputte emplace()-Funktion (ruft construct() auf, das die Referenz-Variante
# nicht kennt) → -Wtemplate-body-Fehler. -fpermissive stuft solche Fehler auf Warnungen herab
# (unkritisch, da die Funktion nie instanziiert wird). -std=gnu17 hält den C-Teil (libacars)
# von den strengeren C23-Regeln (Funktionszeiger, leere Parameterlisten) fern. -Wno-error sorgt
# dafür, dass keine dieser Warnungen den Build abbricht.
# HDF5 liegt bei Debian/Kali nicht im Standard-Lib-Pfad, sondern unter
# /usr/lib/<triplet>/hdf5/serial/. Ohne -L dort findet der Linker -lhdf5/-lhdf5_hl nicht
# (Plugin official_products_support). Den SONAME der realen libhdf5_serial.so.* findet der
# Loader auf dem Gerät im Standardpfad, Laufzeit ist also in Ordnung.
hdf5dir="/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)/hdf5/serial"
cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DBUILD_GUI=ON \
         -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
         -DCMAKE_CXX_FLAGS="-fpermissive -Wno-error" \
         -DCMAKE_C_FLAGS="-std=gnu17 -Wno-error" \
         -DCMAKE_SHARED_LINKER_FLAGS="-L$hdf5dir" \
         -DCMAKE_EXE_LINKER_FLAGS="-L$hdf5dir"
make -j"$JOBS"

STAGE=$(mktemp -d)
make install DESTDIR="$STAGE"
[[ -x $STAGE/usr/bin/satdump ]] || fehler "satdump-Programm nicht installiert"
file "$STAGE/usr/bin/satdump" | grep -q aarch64 || fehler "satdump ist nicht arm64"
ldd "$STAGE/usr/bin/satdump" | grep -q librtlsdr || info "Hinweis: satdump nicht direkt gegen librtlsdr gelinkt (Treiber evtl. als Plugin – ok)"

install -D -m644 "$SRC/LICENSE" "$STAGE/usr/share/doc/satdump/copyright" 2>/dev/null || \
    printf 'SatDump – GPL-3.0, siehe https://github.com/SatDump/SatDump\n' > "$STAGE/usr/share/doc/satdump/copyright"

mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CTL
Package: satdump
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Homepage: https://github.com/SatDump/SatDump
Description: SatDump – Wettersatelliten empfangen und Bilder dekodieren (RTL-SDR)
 Empfängt und dekodiert Satelliten (NOAA APT, Meteor LRPT u. v. m.) über den
 RTL-SDR und erzeugt Bilder. Unverändert aus den Quellen für arm64 gebaut
 (nur RTL-SDR-Treiber). Mit grafischer Oberfläche (satdump-ui) und Konsole (satdump).
 .
 Auf der ClockworkPi uConsole schaltet der Starter aus uconsole-satdump den
 RTL-SDR des AIO-Boards mit ein und aus (ein Programm am SDR gleichzeitig).
CTL

# Laufzeit-Abhängigkeiten (fftw, volk, nng, glfw, hdf5, librtlsdr, libcurl …) + Laufzeit zenity.
# dpkg-shlibdeps braucht eine debian/control-Umgebung und lieferte hier nichts Verlässliches
# (libnng & Co. fehlten im Depends). Stattdessen die von ALLEN gebauten Binärdateien (satdump,
# satdump-ui und alle Plugin-.so) benötigten SONAMEs auslesen, im System zu Dateien auflösen und
# die zugehörigen Debian-Pakete als Depends eintragen. Eigene, im Paket mitgelieferte Bibliotheken
# (libsatdump_core.so, lib*_support.so) kennt ldconfig nicht → werden übersprungen.
declare -A dep_pkgs
while read -r so; do
    [[ -z $so ]] && continue
    libpath=$(ldconfig -p | awk -v s="$so" '$1==s {print $NF; exit}')
    [[ -z $libpath ]] && continue
    pkg=$(dpkg -S "$libpath" 2>/dev/null | head -n1 | cut -d: -f1)
    [[ -n $pkg ]] && dep_pkgs[$pkg]=1
done < <(find "$STAGE/usr" -type f -exec objdump -p {} + 2>/dev/null | awk '/NEEDED/{print $2}' | sort -u)
deps=$(printf '%s\n' "${!dep_pkgs[@]}" | sort | paste -sd, - | sed 's/,/, /g')
info "Ermittelte Depends: zenity${deps:+, $deps}"
printf 'Depends: zenity%s\n' "${deps:+, $deps}" >> "$STAGE/DEBIAN/control"

chmod -R u=rwX,go=rX "$STAGE"
rm -f /out/satdump_*.deb
dpkg-deb --root-owner-group -Zxz --build "$STAGE" "/out/satdump_${DEB_VERSION}_arm64.deb" >/dev/null
info "Fertig: /out/satdump_${DEB_VERSION}_arm64.deb ($(du -h "/out/satdump_${DEB_VERSION}_arm64.deb" | cut -f1))"
