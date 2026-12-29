#!/usr/bin/env bash
# reticulum.sh – baut Reticulum samt LXMF und NomadNet als .deb für unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Reticulum (Netz), LXMF (Nachrichten) und NomadNet (Programm im Terminal) von Mark Qvist sind
# reines Python. Debian/Kali haben sie nicht. Wir übernehmen feste Stände (Git-Tags) UNVERÄNDERT
# nach /usr/lib/reticulum, ohne pip und ohne venv. Alles andere kommt aus Kali.
#
# Lizenzen: Reticulum und LXMF stehen unter der „Reticulum License“ (MIT mit zwei Zusätzen: kein
# Einsatz in Systemen, die absichtlich Menschen schaden, und nicht zum Erstellen von
# KI-Trainingsdaten). Weitergabe ist erlaubt, der Lizenztext muss dabei sein – er liegt im Paket
# als „copyright“. Es ist keine freie Lizenz im Sinne von Debian. NomadNet: GPL-3.0.
#
# Kein Container nötig. Ergebnis: $BUILD_DIR/out/reticulum/reticulum_<version>_all.deb
#
# Aufruf:  ./build/reticulum.sh

set -euo pipefail

RETICULUM_REPO="${RETICULUM_REPO:-https://github.com/markqvist/Reticulum}"
RETICULUM_TAG="${RETICULUM_TAG:-1.6.2}"
GITHUB="${RETICULUM_REPO%/*}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/reticulum"
CACHE="$BUILD_DIR/cache/reticulum"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in git dpkg-deb python3; do command -v $b >/dev/null || fehler "$b fehlt"; done
# In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
[ -n "${GITHUB_ACTIONS:-}" ] || mountpoint -q "$BUILD_DIR" \
    || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
mkdir -p "$OUT" "$CACHE"

P=$(mktemp -d); trap 'rm -rf "${P:?}"' EXIT
LIB=$P/usr/lib/reticulum
DOC=$P/usr/share/doc/reticulum
mkdir -p "$LIB" "$DOC" "$P/usr/bin" "$P/DEBIAN"
STAENDE=""

hole() {   # Repo Tag Python-Ordner – LXMF und NomadNet: neuester Versions-Tag
    local name=$1 tag=$2 modul=$3 src=$CACHE/$1
    if [[ -z $tag ]]; then
        tag=$(git ls-remote --tags --refs "$GITHUB/$name" | sed 's#.*refs/tags/##' \
                | grep -E '^v?[0-9]+(\.[0-9]+)+$' | sort -V | tail -1) || true
        [[ -n $tag ]] || fehler "$name: keine Version gefunden"
    fi
    info "$name $tag"
    [[ -d $src/.git ]] || { git init -q "$src"; git -C "$src" remote add origin "$GITHUB/$name"; }
    git -C "$src" fetch -q --depth 1 origin "refs/tags/$tag:refs/tags/$tag"
    git -C "$src" -c advice.detachedHead=false checkout -q --force "refs/tags/$tag"
    git -C "$src" clean -qfdx
    [[ -f $src/$modul/__init__.py ]] || fehler "$name: $modul fehlt"
    cp -r "$src/$modul" "$LIB/"
    cp "$src/LICENSE" "$DOC/LICENSE.$name"
    STAENDE+="  $name $tag ($(git -C "$src" rev-parse HEAD))"$'\n'
}
hole Reticulum "$RETICULUM_TAG" RNS
hole LXMF      ""               LXMF
hole NomadNet  ""               nomadnet

# Ändert der Autor die Lizenz erneut, soll das nicht unbemerkt in die Paketquelle kommen
for n in Reticulum LXMF; do
    grep -q 'publish, distribute' "$DOC/LICENSE.$n" \
        && [[ $(grep -c '^- The' "$DOC/LICENSE.$n") == 3 ]] || fehler "Lizenz von $n hat sich geändert – erst lesen"
done

VER=$(sed -n 's/^__version__ = "\([0-9.]*\)".*/\1/p' "$LIB/RNS/_version.py")
[[ $VER == "${RETICULUM_TAG#v}" ]] || fehler "Gebaut würde $VER statt $RETICULUM_TAG"
DEB_VERSION="${VER}-${PKG_REVISION}"

export PYTHONPYCACHEPREFIX="$P/pyc"
python3 -m compileall -q "$LIB" >/dev/null || fehler "Python-Quellen lassen sich nicht übersetzen"
rm -rf "${P:?}/pyc"

befehl() {   # Name Modul
    cat > "$P/usr/bin/$1" <<SH
#!/usr/bin/python3
# $1 – Python-Quellen liegen unverändert in /usr/lib/reticulum
import sys
sys.path.insert(0, "/usr/lib/reticulum")
from $2 import main
sys.exit(main())
SH
    chmod 755 "$P/usr/bin/$1"
}
for b in rnsd rnstatus rnprobe rnpath rnid rncp rnx rnodeconf; do befehl $b "RNS.Utilities.$b"; done
befehl lxmd     LXMF.Utilities.lxmd
befehl nomadnet nomadnet.nomadnet

{ echo "Reticulum und LXMF: Copyright (c) Mark Qvist, Reticulum License (Text unten)."
  echo "NomadNet: Copyright (c) Mark Qvist, GPL-3.0 (LICENSE.NomadNet)."
  echo; cat "$DOC/LICENSE.Reticulum"; } > "$DOC/copyright"
cat > "$DOC/README.uconsole" <<TXT
Unverändert übernommen aus $GITHUB (Git-Tags):
$STAENDE
Dienst und Starter für die uConsole liefert uconsole-reticulum.
TXT
cat > "$P/DEBIAN/control" <<CTL
Package: reticulum
Version: $DEB_VERSION
Architecture: all
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: net
Priority: optional
Homepage: https://reticulum.network
Depends: python3 (>= 3.10), python3-cryptography, python3-serial, python3-urwid (>= 3.0.5), python3-qrcode
Description: Reticulum – verschlüsseltes Netz über LoRa und andere Wege
 Reticulum $VER mit LXMF (Nachrichten) und NomadNet (Programm im Terminal),
 unverändert übernommen, ohne pip in /usr/lib/reticulum.
 .
 Reticulum und LXMF: Reticulum License (Weitergabe erlaubt, mit zwei
 Nutzungsbeschränkungen, siehe copyright). NomadNet: GPL-3.0.
CTL
cat > "$P/DEBIAN/postinst" <<'SH'
#!/bin/sh
set -e
[ "$1" = configure ] && { python3 -m compileall -q /usr/lib/reticulum >/dev/null 2>&1 || true; }
exit 0
SH
cat > "$P/DEBIAN/prerm" <<'SH'
#!/bin/sh
set -e
find /usr/lib/reticulum -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
exit 0
SH
chmod 755 "$P/DEBIAN/postinst" "$P/DEBIAN/prerm"
chmod -R u=rwX,go=rX "$P"
rm -f "${OUT:?}"/reticulum_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "$OUT/reticulum_${DEB_VERSION}_all.deb" >/dev/null
info "Fertig: $OUT/reticulum_${DEB_VERSION}_all.deb ($(du -h "$OUT/reticulum_${DEB_VERSION}_all.deb" | cut -f1))"
