#!/usr/bin/env bash
# tar1090.sh – baut die Flugzeugkarte tar1090 (Webseite) als .deb für unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# tar1090 (https://github.com/wiedehopf/tar1090, GPL-2.0-or-later) ist eine Webseite
# (HTML/JavaScript) für readsb. Debian hat sie nicht; wir übernehmen einen festen Stand
# UNVERÄNDERT und machen nur, was ihr install.sh auch macht: Versionsangabe eintragen und
# „Cachebust“ (Dateinamen mit Prüfsumme, damit Browser nach Updates nichts Altes zeigen).
# Die Flugzeug-Datenbank (tar1090-db, ohne Lizenzangabe) liefern wir NICHT mit – sie wird
# auf der uConsole beim Start der Karte geladen (uconsole-adsb), so wie es tar1090 selbst tut.
#
# Kein Container nötig (nichts wird kompiliert): braucht git, md5sum, dpkg-deb.
# Ergebnis: $BUILD_DIR/out/tar1090/tar1090_<version>_all.deb  (repo.sh dev nimmt es mit)
#
# Aufruf:  ./build/tar1090.sh            bzw.  TAR1090_COMMIT=<hash> ./build/tar1090.sh

set -euo pipefail

TAR1090_REPO="${TAR1090_REPO:-https://github.com/wiedehopf/tar1090}"
TAR1090_COMMIT="${TAR1090_COMMIT:-dee77cdc37cb9493bdb928319255ddf4f426d245}"   # 21.11.2026
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/tar1090"
CACHE="$BUILD_DIR/cache/tar1090"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in git md5sum dpkg-deb; do command -v $b >/dev/null || fehler "$b fehlt"; done
# In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
[ -n "${GITHUB_ACTIONS:-}" ] || mountpoint -q "$BUILD_DIR" \
    || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
mkdir -p "$OUT" "$CACHE"

SRC=$CACHE/src
info "tar1090-Quellen: $TAR1090_COMMIT"
[[ -d $SRC/.git ]] || { rm -rf "$SRC"; git init -q "$SRC"; git -C "$SRC" remote add origin "$TAR1090_REPO"; }
git -C "$SRC" fetch -q --depth 1 origin "$TAR1090_COMMIT"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force FETCH_HEAD
git -C "$SRC" clean -qfdx
VER=$(tr -d '[:space:]' < "$SRC/version")
KURZ=$(git -C "$SRC" rev-parse --short=7 HEAD)
STAND=$(git -C "$SRC" show -s --format=%cd --date=format:%Y%m%d HEAD)
DEB_VERSION="${VER}+git${STAND}.${KURZ}-${PKG_REVISION}"
info "  Version $VER ($KURZ) → $DEB_VERSION"

P=$(mktemp -d); trap 'rm -rf "$P"' EXIT
H=$P/usr/share/tar1090/html
mkdir -p "$H"
cp -r -T "$SRC/html" "$H"
# wie install.sh: Version in die Seite, Datenbank-Ordner, Cachebust
echo "{ \"tar1090Version\": \"$VER\", \"databaseVersion\": \"uconsole\" }" > "$H/version.json"
sed -i -e "s/let databaseFolder = .*;/let databaseFolder = \"db\";/" "$H/index.html"
grep -q 'let databaseFolder = "db";' "$H/index.html" || fehler "databaseFolder in index.html nicht gefunden"
sed -i -e 's/id="webinterface_version">/\0'"(${VER})/" "$H/index.html"
( cd "$H" && bash "$SRC/cachebust.sh" "$SRC/cachebust.list" "$H" ) || fehler "cachebust fehlgeschlagen"

doc=$P/usr/share/doc/tar1090; mkdir -p "$doc"
cp "$SRC/LICENSE" "$doc/copyright"
cat > "$doc/README.uconsole" <<TXT
tar1090 $VER, unverändert aus $TAR1090_REPO (Commit $(git -C "$SRC" rev-parse HEAD), $STAND)
Wie install.sh: Version eingetragen, Cachebust. Datenbankordner „db“ – die Flugzeug-Datenbank
(tar1090-db) lädt uconsole-adsb auf dem Gerät nach. Ausgeliefert von uconsole-adsb
(http://127.0.0.1:8504/, Daten von readsb unter /data/).
TXT
mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<CTL
Package: tar1090
Version: $DEB_VERSION
Architecture: all
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Homepage: $TAR1090_REPO
Description: tar1090 – Webkarte für ADS-B-Flugzeugdaten von readsb
 Webseite (HTML/JavaScript) zur Anzeige der Flugzeuge, die readsb empfängt.
 Unverändert übernommen (Stand $STAND); die Flugzeug-Datenbank wird auf dem
 Gerät nachgeladen. Wird von uconsole-adsb ausgeliefert.
CTL
chmod -R u=rwX,go=rX "$P"
rm -f "$OUT"/tar1090_*.deb
dpkg-deb --root-owner-group -Zxz --build "$P" "$OUT/tar1090_${DEB_VERSION}_all.deb" >/dev/null
info "Fertig: $OUT/tar1090_${DEB_VERSION}_all.deb ($(du -h "$OUT/tar1090_${DEB_VERSION}_all.deb" | cut -f1))"
