#!/usr/bin/env bash
# pygpsclient.sh – baut PyGPSClient (GNSS-Anzeige) als .deb für unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# PyGPSClient (https://github.com/semuconsulting/PyGPSClient, BSD-3-Clause) ist ein
# Python/Tk-Programm. Debian/Kali haben es nicht, ebenso wenig seine GNSS-Bibliotheken
# (pyubx2, pynmeagps … – alle von semuconsulting, BSD-3-Clause). Wir übernehmen feste
# Stände (Git-Tags) UNVERÄNDERT und legen die reinen Python-Quellen nach /usr/lib/pygpsclient
# – ohne pip und ohne venv, damit das Paket nicht an eine Python-Version gebunden ist.
# Alles andere (Tk, Pillow, pyserial, requests, certifi) kommt aus Kali.
#
# Kein Container nötig (nichts wird kompiliert): braucht git, dpkg-deb.
# Ergebnis: $BUILD_DIR/out/pygpsclient/pygpsclient_<version>_all.deb  (repo.sh dev nimmt es mit)
#
# Aufruf:  ./build/pygpsclient.sh

set -euo pipefail

PYGPSCLIENT_REPO="${PYGPSCLIENT_REPO:-https://github.com/semuconsulting/PyGPSClient}"
PYGPSCLIENT_TAG="${PYGPSCLIENT_TAG:-v1.8.1}"
GITHUB="${PYGPSCLIENT_REPO%/*}"
# Bibliotheken: jeweils der neueste Versions-Tag, wie es auch pip machen würde
BIBLIOTHEKEN="pynmeagps pyrtcm pyqgc pysbf2 pyspartn pyubx2 pyubxutils pyunigps pygnssutils"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/pygpsclient"
CACHE="$BUILD_DIR/cache/pygpsclient"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in git dpkg-deb python3; do command -v $b >/dev/null || fehler "$b fehlt"; done
# In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
[ -n "${GITHUB_ACTIONS:-}" ] || mountpoint -q "$BUILD_DIR" \
    || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
mkdir -p "$OUT" "$CACHE"

P=$(mktemp -d); trap 'rm -rf "$P"' EXIT
LIB=$P/usr/lib/pygpsclient
DOC=$P/usr/share/doc/pygpsclient
mkdir -p "$LIB" "$DOC"
STAENDE=""

for name in $BIBLIOTHEKEN PyGPSClient; do
    if [[ $name == PyGPSClient ]]; then tag=$PYGPSCLIENT_TAG
    else
        tag=$(git ls-remote --tags --refs "$GITHUB/$name" | sed 's#.*refs/tags/##' \
                | grep -E '^v[0-9]+(\.[0-9]+)+$' | sort -V | tail -1) || true
        [[ -n $tag ]] || fehler "$name: keine Version gefunden"
    fi
    modul=${name,,}                       # PyGPSClient → pygpsclient
    src=$CACHE/$name
    info "$name $tag"
    [[ -d $src/.git ]] || { rm -rf "$src"; git init -q "$src"; git -C "$src" remote add origin "$GITHUB/$name"; }
    git -C "$src" fetch -q --depth 1 origin "refs/tags/$tag:refs/tags/$tag"
    git -C "$src" -c advice.detachedHead=false checkout -q --force "refs/tags/$tag"
    git -C "$src" clean -qfdx
    [[ -f $src/src/$modul/__init__.py ]] || fehler "$name: src/$modul fehlt"
    cp -r "$src/src/$modul" "$LIB/"
    find "$LIB/$modul" -name __pycache__ -prune -exec rm -rf {} +
    cp "$src/LICENSE" "$DOC/LICENSE.$name"
    STAENDE+="  $name $tag ($(git -C "$src" rev-parse HEAD))"$'\n'
done

VER=$(sed -n 's/^__version__ = "\([0-9.]*\)".*/\1/p' "$LIB/pygpsclient/_version.py" | tr -d '[:space:]')
[[ -n $VER ]] || fehler "Version von PyGPSClient nicht gefunden"
[[ v$VER == "$PYGPSCLIENT_TAG" ]] || fehler "Gebaut würde $VER statt $PYGPSCLIENT_TAG"
DEB_VERSION="${VER}-${PKG_REVISION}"
info "  PyGPSClient $VER → $DEB_VERSION"

# Prüfen: alle Module lassen sich ohne Tk/Pillow übersetzen (Syntax passt zum Python hier)
python3 -m compileall -q -x 'resources' "$LIB" >/dev/null || fehler "Python-Quellen lassen sich nicht übersetzen"
find "$LIB" -name __pycache__ -prune -exec rm -rf {} +

install -D -m755 /dev/stdin "$P/usr/bin/pygpsclient" <<'SH'
#!/bin/sh
# PyGPSClient – Python-Quellen liegen unverändert in /usr/lib/pygpsclient
export PYTHONPATH="/usr/lib/pygpsclient${PYTHONPATH:+:$PYTHONPATH}"
exec python3 -m pygpsclient "$@"
SH
install -D -m644 "$LIB/pygpsclient/resources/app-128.png" "$P/usr/share/icons/hicolor/128x128/apps/pygpsclient.png"

cat > "$DOC/copyright" <<TXT
PyGPSClient und die GNSS-Bibliotheken von semuconsulting (BSD-3-Clause),
Lizenztexte: LICENSE.<Name> in diesem Ordner.
TXT
cat > "$DOC/README.uconsole" <<TXT
Unverändert übernommen aus $GITHUB (Git-Tags):
$STAENDE
Nur die Python-Quellen (src/<modul>) liegen in /usr/lib/pygpsclient; /usr/bin/pygpsclient
setzt PYTHONPATH und startet „python3 -m pygpsclient“. Auf der uConsole startet
uconsole-pygpsclient das Programm mit den GPS-Daten von gpsd.
TXT

mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<CTL
Package: pygpsclient
Version: $DEB_VERSION
Architecture: all
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Homepage: $GITHUB/PyGPSClient
Depends: python3 (>= 3.10), python3-tk, python3-pil, python3-pil.imagetk, python3-serial, python3-requests, python3-certifi
Suggests: python3-cryptography
Description: PyGPSClient – grafische Anzeige für GNSS-Empfänger
 Zeigt Satelliten (Himmelsansicht, Signalstärken), Position, Karte, Spur und
 die Rohdaten (NMEA, UBX, RTCM …) eines GNSS-Empfängers. Mit NTRIP-Client.
 .
 Unverändert übernommen (PyGPSClient $VER und die semuconsulting-Bibliotheken
 pyubx2, pynmeagps, pyrtcm, pygnssutils …), ohne pip in /usr/lib/pygpsclient.
CTL
cat > "$P/DEBIAN/postinst" <<'SH'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    python3 -m compileall -q /usr/lib/pygpsclient >/dev/null 2>&1 || true
fi
exit 0
SH
cat > "$P/DEBIAN/prerm" <<'SH'
#!/bin/sh
set -e
find /usr/lib/pygpsclient -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
exit 0
SH
chmod 755 "$P/DEBIAN/postinst" "$P/DEBIAN/prerm"
chmod -R u=rwX,go=rX "$P"
rm -f "$OUT"/pygpsclient_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "$OUT/pygpsclient_${DEB_VERSION}_all.deb" >/dev/null
info "Fertig: $OUT/pygpsclient_${DEB_VERSION}_all.deb ($(du -h "$OUT/pygpsclient_${DEB_VERSION}_all.deb" | cut -f1))"
