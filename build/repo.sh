#!/usr/bin/env bash
# repo.sh – veröffentlicht die Pakete als signierte apt-Paketquelle (GitHub Pages, Zweig gh-pages)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Kanäle:
#   dev      alles frisch Gebaute (beide Kernel-Zweige + eigene Software) – nur zum Testen,
#            erscheint nicht im Menü; auf dem Testgerät von Hand in uconsole.sources eintragen
#   stable   LTS-Kernel (linux-image-uconsole-lts) + Software – Standard
#   testing  7.x-Kernel (linux-image-uconsole-7) + Software
#
# Aufruf:  ./build/repo.sh dev         Pakete bauen (packages.sh) und nach dev hochladen
#          ./build/repo.sh stable      Stand von dev nach stable freigeben (ohne 7.x-Kernel)
#          ./build/repo.sh testing     Stand von dev nach testing freigeben (ohne LTS-Kernel)
#
# Freigabe = Momentaufnahme von dev: Software, die gerade in dev liegt, geht mit.
#
# Voraussetzungen: apt-utils (apt-ftparchive), gpg mit dem privaten Schlüssel von $GPG_KEY.
# Der private Schlüssel bleibt auf diesem Rechner, ins Repository kommt nur der öffentliche.
#
# Aufbau (https://soocc-crypto.github.io/kali-uconsole-cm5/):
#   pool/main/*.deb                 alle Pakete (je Paket die letzten $BEHALTEN Versionen)
#   dists/{dev,testing,stable}/…    Paketlisten + signierte Release-Dateien
#   uconsole-archive-keyring.gpg    öffentlicher Schlüssel

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten,
# bis sie beschreibbar ist – sonst scheitert das erste mkdir mit „Keine Berechtigung“
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GPG_KEY="${GPG_KEY:-soocc-crypto@users.noreply.github.com}"
PAGES="$BUILD_DIR/gh-pages"
BEHALTEN=3
SUITEN=(dev testing stable)
# Kernel-Pakete des LTS-Zweigs erkennt repo.sh an dieser Versionsreihe (rpi-6.18.y in kernel.sh)
LTS_SERIE="${LTS_SERIE:-6.18}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }
warnung(){ printf '\033[1;33mWARNUNG:\033[0m %s\n' "$*" >&2; }

suite="${1:-}"
[[ $suite == dev || $suite == testing || $suite == stable ]] || fehler "Aufruf: ./build/repo.sh dev|stable|testing"
command -v apt-ftparchive >/dev/null || fehler "apt-ftparchive fehlt: sudo apt install apt-utils"
gpg --list-secret-keys "$GPG_KEY" >/dev/null 2>&1 || fehler "Kein privater GPG-Schlüssel für $GPG_KEY"

# dev: Pakete vorher frisch bauen (ein Befehl statt zwei)
if [[ $suite == dev ]]; then
    BUILD_DIR="$BUILD_DIR" "$REPO_DIR/build/packages.sh"
fi

# --- Arbeitskopie des Zweigs gh-pages ------------------------------------------------
if [[ ! -d $PAGES/.git && ! -f $PAGES/.git ]]; then
    info "Lege Arbeitskopie für gh-pages an ($PAGES)"
    if git -C "$REPO_DIR" ls-remote --exit-code --heads origin gh-pages >/dev/null 2>&1; then
        git -C "$REPO_DIR" fetch -q origin gh-pages
        git -C "$REPO_DIR" worktree add -f "$PAGES" gh-pages
    else
        git -C "$REPO_DIR" worktree add -f --detach "$PAGES"
        git -C "$PAGES" checkout -q --orphan gh-pages
        git -C "$PAGES" rm -rfq . 2>/dev/null || true
        find "$PAGES" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
    fi
else
    git -C "$PAGES" pull -q --ff-only origin gh-pages 2>/dev/null || true
fi
cd "$PAGES"
for s in "${SUITEN[@]}"; do mkdir -p "dists/$s/main/binary-arm64"; done
mkdir -p pool/main
touch .nojekyll

# --- Pakete übernehmen ---------------------------------------------------------------------
# Paketliste filtern: Pakete (Absätze), deren Name auf $3 passt, fallen weg –
# außer der Name passt auch auf $4 (Ausnahme, optional)
ohne() {   # $1 = Quelle, $2 = Ziel, $3 = Muster weg, $4 = Muster bleibt
    awk -v RS= -v ORS='\n\n' -v weg="$3" -v bleibt="${4:-^$}" '
        { name = ""; n = split($0, z, "\n")
          for (i = 1; i <= n; i++) if (z[i] ~ /^Package: /) { name = substr(z[i], 10); break } }
        !(name ~ weg && name !~ bleibt)' "$1" > "$2.tmp"
    mv "$2.tmp" "$2"
}
lts=${LTS_SERIE//./[.]}
KERNEL="^linux-(image|headers)-[0-9][0-9.]*-uconsole$"          # echte Kernel-Pakete
KERNEL_LTS="^linux-(image|headers)-$lts[.][0-9]+-uconsole$"     # davon die LTS-Reihe
KERNEL_ALT="^linux-(image|headers)-uconsole$"                    # altes Metapaket bis 02.12.2026

if [[ $suite == dev ]]; then
    info "Übernehme Pakete nach pool/main"
    shopt -s nullglob
    for deb in "$BUILD_DIR"/out/packages/*.deb \
               "$BUILD_DIR"/out/kernel/linux-{image,headers}-*-uconsole_*.deb \
               "$BUILD_DIR"/out/kernel-7/linux-{image,headers}-*-uconsole_*.deb \
               "$BUILD_DIR"/out/thirdparty/*.deb \
               "$BUILD_DIR"/out/zephcore/*.deb \
               "$BUILD_DIR"/out/sdrpp-brown/*.deb \
               "$BUILD_DIR"/out/tar1090/*.deb \
               "$BUILD_DIR"/out/pygpsclient/*.deb; do
        # GitHub Pages nimmt keine Dateien über 100 MB an (der Upload würde komplett abgelehnt)
        if (( $(stat -c %s "$deb") > 95*1024*1024 )); then
            warnung "zu groß für GitHub Pages, nicht übernommen: $(basename "$deb")"; continue
        fi
        cp -n "$deb" pool/main/
    done
    # je Paket nur die letzten $BEHALTEN Versionen behalten
    for name in $(for d in pool/main/*.deb; do dpkg-deb -f "$d" Package; done | sort -u); do
        mapfile -t alte < <(for d in pool/main/"${name}"_*.deb; do
            [[ $(dpkg-deb -f "$d" Package) == "$name" ]] && echo "$(dpkg-deb -f "$d" Version) $d"; done \
            | sort -V | head -n -"$BEHALTEN" | cut -d' ' -f2)
        for d in "${alte[@]}"; do
            # Was stable oder testing noch braucht, bleibt liegen
            grep -qx "Filename: $d" dists/stable/main/binary-arm64/Packages dists/testing/main/binary-arm64/Packages \
                2>/dev/null && continue
            rm -f "$d"; info "entfernt: $(basename "$d")"
        done
    done
    f=dists/dev/main/binary-arm64/Packages
    apt-ftparchive --arch arm64 packages pool > "$f.alle"
    ohne "$f.alle" "$f" "$KERNEL_ALT"; rm -f "$f.alle"   # nicht $f.tmp: das benutzt ohne() selbst
    grep -q '^Package: uconsole-base$' "$f" || fehler "Paketliste von dev ist leer oder unvollständig"
else
    dev=dists/dev/main/binary-arm64/Packages
    [[ -s $dev ]] || fehler "dev ist leer – zuerst ./build/repo.sh dev"
    ziel=dists/$suite/main/binary-arm64/Packages
    if [[ $suite == stable ]]; then
        info "Gebe dev nach stable frei (LTS-Kernel $LTS_SERIE + Software)"
        ohne "$dev" "$ziel.a" "^linux-(image|headers)-uconsole-7$"
        ohne "$ziel.a" "$ziel" "$KERNEL" "$KERNEL_LTS"; rm -f "$ziel.a"
    else
        info "Gebe dev nach testing frei (7.x-Kernel + Software)"
        ohne "$dev" "$ziel.a" "^linux-(image|headers)-uconsole-lts$"
        ohne "$ziel.a" "$ziel" "$KERNEL_LTS"; rm -f "$ziel.a"
    fi
fi

# --- Release-Dateien für beide Suiten neu schreiben und signieren ----------------------------
for s in "${SUITEN[@]}"; do
    f="dists/$s/main/binary-arm64/Packages"
    [[ -f $f ]] || : > "$f"
    gzip -9kf "$f"
    rm -f "dists/$s/Release" "dists/$s/InRelease" "dists/$s/Release.gpg"   # sonst listet Release sich selbst
    apt-ftparchive \
        -o APT::FTPArchive::Release::Origin="soocc-crypto" \
        -o APT::FTPArchive::Release::Label="Kali uConsole CM5" \
        -o APT::FTPArchive::Release::Suite="$s" \
        -o APT::FTPArchive::Release::Codename="$s" \
        -o APT::FTPArchive::Release::Architectures="arm64 all" \
        -o APT::FTPArchive::Release::Components="main" \
        -o APT::FTPArchive::Release::Description="Pakete für Kali auf dem ClockworkPi uConsole (CM5)" \
        release "dists/$s" > "$BUILD_DIR/Release.tmp"
    mv "$BUILD_DIR/Release.tmp" "dists/$s/Release"
    gpg --batch --yes --local-user "$GPG_KEY" --clearsign -o "dists/$s/InRelease" "dists/$s/Release"
    gpg --batch --yes --local-user "$GPG_KEY" -abs -o "dists/$s/Release.gpg" "dists/$s/Release"
done
gpg --export "$GPG_KEY" > uconsole-archive-keyring.gpg

cat > index.html <<'EOF'
<!doctype html><meta charset="utf-8"><title>Kali uConsole CM5 – Paketquelle</title>
<h1>Kali uConsole CM5 – apt-Paketquelle</h1>
<p>Wird von <code>uconsole-base</code> automatisch eingerichtet. Quellcode:
<a href="https://github.com/soocc-crypto/kali-uconsole-cm5">github.com/soocc-crypto/kali-uconsole-cm5</a></p>
<p>Kanäle: <code>stable</code> (LTS-Kernel), <code>testing</code> (7.x-Kernel), <code>dev</code> (ungetestet, nur zum Testen) · Schlüssel: <a href="uconsole-archive-keyring.gpg">uconsole-archive-keyring.gpg</a></p>
EOF

# --- Größenprüfung (GitHub Pages: höchstens 100 MB pro Datei) ---------------------------------
gross=$(find . -path ./.git -prune -o -type f -size +95M -print)
[[ -z $gross ]] || fehler "Dateien über 95 MB – GitHub lehnt den Upload ab, bitte entfernen: $gross"

# --- hochladen ----------------------------------------------------------------------------------
git add -A
if git diff --cached --quiet; then
    info "Keine Änderungen"
else
    # gh-pages behält nur einen einzigen Commit, sonst wächst das Repository mit jedem Kernel
    amend=(); git rev-parse -q --verify HEAD >/dev/null && amend=(--amend)
    git -c user.name=soocc-crypto -c user.email=soocc-crypto@users.noreply.github.com \
        commit -q "${amend[@]}" -m "Paketquelle ($(date -u +%Y-%m-%dT%H:%MZ))"
    git push -q --force origin gh-pages
    info "Veröffentlicht: $suite"
fi
