#!/usr/bin/env bash
# dtc.sh – baut libfdt1 und device-tree-compiler für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# rpi-eeprom (Startreihenfolge im Menü) braucht über raspi-utils beide Pakete. Kali liefert sie
# für arm64 zeitweise nicht aus (27.12.2026), darum bauen wir sie unverändert aus einem festen
# Git-Tag von https://github.com/dgibson/dtc (GPL-2.0-or-later bzw. BSD-2-Clause).
#
# Version: 1.8.1-0uconsole… ist kleiner als 1.8.1-1 – bringt Kali die Pakete wieder, nimmt apt Kalis.
#
# Ergebnis: $BUILD_DIR/out/dtc/{libfdt1,device-tree-compiler}_<version>_arm64.deb  (repo.sh dev nimmt sie mit)
#
# Aufruf:
#   ./build/dtc.sh
#   DTC_TAG=v1.8.0 ./build/dtc.sh      anderer Stand

set -euo pipefail

DTC_REPO="${DTC_REPO:-https://github.com/dgibson/dtc}"
DTC_TAG="${DTC_TAG:-v1.8.1}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/dtc"
CACHE="$BUILD_DIR/cache/dtc"
MIN_FREE_GB="${MIN_FREE_GB:-3}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    export DTC_REPO DTC_TAG PKG_REVISION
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
    image="kali-uconsole-dtc-arm64:$(sha256sum "$dir/Containerfile.dtc" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.dtc" "$dir" >/dev/null
    fi
    info "Baue dtc $DTC_TAG (arm64, $JOBS Jobs)"
    podman run --rm --platform linux/arm64 \
        -v "$dir/dtc.sh:/dtc.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e DTC_REPO -e DTC_TAG -e PKG_REVISION -e JOBS="$JOBS" \
        "$image" bash /dtc.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
set -x
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"

SRC=/cache/dtc-src
if [[ ! -d $SRC/.git ]]; then
    git init -q "$SRC"; git -C "$SRC" remote add origin "$DTC_REPO"
fi
git -C "$SRC" fetch -q --depth 1 origin "refs/tags/$DTC_TAG:refs/tags/$DTC_TAG"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "refs/tags/$DTC_TAG"
git -C "$SRC" clean -qfdx
cd "$SRC"

VER=${DTC_TAG#v}
DEB_VERSION="${VER}-0uconsole${PKG_REVISION}"
LIBDIR=/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)
ZIEL=$(mktemp -d)
ziel=(PREFIX=/usr LIBDIR="$LIBDIR" NO_PYTHON=1)
make -j"$JOBS" "${ziel[@]}"
make "${ziel[@]}" DESTDIR="$ZIEL" install

# Aufteilen wie Debian: Bibliothek in libfdt1, Programme in device-tree-compiler
L=$(mktemp -d); P=$(mktemp -d)
mkdir -p "$L$LIBDIR" "$P/usr/bin"
cp -a "$ZIEL$LIBDIR"/libfdt.so.1* "$L$LIBDIR/"
cp -a "$ZIEL/usr/bin/." "$P/usr/bin/"
lib=$(readlink -f "$L$LIBDIR/libfdt.so.1")
objdump -p "$lib" | grep -q 'SONAME *libfdt.so.1$' || fehler "libfdt hat nicht den Namen libfdt.so.1"
file "$P/usr/bin/dtc" "$lib" | grep -c 'ARM aarch64' | grep -qx 2 || fehler "Ergebnis ist nicht arm64"

# Läuft der frisch gebaute Compiler? Kleiner Device Tree hin und zurück
printf '/dts-v1/;\n/ { model = "uconsole-probe"; };\n' > "$ZIEL/probe.dts"
LD_LIBRARY_PATH="$L$LIBDIR" "$P/usr/bin/dtc" -I dts -O dtb -o "$ZIEL/probe.dtb" "$ZIEL/probe.dts"
[[ $(LD_LIBRARY_PATH="$L$LIBDIR" "$P/usr/bin/fdtget" "$ZIEL/probe.dtb" / model) == uconsole-probe ]] || fehler "dtc/fdtget funktionieren nicht"

# Mindestversion von libc und libyaml aus den Programmen (libfdt1 tragen wir selbst ein)
abhaengig() {   # Paketbaum, Dateien …
    local baum=$1 tmp; shift
    tmp=$(mktemp -d); mkdir -p "$tmp/debian"; printf 'Source: dtc\n\nPackage: dtc\nArchitecture: any\n' > "$tmp/debian/control"
    ( cd "$tmp" && dpkg-shlibdeps -O --ignore-missing-info -l"$L$LIBDIR" "$@" ) \
        | sed -n 's/^shlibs:Depends=//p' | sed -E 's/(, *)?libfdt1[^,]*//; s/^, *//'
}
dep_lib=$(abhaengig "$L" "$lib")
dep_dtc=$(abhaengig "$P" "$P/usr/bin/dtc" "$P/usr/bin/fdtget" "$P/usr/bin/fdtput" "$P/usr/bin/fdtdump" "$P/usr/bin/fdtoverlay")
[[ $dep_lib == *libc6* && $dep_dtc == *libc6* ]] || fehler "Abhängigkeiten nicht ermittelt ($dep_lib / $dep_dtc)"

paket() {   # Name Baum Section Depends Kurzbeschreibung Langbeschreibung [weitere Felder]
    install -d "$2/DEBIAN" "$2/usr/share/doc/$1"
    { echo "dtc/libfdt $VER, unverändert aus $DTC_REPO ($DTC_TAG)."; echo; cat README.license; echo; cat GPL; echo; cat BSD-2-Clause; } > "$2/usr/share/doc/$1/copyright"
    {
        printf 'Package: %s\nVersion: %s\nArchitecture: arm64\n' "$1" "$DEB_VERSION"
        printf 'Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>\n'
        printf 'Section: %s\nPriority: optional\nDepends: %s\n' "$3" "$4"
        [[ -z ${7:-} ]] || printf '%s\n' "$7"
        printf 'Homepage: %s\nDescription: %s\n %s\n' "$DTC_REPO" "$5" "$6"
    } > "$2/DEBIAN/control"
}
paket libfdt1 "$L" libs "$dep_lib" "Flat Device Trees manipulation library" \
    "Unverändert aus den Quellen gebaut, für raspi-utils/rpi-eeprom auf der uConsole." "Multi-Arch: same"
printf 'libfdt 1 libfdt1 (>= %s)\n' "$VER" > "$L/DEBIAN/shlibs"
printf 'activate-noawait ldconfig\n' > "$L/DEBIAN/triggers"
paket device-tree-compiler "$P" devel "$dep_dtc, libfdt1 (>= $VER)" "Device Tree Compiler for Flat Device Trees" \
    "Unverändert aus den Quellen gebaut, für raspi-utils/rpi-eeprom auf der uConsole."

rm -f /out/libfdt1_*.deb /out/device-tree-compiler_*.deb
for b in "$L" "$P"; do
    strip --strip-unneeded "$lib" "$P"/usr/bin/{dtc,fdtget,fdtput,fdtdump,fdtoverlay} 2>/dev/null || true
    chmod -R u=rwX,go=rX "$b"
    name=$(sed -n 's/^Package: //p' "$b/DEBIAN/control")
    dpkg-deb --root-owner-group -Zxz --build "$b" "/out/${name}_${DEB_VERSION}_arm64.deb" >/dev/null
    info "Fertig: ${name}_${DEB_VERSION}_arm64.deb"
done
