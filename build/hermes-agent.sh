#!/usr/bin/env bash
# hermes-agent.sh – baut Hermes Agent (Nous Research) als .deb für unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Hermes Agent (https://github.com/NousResearch/hermes-agent, MIT) ist ein KI-Agent fürs
# Terminal. Es gibt kein Debian-/Kali-Paket; Nous unterstützt nur den eigenen Installer
# (Quelltext-Checkout + eigener Paketverwalter „pm“, der Python 3.14, uv, Node, ripgrep und
# ffmpeg in ~/.hermes/tools ablegt). Darum führen wir GENAU diesen Installer unverändert in
# einem Kali-arm64-Container aus – auf einem festen Release-Tag (--commit) – und packen das
# Ergebnis so, wie es auf der uConsole liegen soll:
#
#   /var/lib/hermes/.hermes/hermes-agent   Quelltext-Checkout (Tag $HERMES_TAG)
#   /var/lib/hermes/.hermes/tools          Python, uv, Node, ripgrep, ffmpeg (arm64)
#   /var/lib/hermes/.hermes/installs       Python-Umgebung von pm
#   /var/lib/hermes/.local/bin/hermes      Starter des Installers
#
# /var/lib/hermes ist das Heimatverzeichnis des Systembenutzers „hermes“ (legt das Paket an).
# Der Installer schreibt absolute Pfade (Starter → Python im Werkzeugordner), darum wird im
# Container mit genau diesem HOME gebaut. Nicht ins Paket kommen Einstellungen und Daten
# (.env, config.yaml, Sitzungen, Erinnerungen, Protokolle, Zwischenspeicher) – die legt Hermes
# beim ersten Start selbst an, apt überschreibt sie also nie.
# Ohne Browser (agent-browser/Chromium) und ohne Computer-Use; nachrüstbar mit
# „hermes pm install chromium“ (der Benutzer hermes darf seinen Werkzeugordner beschreiben).
#
# Das Paket ist groß (mehrere hundert MB) → repo.sh legt es in die Paketquelle für große Pakete.
# Updates kommen über apt (neuer Tag hier → bauen → repo.sh); „hermes update“ leitet
# uconsole-hermes um.
#
# Aufruf:
#   ./build/hermes-agent.sh
#   HERMES_TAG=v1.0.7 ./build/hermes-agent.sh     anderer Stand

set -euo pipefail

HERMES_REPO="${HERMES_REPO:-https://github.com/NousResearch/hermes-agent}"
HERMES_TAG="${HERMES_TAG:-v1.1.3}"                     # 18.12.2026
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/hermes-agent"
CACHE="$BUILD_DIR/cache/hermes-agent"
MIN_FREE_GB="${MIN_FREE_GB:-8}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    command -v git >/dev/null || fehler "git fehlt"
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
    [[ $HERMES_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "HERMES_TAG muss ein Release sein (vX.Y.Z): $HERMES_TAG"

    # Tag → Commit (annotierte Tags zeigen über ^{} auf den Commit)
    commit=$(git ls-remote "$HERMES_REPO" "refs/tags/$HERMES_TAG^{}" "refs/tags/$HERMES_TAG" \
             | sort -k2 | awk 'END{print $1}')
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || fehler "Tag $HERMES_TAG nicht gefunden in $HERMES_REPO"
    info "Hermes Agent $HERMES_TAG (Commit ${commit:0:10})"

    mkdir -p "$OUT" "$CACHE"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    image="kali-uconsole-hermes-arm64:$(sha256sum "$dir/Containerfile.hermes-agent" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.hermes-agent" "$dir" >/dev/null
    fi
    info "Führe den Hermes-Installer im arm64-Container aus (qemu, Downloads ~1 GB) – dauert"
    podman run --rm --platform linux/arm64 \
        -v "$dir/hermes-agent.sh:/hermes-agent.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e HERMES_REPO -e HERMES_TAG -e HERMES_COMMIT="$commit" -e PKG_REVISION \
        "$image" bash /hermes-agent.sh --im-container
    # .deb hier auf dem Laptop packen (xz nativ und mehrkernig statt emuliert – viel schneller)
    command -v dpkg-deb >/dev/null || fehler "dpkg-deb fehlt"
    [[ -f $OUT/pkgroot/DEBIAN/control ]] || fehler "Paketbaum fehlt ($OUT/pkgroot)"
    deb_version=$(sed -n 's/^Version: //p' "$OUT/pkgroot/DEBIAN/control")
    rm -f "$OUT"/hermes-agent_*.deb
    deb="$OUT/hermes-agent_${deb_version}_arm64.deb"
    info "Packe $(basename "$deb") (entpackt $(du -sh "$OUT/pkgroot" | cut -f1))"
    dpkg-deb --root-owner-group -Zxz --build "$OUT/pkgroot" "$deb" >/dev/null
    rm -rf "$OUT/pkgroot"
    chown -R "$(stat -c %u:%g "$BUILD_DIR")" "$OUT" 2>/dev/null || true
    info "Fertig: $deb ($(du -h "$deb" | cut -f1))"
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container (als root, frisches Dateisystem bei jedem Lauf).
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"
[[ -n ${HERMES_COMMIT:-} ]] || fehler "HERMES_COMMIT fehlt"

export HOME=/var/lib/hermes
export HERMES_HOME=$HOME/.hermes
INSTALL_DIR=$HERMES_HOME/hermes-agent
mkdir -p "$HOME"

# Installer aus genau diesem Tag (nicht von main), unverändert
SRC=/cache/installer-src
rm -rf "$SRC"
git clone -q --depth 1 --branch "$HERMES_TAG" "$HERMES_REPO" "$SRC"
[[ $(git -C "$SRC" rev-parse HEAD) == "$HERMES_COMMIT" ]] || fehler "Tag $HERMES_TAG zeigt nicht auf $HERMES_COMMIT"
[[ -f $SRC/scripts/install.sh ]] || fehler "scripts/install.sh fehlt im Tag $HERMES_TAG"

info "Installer läuft (Tag $HERMES_TAG) …"
log=/out/hermes-install.log
if ! bash "$SRC/scripts/install.sh" \
        --branch main --commit "$HERMES_COMMIT" \
        --dir "$INSTALL_DIR" --hermes-home "$HERMES_HOME" \
        --non-interactive --skip-browser --skip-computer-use --no-gateway-service \
        >"$log" 2>&1; then
    tail -40 "$log" >&2
    fehler "Hermes-Installer fehlgeschlagen – ganzes Protokoll: $BUILD_DIR/out/hermes-agent/hermes-install.log"
fi
tail -5 "$log"

# --- Ergebnis prüfen ---------------------------------------------------------------------------
STARTER=$HOME/.local/bin/hermes
[[ -x $STARTER ]] || fehler "Starter $STARTER fehlt (Installer hat ihn woanders abgelegt?)"
[[ $(git -C "$INSTALL_DIR" rev-parse HEAD) == "$HERMES_COMMIT" ]] || fehler "Checkout steht nicht auf $HERMES_TAG"
[[ -d $HERMES_HOME/tools ]] || fehler "$HERMES_HOME/tools fehlt"
ls -d "$HERMES_HOME"/tools/python-* >/dev/null 2>&1 || fehler "kein Python im Werkzeugordner"
if ls -d "$HERMES_HOME"/tools/*-x64 >/dev/null 2>&1; then
    fehler "x64-Werkzeuge im arm64-Build: $(ls -d "$HERMES_HOME"/tools/*-x64 | xargs -n1 basename | xargs)"
fi
ver_text=$("$STARTER" --version 2>&1 | head -3) || fehler "hermes --version schlägt fehl: $ver_text"
info "  $ver_text"
# Kein Pfad aus dem Build-Container darf im Starter/in den Python-Umgebungen stecken
fremd=$(find "$HOME/.local/bin" "$HERMES_HOME" -maxdepth 6 \( -name hermes -o -name 'pyvenv.cfg' -o -name '*.pth' \) \
        -type f -exec grep -lI -e '/cache/installer-src' {} + 2>/dev/null | head -3 || true)
[[ -z $fremd ]] || fehler "Pfad des Build-Containers steckt im Ergebnis: $fremd"

# --- Paketbaum ---------------------------------------------------------------------------------
VER=${HERMES_TAG#v}
DEB_VERSION="${VER}-${PKG_REVISION}"
P=/out/pkgroot
rm -rf "$P"
mkdir -p "$P/var/lib/hermes/.hermes" "$P/var/lib/hermes/.local/bin"
# Programm + Werkzeuge ja; Einstellungen, Daten und Zwischenspeicher nein
tar -C "$HERMES_HOME" \
    --exclude='./.env' --exclude='./config.yaml' --exclude='./auth.json' \
    --exclude='./sessions' --exclude='./memories' --exclude='./logs' --exclude='./cache' \
    --exclude='./telemetry' --exclude='./pairing' --exclude='./cron' --exclude='./hooks' \
    --exclude='./audio_cache' --exclude='./image_cache' --exclude='./state*.db*' \
    --exclude='__pycache__' \
    -cf - . | tar -C "$P/var/lib/hermes/.hermes" -xf -
cp -a "$STARTER" "$P/var/lib/hermes/.local/bin/hermes"
mkdir -p "$P/usr/share/doc/hermes-agent"
cp "$INSTALL_DIR/LICENSE" "$P/usr/share/doc/hermes-agent/copyright"
cat > "$P/usr/share/doc/hermes-agent/README.uconsole" <<TXT
Hermes Agent $HERMES_TAG (Commit $HERMES_COMMIT) von Nous Research, MIT-Lizenz.
Unverändert mit dem offiziellen Installer des Tags in einem Kali-arm64-Container installiert
(ohne Browser, ohne Computer-Use, ohne Gateway-Dienst) und als Paket übernommen.
Benutzer: hermes, Heimatverzeichnis /var/lib/hermes. Auf der uConsole startet ihn
uconsole-hermes (eigener Benutzer, Root nur über hermes-root mit Freigabe).
TXT

mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<CTL
Package: hermes-agent
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: utils
Priority: optional
Homepage: $HERMES_REPO
Depends: git, ca-certificates, passwd
Description: Hermes Agent – selbstlernender KI-Agent fürs Terminal (Nous Research)
 Hermes Agent arbeitet mit einem Sprachmodell (z. B. über OpenRouter, Nous
 Portal oder jeden OpenAI-kompatiblen Anbieter), führt Befehle im Terminal aus,
 legt sich Fähigkeiten (Skills) an und merkt sich Wissen über Sitzungen hinweg.
 .
 Version $VER, unverändert mit dem offiziellen Installer gebaut, läuft als
 eigener Systembenutzer hermes (/var/lib/hermes). Bedienung auf der uConsole
 über uconsole-hermes.
CTL
cat > "$P/DEBIAN/preinst" <<'SH'
#!/bin/sh
set -e
# Systembenutzer hermes – ohne sudo, ohne Hardware-Gruppen, Heimat /var/lib/hermes
if ! getent passwd hermes >/dev/null; then
    useradd --system --home-dir /var/lib/hermes --no-create-home \
        --shell /bin/bash --user-group --comment "Hermes Agent" hermes
fi
# Python legt beim Ausführen __pycache__ an. Die kennt dpkg nicht, darum blieben beim Update die
# alten Ordner mit Warnungen liegen („Das Verzeichnis ist nicht leer“). Vorher wegräumen.
if [ "$1" = upgrade ]; then
    for d in installs tools hermes-agent; do
        [ -d "/var/lib/hermes/.hermes/$d" ] || continue
        find "/var/lib/hermes/.hermes/$d" -depth \
            \( -path '*/__pycache__/*' -o -name __pycache__ \) -delete 2>/dev/null || true
    done
    [ ! -d /var/lib/hermes/.hermes/installs ] \
        || find /var/lib/hermes/.hermes/installs -mindepth 1 -depth -type d -empty -delete 2>/dev/null || true
fi
exit 0
SH
cat > "$P/DEBIAN/postinst" <<'SH'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    # Der Agent darf seinen eigenen Ordner beschreiben (Nachinstallationen per „hermes pm“),
    # aber nichts außerhalb davon.
    chown -R hermes:hermes /var/lib/hermes
    chmod 0750 /var/lib/hermes
fi
exit 0
SH
cat > "$P/DEBIAN/postrm" <<'SH'
#!/bin/sh
set -e
if [ "$1" = purge ]; then
    # Einstellungen, Sitzungen und Erinnerungen des Agenten und den Benutzer entfernen
    rm -rf /var/lib/hermes
    if getent passwd hermes >/dev/null; then userdel hermes 2>/dev/null || true; fi
    if getent group hermes >/dev/null; then groupdel hermes 2>/dev/null || true; fi
fi
exit 0
SH
chmod 755 "$P/DEBIAN/preinst" "$P/DEBIAN/postinst" "$P/DEBIAN/postrm"
chmod -R go-w "$P"

info "Paketbaum fertig ($DEB_VERSION) – gepackt wird auf dem Laptop"
