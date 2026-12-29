#!/usr/bin/env bash
# zephcore.sh – baut ZephCore (MeshCore für Linux) für die uConsole als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# ZephCore (https://github.com/liquidraver/ZephCore, MIT) läuft als normales Linux-Programm
# und spricht den SX1262 direkt über /dev/spidev* und /dev/gpiochip* an. Die Pin-Nummern
# werden beim Bauen festgelegt – deshalb gibt es kein fertiges Programm für die uConsole.
# Wir bauen den Quellcode UNVERÄNDERT (fester Release-Tag) und geben nur unsere
# Voreinstellung config/zephcore/uconsole-aio-v2.conf (+ .overlay) als EXTRA_CONF_FILE mit.
#
# Ablauf (Kali-Container, nativ auf dem Laptop, Cross-Compiler für arm64):
#   ZephCore-Tag holen → west init/update (Zephyr in der von ZephCore festgelegten Version,
#   ohne die großen hal_*-Module) → west build native_sim/native/64 → Paket „zephcore“.
# Zwischenspeicher: $BUILD_DIR/cache/zephcore (Quellen, venv, ccache) – der erste Lauf lädt
# einige GB, danach nur Änderungen.
#
# Ergebnis: $BUILD_DIR/out/zephcore/zephcore_<version>-<bauzeit>_arm64.deb
#           (nur /usr/bin/zephcore + Lizenz/Doku; Dienst und Einrichtung kommen
#            später im Paket uconsole-meshcore). repo.sh dev nimmt es mit.
#
# Aufruf:
#   ./build/zephcore.sh
#   ZEPHCORE_TAG=1.18.4-zephcore ./build/zephcore.sh      andere Version
#   ZEPHYR_PROJECT_FILTER= ./build/zephcore.sh            alle Zephyr-Module holen
#   SYSROOT_DIR=/pfad ./build/zephcore.sh                 Sysroot vorgeben (sonst automatisch)
#   ZEPHCORE_DEBUG=1 ./build/zephcore.sh                  Fehlersuche: ausführliches Funk-Protokoll,
#        nur das Programm nach out/zephcore/debug/zephcore (kein Paket, nicht in der Paketquelle)

set -euo pipefail

ZEPHCORE_REPO="${ZEPHCORE_REPO:-https://github.com/liquidraver/ZephCore}"
ZEPHCORE_TAG="${ZEPHCORE_TAG:-1.19.2-zephcore}"
PRESET_NAME="${PRESET_NAME:-uconsole-aio-v2}"
# Für native_sim unnötige, große Zephyr-Module weglassen (west manifest.project-filter)
ZEPHYR_PROJECT_FILTER="${ZEPHYR_PROJECT_FILTER--hal_.*,-nrf_hw_models,-nrf_wifi,-babblesim_.*,-trusted-firmware-.*,-tflite-micro,-openthread}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"   # jeder Build neuer → apt aktualisiert
ZEPHCORE_DEBUG="${ZEPHCORE_DEBUG:-0}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten,
# bis sie beschreibbar ist – sonst scheitert das erste mkdir mit „Keine Berechtigung“
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/zephcore"
CACHE="$BUILD_DIR/cache/zephcore"
MIN_FREE_GB="${MIN_FREE_GB:-10}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    # In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
    [[ -n ${GITHUB_ACTIONS:-} ]] || mountpoint -q "$BUILD_DIR" \
        || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    PRESET_DIR="$REPO_DIR/config/zephcore"
    [[ -f $PRESET_DIR/$PRESET_NAME.conf && -f $PRESET_DIR/$PRESET_NAME.overlay ]] \
        || fehler "Voreinstellung fehlt: $PRESET_DIR/$PRESET_NAME.{conf,overlay}"
    frei=$(df -BG --output=avail "$BUILD_DIR" | tail -1 | tr -dc 0-9)
    (( frei >= MIN_FREE_GB )) || fehler "Zu wenig Platz auf $BUILD_DIR: ${frei} GB frei, ${MIN_FREE_GB} GB nötig"
    mkdir -p "$OUT" "$CACHE"
    dir="$REPO_DIR/build"
    arch=$(podman info --format '{{.Host.Arch}}')
    image="kali-uconsole-zephcore-$arch:$(sha256sum "$dir/Containerfile.zephcore" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue Container (einmalig)"
        podman build -q --platform "linux/$arch" -t "$image" -f "$dir/Containerfile.zephcore" "$dir" >/dev/null
    fi
    info "Baue ZephCore $ZEPHCORE_TAG mit Voreinstellung $PRESET_NAME"
    podman run --rm --platform "linux/$arch" \
        -v "$dir/zephcore.sh:/zephcore.sh:ro" \
        -v "$PRESET_DIR:/preset:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e ZEPHCORE_REPO -e ZEPHCORE_TAG -e PRESET_NAME -e ZEPHYR_PROJECT_FILTER -e PKG_REVISION -e ZEPHCORE_DEBUG \
        -e SYSROOT_DIR \
        "$image" bash /zephcore.sh --im-container
    if [[ $ZEPHCORE_DEBUG == 1 ]]; then info "Fertig (Debug):"; ls -1 "$OUT/debug/zephcore"
    else info "Fertig:"; ls -1 "$OUT"/*.deb; fi
    exit 0
fi

# ---------------- im Container ----------------
export DEBIAN_FRONTEND=noninteractive
export CCACHE_DIR=/cache/ccache
WS=/cache/ws
mkdir -p "$WS" "$CCACHE_DIR"

# west + Python-Pakete in einem venv im Zwischenspeicher
if [[ ! -x /cache/venv/bin/west ]]; then
    info "Python-Umgebung anlegen (einmalig)"
    rm -rf /cache/venv
    python3 -m venv /cache/venv
    /cache/venv/bin/pip install -q --upgrade pip
    /cache/venv/bin/pip install -q west
fi
export PATH="/cache/venv/bin:$PATH"

info "ZephCore-Quellen: $ZEPHCORE_TAG"
# Das ZephCore-Repo IST der west-Arbeitsbereich: west.yml liegt in zephcore/, Zephyr und
# die Module landen daneben (zephyr/, modules/ – von ZephCore per .gitignore ausgenommen).
if [[ ! -d $WS/.git ]]; then
    rm -rf "$WS"
    git -c advice.detachedHead=false clone -q --depth 1 --branch "$ZEPHCORE_TAG" "$ZEPHCORE_REPO" "$WS"
else
    git -C "$WS" fetch -q -f --depth 1 origin "refs/tags/$ZEPHCORE_TAG:refs/tags/$ZEPHCORE_TAG"
    git -C "$WS" -c advice.detachedHead=false checkout -q --force "refs/tags/$ZEPHCORE_TAG"
    git -C "$WS" clean -qfd     # ohne -x: zephyr/, modules/, .west/ bleiben
fi
ZC_COMMIT=$(git -C "$WS" rev-parse --short=12 HEAD)
ZC_VERSION=$(sed -n 's/^set(ZEPHCORE_FIRMWARE_VERSION "\(.*\)")/\1/p' "$WS/zephcore/CMakeLists.txt")
[[ -n $ZC_VERSION ]] || fehler "Version nicht gefunden (zephcore/CMakeLists.txt)"
DEB_VERSION="${ZC_VERSION%-zephcore}-$PKG_REVISION"
[[ $DEB_VERSION =~ ^[0-9] ]] || fehler "Unerwartete Version: $ZC_VERSION"
info "  Version $ZC_VERSION, Commit $ZC_COMMIT"

cd "$WS"
[[ -d .west ]] || west init -l zephcore
if [[ -n $ZEPHYR_PROJECT_FILTER ]]; then
    west config manifest.project-filter -- "$ZEPHYR_PROJECT_FILTER"
else
    west config -d manifest.project-filter 2>/dev/null || true
fi
# ZephCore wendet seine Zephyr-Patches beim Konfigurieren selbst an. Vor west update
# Zephyr und Module auf den sauberen Stand zurücksetzen – die Patches kommen beim Bauen wieder.
if [[ -d zephyr/.git ]]; then
    west forall -c 'git reset -q --hard && git clean -qfdx' >/dev/null 2>&1 || true
fi
info "Zephyr und Module holen (west update, beim ersten Mal einige GB)"
west update --narrow -o=--depth=1 >/dev/null

# Python-Pakete von Zephyr nur neu installieren, wenn sich die Liste geändert hat
req=zephyr/scripts/requirements-base.txt
stempel=$(sha256sum "$req" | cut -c1-16)
if [[ $(cat /cache/venv/.zephyr-req 2>/dev/null) != "$stempel" ]]; then
    info "Python-Pakete für Zephyr"
    pip install -q -r "$req"
    echo "$stempel" > /cache/venv/.zephyr-req
fi
export ZEPHYR_BASE="$WS/zephyr"

confs="/preset/$PRESET_NAME.conf"
if [[ $ZEPHCORE_DEBUG == 1 ]]; then
    printf 'CONFIG_LORA_LOG_LEVEL_DBG=y\n' > /cache/lora-dbg.conf
    confs+=";/cache/lora-dbg.conf"
    info "Debug-Build: ausführliches Funk-Protokoll"
fi
# Sysroot: Zephyr sucht es sich sonst selbst, indem es unter /usr nach libc.a stöbert.
# Es findet dann /usr/lib/aarch64-linux-gnu, und dort liegen keine Header - der Build
# bricht bei der ersten Datei ab, die stdint.h oder string.h braucht. Also vorgeben.
if [[ -z ${SYSROOT_DIR:-} ]]; then
    if [[ -f /usr/aarch64-linux-gnu/include/stdint.h ]]; then
        SYSROOT_DIR=/usr/aarch64-linux-gnu      # amd64-Container: echter Cross-Compiler
    elif [[ -f /usr/include/stdint.h && $(dpkg --print-architecture) == arm64 ]]; then
        SYSROOT_DIR=/                           # arm64-Container: der Compiler baut nativ
    else
        fehler "Keine C-Header für aarch64 gefunden (libc6-dev-arm64-cross?)"
    fi
fi
info "Baue (native_sim/native/64, aarch64, Sysroot $SYSROOT_DIR)"
rm -rf /cache/build
west build -b native_sim/native/64 zephcore -d /cache/build -- \
    -DZEPHYR_TOOLCHAIN_VARIANT=cross-compile \
    -DNATIVE_TARGET_HOST=aarch64 \
    -DCROSS_COMPILE=/usr/bin/aarch64-linux-gnu- \
    -DSYSROOT_DIR="$SYSROOT_DIR" \
    -DEXTRA_CONF_FILE="$confs"
BIN="/cache/build/zephyr/zephcore_native_linux.exe"
[[ -f $BIN ]] || fehler "Programm wurde nicht gebaut: $BIN"
file -b "$BIN" | grep -q 'ARM aarch64' || fehler "Programm ist nicht arm64: $(file -b "$BIN")"
grep -q 'CONFIG_ZEPHCORE_BOARD_NAME="uConsole' /cache/build/zephyr/.config \
    || fehler "Voreinstellung $PRESET_NAME wurde nicht übernommen"
grep -Eq '^CONFIG_(PM_DEVICE_RUNTIME|LORA_SX126X_NATIVE_SLEEP)=y' /cache/build/zephyr/.config \
    && fehler "Schlafmodus des Funkchips ist noch an – Voreinstellung prüfen"
grep -q '"/dev/spidev1.0"' /cache/build/zephyr/zephyr.dts \
    || fehler "spidev1.0 fehlt im Device Tree – Overlay prüfen"

if [[ $ZEPHCORE_DEBUG == 1 ]]; then
    install -Dm755 "$BIN" /out/debug/zephcore
    info "  Debug-Programm: out/zephcore/debug/zephcore"
    exit 0
fi

# Abhängigkeiten aus den gelinkten Bibliotheken ableiten
mapfile -t libs < <(aarch64-linux-gnu-objdump -p "$BIN" | awk '/NEEDED/ { print $2 }')
deps="libc6"
for l in "${libs[@]}"; do
    case $l in
        libstdc++.so.*) deps+=", libstdc++6" ;;
        libgcc_s.so.*)  deps+=", libgcc-s1" ;;
        libc.so.*|libm.so.*|libpthread.so.*|libdl.so.*|librt.so.*|ld-linux-aarch64.so.*) ;;
        *) fehler "Unbekannte Bibliothek $l – Depends in zephcore.sh ergänzen" ;;
    esac
done
info "  gelinkt: ${libs[*]}"

info "Paket zephcore $DEB_VERSION"
P=$(mktemp -d)
install -Dm755 "$BIN" "$P/usr/bin/zephcore"
aarch64-linux-gnu-strip --strip-unneeded "$P/usr/bin/zephcore"
doc="$P/usr/share/doc/zephcore"
install -Dm644 "$WS/LICENSE" "$doc/copyright"
install -Dm644 "$WS/docs/LINUX_NATIVE.md" "$doc/LINUX_NATIVE.md"
install -Dm644 "/preset/$PRESET_NAME.conf" "$doc/preset/$PRESET_NAME.conf"
install -Dm644 "/preset/$PRESET_NAME.overlay" "$doc/preset/$PRESET_NAME.overlay"
cat > "$doc/README.uconsole" <<EOF
ZephCore $ZC_VERSION für den ClockworkPi uConsole (CM5) mit HackerGadgets AIO V2

Quelle:  $ZEPHCORE_REPO
Tag:     $ZEPHCORE_TAG (Commit $ZC_COMMIT), Quellcode unverändert
Gebaut:  native_sim/native/64 für aarch64, Rolle Companion (TCP-Port 5000)
Voreinstellung: preset/$PRESET_NAME.conf + .overlay (SX1262 an spidev1.0,
                Busy 24, Reset 25, DIO1 26, DIO2 HF-Schalter, DIO3 TCXO 1,8 V)

Knotendaten liegen in meshcore_settings_<hostname>.bin im Arbeitsordner
oder in der Datei aus --flash=<pfad>. Alle Schalter: zephcore --help
EOF
mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<EOF
Package: zephcore
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Depends: $deps
Homepage: $ZEPHCORE_REPO
Description: MeshCore-Knoten (ZephCore) als Linux-Programm für die uConsole
 ZephCore $ZC_VERSION (MeshCore auf Zephyr), unverändert aus dem Quellcode
 gebaut, mit der Funkchip-Belegung der HackerGadgets AIO V2 (SX1262 an
 spidev1.0) im ClockworkPi uConsole (CM5).
 .
 Companion-Rolle: Die MeshCore-App oder Meshy verbindet sich per TCP
 (Port 5000), immer nur ein Client gleichzeitig. Kein Bluetooth, kein GPS.
 .
 Nur das Programm /usr/bin/zephcore; Dienst und Einrichtung liefert
 uconsole-meshcore.
EOF
rm -f /out/zephcore_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "/out/zephcore_${DEB_VERSION}_arm64.deb" >/dev/null
rm -rf "$P"
info "  $(du -h /out/zephcore_"${DEB_VERSION}"_arm64.deb | cut -f1)  zephcore_${DEB_VERSION}_arm64.deb"
