#!/usr/bin/env bash
# packages.sh – holt den neuesten Stand (git pull) und baut alle eigenen Pakete
#               (packages/uconsole-* und die Kernel-Metapakete lts/7/experimental)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Läuft direkt auf dem Build-Rechner (nur dpkg-deb nötig, alle Pakete sind Architecture: all
# bzw. reine Metapakete). Ergebnis: $BUILD_DIR/out/packages/*.deb
# Version = Bauzeit, damit apt jeden neuen Build als Update erkennt.

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten,
# bis sie beschreibbar ist – sonst scheitert das erste mkdir mit „Keine Berechtigung“
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$BUILD_DIR/out/packages"
VERSION="${PAKET_VERSION:-$(date -u +%Y.%m.%d.%H%M)}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mHINWEIS:\033[0m %s\n' "$*" >&2; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

# Vor dem Bauen den neuesten Stand von GitHub holen (nur wenn lokal nichts geändert ist).
# Hat sich etwas geändert, startet das Skript mit dem neuen Stand neu.
# Abschalten: UCONSOLE_NO_PULL=1 ./build/packages.sh
if [[ -z ${UCONSOLE_NO_PULL:-} && -e $REPO_DIR/.git ]] && git -C "$REPO_DIR" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
    if [[ -n $(git -C "$REPO_DIR" status --porcelain --untracked-files=no) ]]; then
        warn "Lokale Änderungen im Repo – baue ohne git pull mit dem lokalen Stand."
    else
        vorher=$(git -C "$REPO_DIR" rev-parse HEAD)
        if git -C "$REPO_DIR" pull -q --ff-only; then
            if [[ $(git -C "$REPO_DIR" rev-parse HEAD) != "$vorher" ]]; then
                info "Neuer Stand von GitHub geholt ($(git -C "$REPO_DIR" log -1 --format=%h)) – starte neu"
                UCONSOLE_NO_PULL=1 exec "$REPO_DIR/build/packages.sh" "$@"
            fi
        else
            warn "git pull fehlgeschlagen (offline?) – baue mit dem lokalen Stand."
        fi
    fi
fi
info "Baue Stand $(git -C "$REPO_DIR" log -1 --format='%h %s' 2>/dev/null | cut -c1-70)"

command -v dpkg-deb >/dev/null || fehler "dpkg-deb fehlt"
mkdir -p "$OUT"
rm -f "$OUT"/*.deb
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# Paketbaum zusammenstellen und mit dpkg-deb bauen ($1 = Name, $2 = Quellbaum, $3 = DEBIAN-Ordner)
bauen() {
    local name=$1 baum=$2 debian=$3 ziel="$TMP/$1"
    rm -rf "$ziel"; mkdir -p "$ziel"
    [[ -n $baum ]] && cp -a "$baum"/. "$ziel"/
    cp -a "$debian" "$ziel/DEBIAN"
    sed -i "s/@VERSION@/$VERSION/g" "$ziel/DEBIAN/control"
    find "$ziel" -name '__pycache__' -prune -exec rm -rf {} +
    # Rechte vereinheitlichen (umask des Build-Rechners darf nicht durchschlagen):
    # Ordner und Programme 755, alles andere 644
    chmod -R u=rwX,go=rX "$ziel"
    dpkg-deb --root-owner-group -Zxz --build "$ziel" "$OUT/${name}_${VERSION}_all.deb" >/dev/null
    info "$name $VERSION"
}

# --- uconsole-base ---------------------------------------------------------------
# Öffentlicher Schlüssel der Paketquelle kommt beim Bauen aus gpg (nur der öffentliche!)
GPG_KEY="${GPG_KEY:-soocc-crypto@users.noreply.github.com}"
baum="$TMP/base-baum"
cp -a "$REPO_DIR/packages/uconsole-base/files" "$baum"
keyring="$baum/usr/share/keyrings/uconsole-archive-keyring.gpg"
mkdir -p "${keyring%/*}"
if gpg --list-keys "$GPG_KEY" >/dev/null 2>&1; then
    gpg --export "$GPG_KEY" > "$keyring"
else
    # GitHub Actions hat keinen GPG-Schlüssel: den öffentlichen aus der Paketquelle holen
    curl -fsSL -o "$keyring" https://soocc-crypto.github.io/kali-uconsole-cm5/uconsole-archive-keyring.gpg || true
fi
[[ -s $keyring ]] || fehler "Öffentlicher Schlüssel der Paketquelle fehlt – apt würde sie ablehnen"
bauen uconsole-base "$baum" "$REPO_DIR/packages/uconsole-base/DEBIAN"

# --- uconsole-ctl ------------------------------------------------------------------
baum="$TMP/ctl-baum"
install -D -m755 "$REPO_DIR/packages/uconsole-ctl/uconsole-ctl.py" "$baum/usr/bin/uconsole-ctl"
install -D -m644 "$REPO_DIR/packages/uconsole-ctl/pcb-board.png" "$baum/usr/share/uconsole-ctl/pcb-board.png"
install -D -m644 "$REPO_DIR/packages/uconsole-ctl/uconsole-ctl.desktop" "$baum/usr/share/applications/uconsole-ctl.desktop"
bauen uconsole-ctl "$baum" "$REPO_DIR/packages/uconsole-ctl/DEBIAN"

# --- alle übrigen uconsole-*-Pakete (Starter und Werkzeuge) ---------------------------
# Jeder Ordner packages/uconsole-<name>/ mit files/ und DEBIAN/ wird gebaut, ein neues Paket muss
# hier nicht eingetragen werden. Im Image sind nur base, ctl und tools, der Rest kommt per apt.
for ordner in "$REPO_DIR"/packages/uconsole-*/; do
    name=$(basename "$ordner")
    case $name in uconsole-base|uconsole-ctl) continue ;; esac   # oben, mit Sonderbehandlung
    [[ -d $ordner/files && -f $ordner/DEBIAN/control ]] || fehler "$name: files/ oder DEBIAN/control fehlt"
    bauen "$name" "$ordner/files" "$ordner/DEBIAN"
done

# --- Kernel-Metapakete: zeigen immer auf den neuesten gebauten Kernel ihres Zweigs ----
#   linux-image-uconsole-lts  (+ headers)  ← out/kernel/    Kanal stable
#   linux-image-uconsole-7    (+ headers)  ← out/kernel-7/  Kanal testing
#   linux-image-uconsole-experimental (+ headers)  ← out/kernel-experimental/  Kanal experimental
# Sie schließen sich gegenseitig aus (Conflicts): apt install des einen entfernt die anderen.
# Das alte Metapaket linux-image-uconsole (bis 02.12.2026) wird dabei ebenfalls entfernt.
metapakete() {   # $1 = Zweig (lts|7|experimental), $2 = Ausgabeordner des Kernel-Builds
    local zweig=$1 ordner=$2 z konflikt kdeb kpaket kversion art paket d
    kdeb=$(ls "$ordner"/linux-image-*-uconsole_*_arm64.deb 2>/dev/null | sort -V | tail -1 || true)
    if [[ -z $kdeb ]]; then
        info "Kein Kernel in $ordner – Metapakete für Zweig $zweig übersprungen"
        return 0
    fi
    kpaket=$(dpkg-deb -f "$kdeb" Package)
    kversion=$(dpkg-deb -f "$kdeb" Version)
    for art in image headers; do
        paket=${kpaket/linux-image-/linux-$art-}
        [[ $art == headers ]] && ! ls "$ordner"/"${paket}"_*.deb >/dev/null 2>&1 && continue
        konflikt="linux-$art-uconsole"
        for z in lts 7 experimental; do [[ $z == "$zweig" ]] || konflikt+=", linux-$art-uconsole-$z"; done
        d="$TMP/meta-$zweig-$art/DEBIAN"; mkdir -p "$d"
        cat > "$d/control" <<EOF2
Package: linux-$art-uconsole-$zweig
Version: $kversion
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: kernel
Priority: optional
Depends: $paket (= $kversion)
Conflicts: $konflikt
Description: uConsole-Kernel ($art, Zweig $zweig), immer die neueste Version
 Metapaket: zieht den aktuellen Kernel des Zweigs $zweig für den
 ClockworkPi uConsole (CM5) nach. lts = Kanal stable, 7 = Kanal testing,
 experimental = Kanal experimental.
EOF2
        chmod -R u=rwX,go=rX "$TMP/meta-$zweig-$art"
        dpkg-deb --root-owner-group --build "$TMP/meta-$zweig-$art" \
            "$OUT/linux-${art}-uconsole-${zweig}_${kversion}_arm64.deb" >/dev/null
        info "linux-$art-uconsole-$zweig $kversion → $paket"
    done
}
metapakete lts "$BUILD_DIR/out/kernel"
metapakete 7   "$BUILD_DIR/out/kernel-7"
metapakete experimental "$BUILD_DIR/out/kernel-experimental"

chown -R "$(stat -c %u:%g "$BUILD_DIR")" "$OUT" 2>/dev/null || true
ls -1 "$OUT"
