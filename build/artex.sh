#!/usr/bin/env bash
# artex.sh – baut ARTEX (RuoJi6/artex) als .deb für unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# ARTEX (https://github.com/RuoJi6/artex, AGPL-3.0) ist ein KI-gesteuertes autonomes
# Pentest-System mit Weboberfläche. Es gibt kein Debian-/Kali-Paket; gebaut wird aus den
# Quellen eines festen Release-Tags ($ARTEX_TAG) mit dem mitgelieferten build.sh:
# Next.js-Frontend statisch bauen, per go:embed einbetten, Go nach linux/arm64
# cross-kompilieren (CGO_ENABLED=0 → eine selbstständige Binary, kein qemu nötig).
#
# Das Paket legt alles nach /opt/artex ab und bringt einen systemd-Dienst mit, der NICHT beim
# Booten startet – gestartet wird über den Menü-Eintrag aus uconsole-artex (Starter-Wrapper),
# genau wie bei OpenWebRX. Zur Laufzeit braucht ARTEX PostgreSQL (uconsole-artex hängt davon ab
# und richtet beim Einspielen Rolle + DB „artex“ ein) und einen LLM-Schlüssel (in der
# Weboberfläche einzutragen). Die DB-Tabellen legt ARTEX beim Start selbst an (schema.sql).
#
#   /opt/artex/artex                 selbstständige Binary (Frontend eingebettet)
#   /opt/artex/start.sh              Daemon-Starter von ARTEX (hier nicht benutzt, nur mitgeliefert)
#   /opt/artex/skills/               mitgelieferte Skills (Standard-skill_dir)
#   /opt/artex/config.example.json   Beispielkonfiguration
#   /etc/artex/config.json           aktive Konfiguration (schreibt uconsole-artex/postinst)
#   /lib/systemd/system/artex.service Dienst (aus, läuft nur über den Starter)
#
# Das Paket ist groß (eingebettetes Frontend) → repo.sh legt es ggf. in die große Paketquelle.
# Updates: neuer Tag hier → bauen → Freigabe.
#
# Aufruf:
#   ./build/artex.sh
#   ARTEX_TAG=v0.3.44 ./build/artex.sh     anderer Stand

set -euo pipefail

ARTEX_REPO="${ARTEX_REPO:-https://github.com/RuoJi6/artex}"
ARTEX_TAG="${ARTEX_TAG:-v0.3.44}"                     # 27.12.2026
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/artex"
CACHE="$BUILD_DIR/cache/artex"
MIN_FREE_GB="${MIN_FREE_GB:-6}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    command -v git >/dev/null || fehler "git fehlt"
    command -v dpkg-deb >/dev/null || fehler "dpkg-deb fehlt"
    # In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
    [[ -n ${GITHUB_ACTIONS:-} ]] || mountpoint -q "$BUILD_DIR" \
        || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    frei=$(df -BG --output=avail "$BUILD_DIR" | tail -1 | tr -dc 0-9)
    (( frei >= MIN_FREE_GB )) || fehler "Zu wenig Platz auf $BUILD_DIR: ${frei} GB frei, ${MIN_FREE_GB} GB nötig"
    [[ $ARTEX_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "ARTEX_TAG muss ein Release sein (vX.Y.Z): $ARTEX_TAG"

    # Tag → Commit (annotierte Tags zeigen über ^{} auf den Commit)
    commit=$(git ls-remote "$ARTEX_REPO" "refs/tags/$ARTEX_TAG^{}" "refs/tags/$ARTEX_TAG" \
             | sort -k2 | awk 'END{print $1}')
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || fehler "Tag $ARTEX_TAG nicht gefunden in $ARTEX_REPO"
    info "ARTEX $ARTEX_TAG (Commit ${commit:0:10})"

    mkdir -p "$OUT" "$CACHE"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # Cross-Compile → der Container läuft auf der nativen Runner-Architektur (kein --platform).
    image="kali-uconsole-artex:$(sha256sum "$dir/Containerfile.artex" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue Go+Node-Baucontainer (einmalig)"
        podman build -q -t "$image" -f "$dir/Containerfile.artex" "$dir" >/dev/null
    fi
    info "Baue ARTEX im Container (Frontend + Go-Cross-Compile nach arm64) – dauert"
    podman run --rm \
        -v "$dir/artex.sh:/artex.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e ARTEX_REPO -e ARTEX_TAG -e ARTEX_COMMIT="$commit" -e PKG_REVISION \
        "$image" bash /artex.sh --im-container
    # .deb hier auf dem Host packen (xz nativ und mehrkernig)
    [[ -f $OUT/pkgroot/DEBIAN/control ]] || fehler "Paketbaum fehlt ($OUT/pkgroot)"
    deb_version=$(sed -n 's/^Version: //p' "$OUT/pkgroot/DEBIAN/control")
    rm -f "$OUT"/artex_*.deb
    deb="$OUT/artex_${deb_version}_arm64.deb"
    info "Packe $(basename "$deb") (entpackt $(du -sh "$OUT/pkgroot" | cut -f1))"
    dpkg-deb --root-owner-group -Zxz --build "$OUT/pkgroot" "$deb" >/dev/null
    rm -rf "$OUT/pkgroot"
    chown -R "$(stat -c %u:%g "$BUILD_DIR")" "$OUT" 2>/dev/null || true
    info "Fertig: $deb ($(du -h "$deb" | cut -f1))"
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im Container (als root, frisches Dateisystem bei jedem Lauf).
[[ -n ${ARTEX_COMMIT:-} ]] || fehler "ARTEX_COMMIT fehlt"
export GOFLAGS="-mod=mod"
export GOCACHE=/cache/go-build GOMODCACHE=/cache/go-mod npm_config_cache=/cache/npm
mkdir -p "$GOCACHE" "$GOMODCACHE" "$npm_config_cache"

SRC=/cache/artex-src
rm -rf "$SRC"
git clone -q --depth 1 --branch "$ARTEX_TAG" "$ARTEX_REPO" "$SRC"
[[ $(git -C "$SRC" rev-parse HEAD) == "$ARTEX_COMMIT" ]] || fehler "Tag $ARTEX_TAG zeigt nicht auf $ARTEX_COMMIT"
[[ -f $SRC/build.sh ]] || fehler "build.sh fehlt im Tag $ARTEX_TAG"

cd "$SRC"
export ARTEX_BUILD_VERSION="${ARTEX_TAG#v}"
info "Baue Frontend + Go (linux/arm64, Version $ARTEX_BUILD_VERSION) …"
ARTEX_TARGETS=linux/arm64 ARTEX_COMPRESS=off ARTEX_OUTPUT="$SRC/artex-bin" \
    bash build.sh --target linux/arm64
[[ -f $SRC/artex-bin ]] || fehler "Binary nicht entstanden ($SRC/artex-bin)"
# arm64? ELF-Maschinentyp (2 Byte ab Offset 18) muss 183 (0xB7 = AArch64) sein. Ohne 'file',
# das im Go-Container nicht installiert ist – od reicht und ist immer da.
maschine=$(od -An -tu2 -j18 -N2 "$SRC/artex-bin" 2>/dev/null | tr -d ' ')
[[ $maschine == 183 ]] || fehler "Binary ist nicht arm64 (ELF-Maschine=${maschine:-?})"

# --- Paketbaum zusammenstellen --------------------------------------------------------------
P=/out/pkgroot
rm -rf "$P"
install -D -m755 "$SRC/artex-bin"            "$P/opt/artex/artex"
install -D -m755 "$SRC/start.sh"             "$P/opt/artex/start.sh"
install -D -m644 "$SRC/config.example.json"  "$P/opt/artex/config.example.json"
mkdir -p "$P/opt/artex/skills"
if [ -d "$SRC/skills" ]; then cp -a "$SRC/skills/." "$P/opt/artex/skills/"; fi
install -d -m755 "$P/etc/artex"
install -d -m755 "$P/var/lib/artex"

# Aktive Konfiguration (Conffile). Die DB-Zugangsdaten kommen zur Laufzeit über
# ARTEX_PG_DSN (/etc/artex/db.env, legt uconsole-artex an) und haben Vorrang vor dieser
# Datei; ohne uconsole-artex müsste man database hier von Hand füllen.
install -D -m644 /dev/stdin "$P/etc/artex/config.json" <<'EOF'
{
  "database": {
    "host": "127.0.0.1",
    "port": 5432,
    "user": "artex",
    "password": "",
    "dbname": "artex",
    "sslmode": "disable"
  },
  "skill_dir": "/opt/artex/skills"
}
EOF

# systemd-Dienst: läuft NICHT beim Booten (uconsole-artex/postinst schaltet ihn ab), wird nur
# über den Starter hochgefahren. Bindet die Oberfläche bewusst nur an localhost.
install -D -m644 /dev/stdin "$P/lib/systemd/system/artex.service" <<'EOF'
[Unit]
Description=ARTEX – autonomes Pentest-System (Weboberfläche)
Documentation=https://github.com/RuoJi6/artex
After=network.target postgresql.service
Wants=postgresql.service

[Service]
Type=simple
User=artex
Group=artex
Environment=ARTEX_CONFIG=/etc/artex/config.json
Environment=ARTEX_SKILL_DIR=/opt/artex/skills
WorkingDirectory=/var/lib/artex
ExecStart=/opt/artex/artex -addr 127.0.0.1:8787 -data /var/lib/artex/data
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

# --- DEBIAN-Steuerdateien -------------------------------------------------------------------
deb_version="${ARTEX_TAG#v}-${PKG_REVISION}"
groesse_kb=$(du -sk "$P" | cut -f1)
mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<EOF
Package: artex
Version: $deb_version
Architecture: arm64
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: misc
Priority: optional
Installed-Size: $groesse_kb
Depends: adduser
Description: ARTEX – KI-gesteuertes autonomes Pentest-System (RuoJi6-Fork)
 ARTEX ist ein autonomes Multi-Agent-Pentest-System mit Weboberfläche auf
 http://127.0.0.1:8787/. Aus den Quellen für arm64 gebaut (Go, Frontend
 eingebettet). Zur Laufzeit wird PostgreSQL und ein LLM-Schlüssel (Anthropic
 oder OpenAI, in der Oberfläche einzutragen) gebraucht.
 .
 Dieses Paket bringt nur die Binary und einen systemd-Dienst mit, der NICHT beim
 Booten startet. Gestartet wird ARTEX über den Menü-Eintrag aus uconsole-artex;
 dieses richtet auch PostgreSQL (Rolle + DB) ein. Lizenz AGPL-3.0.
 .
 Nur für autorisierte Tests an eigenen bzw. freigegebenen Systemen.
EOF

cat > "$P/DEBIAN/conffiles" <<'EOF'
/etc/artex/config.json
EOF

# Systembenutzer anlegen; config.json nur anlegen, falls noch keine da ist (conffile-Schutz).
cat > "$P/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    if ! getent passwd artex >/dev/null; then
        adduser --system --group --home /var/lib/artex --no-create-home \
            --gecos "ARTEX" artex >/dev/null 2>&1 || true
    fi
    install -d -o artex -g artex -m 750 /var/lib/artex
    chown -R artex:artex /opt/artex/skills 2>/dev/null || true
    if [ -d /run/systemd/system ]; then
        systemctl daemon-reload || true
    fi
fi
exit 0
EOF
chmod 755 "$P/DEBIAN/postinst"

cat > "$P/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = remove ] || [ "$1" = deconfigure ]; then
    if [ -d /run/systemd/system ]; then
        systemctl stop artex.service >/dev/null 2>&1 || true
    fi
fi
exit 0
EOF
chmod 755 "$P/DEBIAN/prerm"

cat > "$P/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if [ -d /run/systemd/system ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
fi
exit 0
EOF
chmod 755 "$P/DEBIAN/postrm"

chown -R 0:0 "$P"
info "Paketbaum fertig: $P (Version $deb_version)"
