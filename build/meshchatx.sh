#!/usr/bin/env bash
# meshchatx.sh – packt MeshChatX (Nachrichten über Reticulum, Programm mit Fenster) als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# MeshChatX (https://github.com/Quad4-Software/MeshChatX, 0BSD und MIT) besteht aus zwei Teilen:
#   Fenster      ein kleines GTK-4-Programm (WebKit), unverändert aus dem festen Release
#   Hintergrund  Python-Programm samt Oberfläche, unverändert von PyPI (gleiche Version)
# Das arm64-Paket des Herstellers enthält nur das Fenster und ist als amd64 beschriftet, darum
# packen wir selbst. Python und Bibliotheken liegen im Paket unter /opt/meshchatx: Kalis Python
# wechselt öfter die Version, fertige Bibliotheken passen dann nicht mehr.
#
# Ohne LXST (Sprachanrufe): dessen Lizenz (CC BY-NC-ND) erlaubt nur nichtkommerzielle Weitergabe,
# und Anrufe gehen über unser LoRa (3 kbit/s) ohnehin nicht. Alles andere läuft ohne LXST.
# Einstellungen und Starter für die uConsole liefert uconsole-reticulum.
#
# Kein Container nötig. Ergebnis: $BUILD_DIR/out/meshchatx/meshchatx_<version>_arm64.deb
#
# Aufruf:  ./build/meshchatx.sh

set -euo pipefail

MESHCHATX_REPO="${MESHCHATX_REPO:-https://github.com/Quad4-Software/MeshChatX}"
MESHCHATX_TAG="${MESHCHATX_TAG:-v4.13.0}"
PYTHON_REIHE="${PYTHON_REIHE:-3.14}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/meshchatx"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in curl dpkg-deb python3 file; do command -v $b >/dev/null || fehler "$b fehlt"; done
# In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
[ -n "${GITHUB_ACTIONS:-}" ] || mountpoint -q "$BUILD_DIR" \
    || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
[[ $MESHCHATX_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "MESHCHATX_TAG muss ein Release sein (vX.Y.Z): $MESHCHATX_TAG"
VER=${MESHCHATX_TAG#v}
mkdir -p "$OUT"
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
P=$T/paket; ZIEL=$P/opt/meshchatx; DOC=$P/usr/share/doc/meshchatx
mkdir -p "$ZIEL" "$DOC" "$P/DEBIAN" "$P/usr/share/icons/hicolor/128x128/apps"

# uv lädt Python und Bibliotheken für arm64, auch auf einem anderen Rechner
if ! command -v uv >/dev/null; then
    python3 -m pip install -q --target "$T/uv" uv || fehler "uv ließ sich nicht holen"
    PATH="$T/uv/bin:$PATH"
fi

info "Fenster: MeshChatX $MESHCHATX_TAG"
curl -fsSL --retry 3 -o "$T/fenster.deb" "$MESHCHATX_REPO/releases/download/$MESHCHATX_TAG/meshchatx-desktop-arm64.deb" \
    || fehler "Paket nicht gefunden (Release $MESHCHATX_TAG)"
fver=$(dpkg-deb -f "$T/fenster.deb" Version)
[[ ${fver%-*} == "$VER" ]] || fehler "Fenster ist $fver, erwartet $VER"
dpkg-deb -x "$T/fenster.deb" "$T/fenster"
install -m755 "$T/fenster/usr/local/bin/meshchatx-desktop" "$ZIEL/meshchatx-desktop"
file -b "$ZIEL/meshchatx-desktop" | grep -q 'ELF 64-bit.*aarch64' || fehler "Fenster ist kein arm64-Programm"
install -m644 "$T/fenster/usr/share/icons/hicolor/128x128/apps/meshchatx.png" "$P/usr/share/icons/hicolor/128x128/apps/"

info "Python $PYTHON_REIHE und Bibliotheken (arm64)"
UV_PYTHON_INSTALL_DIR="$T/python" uv python install -q --no-bin "cpython-$PYTHON_REIHE-linux-aarch64-gnu"
quelle=$(find "$T/python" -mindepth 1 -maxdepth 1 -type d -name "cpython-$PYTHON_REIHE.*" | head -1)
[[ -x $quelle/bin/python$PYTHON_REIHE ]] || fehler "Python nicht gefunden"
cp -a "$quelle/." "$ZIEL/"
SP=$ZIEL/lib/python$PYTHON_REIHE/site-packages
echo "lxst ; sys_platform == 'nie'" > "$T/ohne.txt"
uv pip install -q --target "$SP" --python-platform aarch64-unknown-linux-gnu --python-version "$PYTHON_REIHE" \
    --only-binary :all: --overrides "$T/ohne.txt" "reticulum-meshchatx==$VER" numpy   # numpy käme sonst nur über LXST
for n in lxst LXST pycodec2; do [[ ! -e $SP/$n ]] || fehler "$n ist trotzdem dabei"; done
fremd=$(find "$SP" -name '*.so*' -type f -exec file {} + | grep ELF | grep -v aarch64 || true)
[[ -z $fremd ]] || fehler "Bibliothek nicht für arm64: $fremd"

# Nicht gebraucht: Tests, Tk, Entwicklungsdateien, pip
rm -rf "$ZIEL"/include "$ZIEL"/share "$ZIEL"/lib/pkgconfig "$ZIEL"/lib/tcl* "$ZIEL"/lib/tk* "$ZIEL"/lib/itcl* \
       "$ZIEL"/lib/thread* "$ZIEL"/lib/libtcl* "$ZIEL"/lib/libtk* "$ZIEL"/lib/python*/{test,idlelib,tkinter,turtledemo,ensurepip} \
       "$ZIEL"/lib/python*/config-* "$SP"/pip "$SP"/pip-*.dist-info "$SP"/bin
find "$ZIEL/bin" -mindepth 1 ! -name "python*" -delete
rm -f "$ZIEL"/bin/python*-config
find "$ZIEL" -name __pycache__ -prune -exec rm -rf {} +

# Ist alles da? Geht nur auf einem arm64-Rechner (GitHub Actions)
if [[ $(uname -m) == aarch64 ]]; then
    "$ZIEL/bin/python3" -B -c 'import meshchatx.meshchat, meshchatx.src.backend.config_manager' \
        || fehler "MeshChatX startet mit diesen Bibliotheken nicht"
fi

# Lizenzen: Der Text von Reticulum und LXMF muss beiliegen, die PyPI-Pakete enthalten ihn nicht.
# Prüfung wie in build/reticulum.sh
for paar in rns:Reticulum lxmf:LXMF; do
    d=$(find "$SP" -maxdepth 1 -name "${paar%%:*}-*.dist-info" | head -1)
    v=$(sed -n 's/^Version: //p' "$d/METADATA" | head -1); l=$DOC/LICENSE.${paar#*:}
    curl -fsSL --retry 3 -o "$l" "https://raw.githubusercontent.com/markqvist/${paar#*:}/$v/LICENSE" \
        || fehler "Lizenztext von ${paar#*:} $v nicht gefunden"
    grep -q 'publish, distribute' "$l" && [[ $(grep -c '^- The' "$l") == 3 ]] \
        || fehler "Lizenz von ${paar#*:} hat sich geändert – erst lesen"
done
curl -fsSL --retry 3 -o "$T/LICENSE" "${MESHCHATX_REPO/github.com/raw.githubusercontent.com}/$MESHCHATX_TAG/LICENSE" \
    || fehler "Lizenztext nicht gefunden"
grep -q 'BSD Zero Clause' "$T/LICENSE" && grep -q 'Liam Cottle' "$T/LICENSE" || fehler "Lizenz hat sich geändert – erst lesen"
{ echo "MeshChatX: 0BSD (Quad4) und MIT (Liam Cottle), Text unten."
  echo "Reticulum (rns) und LXMF: Reticulum License (LICENSE.Reticulum, LICENSE.LXMF). Python: PSF License."
  echo "Lizenzen aller Bibliotheken: /opt/meshchatx/lib/python$PYTHON_REIHE/site-packages/*.dist-info"
  echo; cat "$T/LICENSE"; } > "$DOC/copyright"

DEB_VERSION="${VER}-${PKG_REVISION}"
cat > "$P/DEBIAN/control" <<CTL
Package: meshchatx
Version: $DEB_VERSION
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: net
Priority: optional
Homepage: $MESHCHATX_REPO
Installed-Size: $(du -sk "$P/opt" | cut -f1)
Depends: libc6 (>= 2.34), libgtk-4-1, libwebkitgtk-6.0-4, libsoup-3.0-0, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good
Recommends: fonts-noto-color-emoji
Description: MeshChatX – Nachrichten über Reticulum, mit Fenster
 MeshChatX $VER, unverändert übernommen, mit eigenem Python unter
 /opt/meshchatx. Ohne Sprachanrufe (LXST). Dienst, Einstellungen und Starter
 für die uConsole liefert uconsole-reticulum.
CTL
cat > "$P/DEBIAN/postinst" <<SH
#!/bin/sh
set -e
[ "\$1" = configure ] && { /opt/meshchatx/bin/python3 -m compileall -q /opt/meshchatx/lib >/dev/null 2>&1 || true; }
exit 0
SH
cat > "$P/DEBIAN/prerm" <<'SH'
#!/bin/sh
set -e
find /opt/meshchatx -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
exit 0
SH
chmod 755 "$P/DEBIAN/postinst" "$P/DEBIAN/prerm"
chmod -R u=rwX,go=rX "$P"
rm -f "${OUT:?}"/meshchatx_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "$OUT/meshchatx_${DEB_VERSION}_arm64.deb" >/dev/null
info "Fertig: $OUT/meshchatx_${DEB_VERSION}_arm64.deb ($(du -h "$OUT/meshchatx_${DEB_VERSION}_arm64.deb" | cut -f1))"
