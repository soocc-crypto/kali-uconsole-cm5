#!/usr/bin/env bash
# kernel.sh – baut den Kali-Kernel für den ClockworkPi uConsole (CM5) als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Läuft auf einem x86-64-Debian-Rechner. Der eigentliche Build passiert in einem
# Kali-Container (podman), damit auf dem Rechner selbst nichts installiert wird.
#
# Drei Kanäle, welcher Raspberry-Pi-Zweig dahintersteckt, steht unten unter „Einstellungen“:
#   stable        LTS-Kernel          → $BUILD_DIR/out/kernel/
#   testing       neuer Kernel        → $BUILD_DIR/out/kernel-7/
#   experimental  neuester Kernel     → $BUILD_DIR/out/kernel-experimental/
#
# Ergebnis (im Ausgabeordner des Zweigs):
#   linux-image-<version>-uconsole_*.deb    Kernel, Module, Device Trees, Overlays
#   linux-headers-<version>-uconsole_*.deb  Header (für DKMS, z. B. Nexmon)
#
# Aufruf:
#   ./build/kernel.sh                 LTS-Kernel (stable)
#   ./build/kernel.sh testing         Kernel für testing
#   ./build/kernel.sh experimental    Kernel für experimental

set -euo pipefail

# ---------------------------------------------------------------------------
# Einstellungen
# ---------------------------------------------------------------------------
KERNEL_REPO="${KERNEL_REPO:-https://github.com/raspberrypi/linux}"
# Kanal → Zweig bei Raspberry Pi. Einzige Stelle: versionen.sh und holen.sh lesen sie von hier.
KERNEL_STABLE=rpi-6.18.y
KERNEL_TESTING=rpi-7.3.y
KERNEL_EXPERIMENTAL=rpi-7.4.y
KERNEL_BRANCH="${KERNEL_BRANCH:-stable}"         # Kanal oder Zweig
case "${1:-}" in stable|testing|experimental) KERNEL_BRANCH=$1 ;; esac
case "$KERNEL_BRANCH" in
    stable)       KERNEL_BRANCH=$KERNEL_STABLE ;;
    testing)      KERNEL_BRANCH=$KERNEL_TESTING ;;
    experimental) KERNEL_BRANCH=$KERNEL_EXPERIMENTAL ;;
esac
case "$KERNEL_BRANCH" in
    "$KERNEL_STABLE")  KERNEL_ZWEIG=lts;          KERNEL_OUT=kernel;              KERNEL_SRC=linux ;;
    "$KERNEL_TESTING") KERNEL_ZWEIG=7;            KERNEL_OUT=kernel-7;            KERNEL_SRC=linux-7 ;;
    *)                 KERNEL_ZWEIG=experimental; KERNEL_OUT=kernel-experimental; KERNEL_SRC=linux-experimental ;;
esac
LOCALVERSION="${LOCALVERSION:--uconsole}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"   # jeder Build neuer → apt aktualisiert
KALI_PATCHES="${KALI_PATCHES:-1}"                 # 1 = Kali-Patches (WLAN-Injection) anwenden
STRICT_KALI_PATCHES="${STRICT_KALI_PATCHES:-0}"   # 1 = Abbruch, wenn ein Kali-Patch nicht passt
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten,
# bis sie beschreibbar ist – sonst scheitert das erste mkdir mit „Keine Berechtigung“
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
MIN_FREE_GB="${MIN_FREE_GB:-30}"
# Container-Name enthält eine Prüfsumme des Containerfiles → bei Änderungen automatisch neu bauen
CONTAINER_IMAGE="kali-uconsole-kernel:$(sha256sum "$(dirname "${BASH_SOURCE[0]}")/Containerfile.kernel" | cut -c1-12)"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ---------------------------------------------------------------------------
# Hilfsfunktionen
# ---------------------------------------------------------------------------
LOGDATEI=""
info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; [[ -n $LOGDATEI ]] && echo "==> $*" >> "$LOGDATEI"; return 0; }
warn()  { printf '\033[1;33mWARNUNG:\033[0m %s\n' "$*" >&2; [[ -n $LOGDATEI ]] && echo "WARNUNG: $*" >> "$LOGDATEI"; return 0; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

# ===========================================================================
# Teil 1: auf dem Rechner (Host)
# ===========================================================================
host_main() {
    [[ $(uname -m) == x86_64 ]] || warn "Getestet ist der Build nur auf x86-64 (Cross-Compiler aarch64-linux-gnu-)."
    [[ $EUID -ne 0 ]] || fehler "Bitte als normaler Benutzer starten (nicht mit sudo)."
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"

    # Build-Laufwerk einhängen, falls es als Datei existiert und noch nicht hängt
    # Build-Platte: eigener Datenträger, per fstab unter $BUILD_DIR (siehe build/README.md)
    # In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
    if [[ -z ${GITHUB_ACTIONS:-} ]] && ! mountpoint -q "$BUILD_DIR"; then
        info "Hänge Build-Platte unter $BUILD_DIR ein"
        sudo mount "$BUILD_DIR" 2>/dev/null \
            || fehler "Build-Platte nicht eingehängt: $BUILD_DIR ist kein Mountpoint (Platte angesteckt? fstab-Eintrag?)"
    fi
    mkdir -p "$BUILD_DIR" || fehler "$BUILD_DIR lässt sich nicht anlegen."
    [[ -w "$BUILD_DIR" ]] || fehler "Keine Schreibrechte auf $BUILD_DIR."

    local frei_gb
    frei_gb=$(( $(df --output=avail -k "$BUILD_DIR" | tail -1) / 1024 / 1024 ))
    (( frei_gb >= MIN_FREE_GB )) || fehler "Nur ${frei_gb} GB frei in $BUILD_DIR, mindestens ${MIN_FREE_GB} GB nötig."
    info "Build-Verzeichnis: $BUILD_DIR (${frei_gb} GB frei)"

    if ! podman image exists "$CONTAINER_IMAGE"; then
        info "Baue Build-Container (einmalig, dauert einige Minuten)"
        podman build -t "$CONTAINER_IMAGE" -f "$REPO_DIR/build/Containerfile.kernel" "$REPO_DIR/build"
    fi

    info "Starte Kernel-Build im Container ($KERNEL_BRANCH, Zweig $KERNEL_ZWEIG)"
    # Rootless podman: root im Container = dein Benutzer auf dem Rechner,
    # alle erzeugten Dateien gehören also dir.
    local tty=(); [[ -t 0 ]] && tty=(-it)
    podman run --rm "${tty[@]}" \
        -v "$REPO_DIR:/repo:ro" \
        -v "$BUILD_DIR:/work" \
        -e KERNEL_REPO -e KERNEL_BRANCH -e KERNEL_ZWEIG -e KERNEL_OUT -e KERNEL_SRC -e LOCALVERSION -e PKG_REVISION \
        -e KALI_PATCHES -e STRICT_KALI_PATCHES -e JOBS \
        "$CONTAINER_IMAGE" \
        bash /repo/build/kernel.sh --im-container

    info "Fertig. Pakete liegen in: $BUILD_DIR/out/$KERNEL_OUT/"
    ls -1 "$BUILD_DIR/out/$KERNEL_OUT/"*.deb 2>/dev/null || true
}

# ===========================================================================
# Teil 2: im Container
# ===========================================================================
container_main() {
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    export CCACHE_DIR=/work/ccache
    export KBUILD_BUILD_USER=uconsole KBUILD_BUILD_HOST=kali-uconsole-cm5
    export KDEB_CHANGELOG_DIST=kali-rolling
    export DEBFULLNAME="kali-uconsole-cm5" DEBEMAIL="soocc-crypto@users.noreply.github.com"
    # eigener Quell- und Ausgabeordner je Zweig (kein Neubau von Null beim Wechsel)
    local src=/work/kernel/$KERNEL_SRC
    local out=/work/out/$KERNEL_OUT
    local log=$out/build.log
    mkdir -p /work/kernel "$out" "$CCACHE_DIR"
    : > "$log"
    LOGDATEI="$log"
    KALI_ERGEBNIS="nicht angewendet"; KALI_LISTE=""

    # --- Quellen holen bzw. auf sauberen Stand bringen -----------------------
    if [[ -d "$src/.git" ]]; then
        info "Aktualisiere Kernel-Quellen ($KERNEL_BRANCH)"
        git -C "$src" fetch --depth 1 origin "$KERNEL_BRANCH"
        git -C "$src" reset -q --hard FETCH_HEAD
        git -C "$src" clean -qfdx -e .config
    else
        info "Lade Kernel-Quellen ($KERNEL_BRANCH, nur neuester Stand)"
        git clone --depth 1 --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$src"
    fi
    cd "$src"
    local kver; kver=$(make -s kernelversion)
    local commit; commit=$(git rev-parse --short HEAD)
    info "Kernel $kver (Commit $commit)"

    # --- uConsole-Patches und -Dateien ---------------------------------------
    info "Wende uConsole-Patches an"
    local p
    for p in /repo/kernel/uconsole/patches/*.patch; do
        patch -p1 --forward --no-backup-if-mismatch -s -i "$p" \
            || fehler "uConsole-Patch passt nicht: $(basename "$p") – Kernel-Zweig zu neu/alt?"
    done
    cp -r /repo/kernel/uconsole/files/. .

    # --- Kali-Patches (WLAN-Injection) ---------------------------------------
    if [[ $KALI_PATCHES == 1 ]]; then
        kali_patches_anwenden
    else
        info "Kali-Patches übersprungen (KALI_PATCHES=0)"
    fi

    # --- Konfiguration --------------------------------------------------------
    info "Erzeuge Konfiguration (bcm2712_defconfig + uConsole)"
    make -s bcm2712_defconfig
    scripts/kconfig/merge_config.sh -m .config /repo/kernel/config/uconsole-cm5.config >>"$log" 2>&1
    make -s olddefconfig
    konfiguration_pruefen /repo/kernel/config/uconsole-cm5.config

    # --- Bauen ----------------------------------------------------------------
    local pkgver="${kver}-${PKG_REVISION}"
    info "Baue Kernel-Pakete ($kver$LOCALVERSION, $JOBS Kerne) – das dauert"
    rm -f ../*.deb ../*.buildinfo ../*.changes
    if ! make -j"$JOBS" CC="ccache ${CROSS_COMPILE}gcc" \
            LOCALVERSION="$LOCALVERSION" KDEB_PKGVERSION="$pkgver" \
            bindeb-pkg 2>&1 | tee -a "$log"; then
        fehler "Build fehlgeschlagen, siehe $log"
    fi

    rm -f "$out"/*.deb
    mv ../linux-image-*.deb ../linux-headers-*.deb "$out"/
    rm -f ../linux-libc-dev_*.deb ../*.buildinfo ../*.changes
    cp .config "$out/config-${kver}${LOCALVERSION}"
    {
        echo "kernel=$kver$LOCALVERSION"
        echo "branch=$KERNEL_BRANCH"
        echo "zweig=$KERNEL_ZWEIG"
        echo "commit=$(git rev-parse HEAD)"
        echo "built=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "kali_patches=$KALI_ERGEBNIS"
        printf '%s' "$KALI_LISTE"
    } > "$out/BUILD-INFO"
    info "Pakete:"; ls -1 "$out"/*.deb
}

# Kalis eigene Kernel-Patches aus dem aktuellen Kali-Quellpaket holen und anwenden
kali_patches_anwenden() {
    info "Hole Kali-Kernel-Patches (Quellpaket 'linux' aus kali-rolling)"
    apt-get update -qq
    local url
    url=$(cd /tmp && apt-get source --print-uris -qq linux | grep -o "'[^']*debian\.tar\.xz'" | tr -d "'" | head -1)
    [[ -n $url ]] || { kali_fehler "Kali-Quellpaket nicht gefunden"; return; }

    local dir=/work/kernel/kali-debian
    rm -rf "$dir"; mkdir -p "$dir"
    curl -fsSL "$url" | tar -xJ -C "$dir" || { kali_fehler "Download fehlgeschlagen: $url"; return; }
    info "Kali-Quellpaket: $(basename "$url")"

    local series="$dir/debian/patches/series" anzahl=0 fehl=0 zeile
    [[ -f $series ]] || { kali_fehler "debian/patches/series fehlt"; return; }
    while read -r zeile; do
        zeile="${zeile%%#*}"; zeile="${zeile// /}"
        [[ -n $zeile && ${zeile,,} == *kali* ]] || continue
        # Erst trocken testen, damit ein unpassender Patch nichts halb verändert
        if patch -p1 --forward --dry-run -s -i "$dir/debian/patches/$zeile" >/dev/null 2>&1 \
           && patch -p1 --forward --no-backup-if-mismatch -s -i "$dir/debian/patches/$zeile" >/dev/null; then
            info "  Kali-Patch angewendet: $zeile"; anzahl=$((anzahl+1))
            KALI_LISTE+="  $zeile"$'\n'
        else
            fehl=$((fehl+1))
            kali_fehler "Kali-Patch passt nicht auf den Pi-Kernel: $zeile"
        fi
    done < "$series"
    info "Kali-Patches: $anzahl angewendet, $fehl nicht passend"
    KALI_ERGEBNIS="$anzahl angewendet, $fehl nicht passend ($(basename "$url"))"
    (( anzahl > 0 )) || warn "Kein Kali-Patch angewendet – WLAN-Injection evtl. eingeschränkt."
}

kali_fehler() {
    if [[ $STRICT_KALI_PATCHES == 1 ]]; then fehler "$1"; else warn "$1 (wird übersprungen)"; fi
}

# Prüft, ob jede Option aus dem Fragment wirklich in .config gelandet ist
konfiguration_pruefen() {
    local fragment=$1 fehlt=0 zeile opt wert ist
    while read -r zeile; do
        [[ $zeile =~ ^(CONFIG_[A-Z0-9_]+)=(.*)$ ]] || continue
        opt=${BASH_REMATCH[1]}; wert=${BASH_REMATCH[2]}
        ist=$(grep -E "^${opt}=" .config | cut -d= -f2- || true)
        if [[ "$ist" != "$wert" ]]; then
            warn "  $opt soll $wert sein, ist aber '${ist:-nicht gesetzt}'"
            fehlt=1
        fi
    done < "$fragment"
    (( fehlt == 0 )) || fehler "Kernel-Konfiguration unvollständig (Abhängigkeiten fehlen?)."
    info "Kernel-Konfiguration geprüft: alle uConsole-Optionen gesetzt"
}

# ---------------------------------------------------------------------------
if [[ ${1:-} == --im-container ]]; then
    container_main
else
    host_main
fi
