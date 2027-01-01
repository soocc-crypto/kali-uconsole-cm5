#!/usr/bin/env bash
# repo.sh – veröffentlicht die Pakete als signierte apt-Paketquelle (GitHub Pages, Zweig gh-pages)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Kanäle:
#   dev      alles frisch Gebaute (alle Kernel + eigene Software) – nur zum Testen,
#            erscheint nicht im Menü; auf dem Testgerät von Hand in uconsole.sources eintragen
#   stable   LTS-Kernel (linux-image-uconsole-lts) + Software – Standard
#   testing  neuer Kernel (linux-image-uconsole-7) + Software
#   experimental  neuester Kernel (linux-image-uconsole-experimental) + Software
#
# Aufruf:  ./build/repo.sh dev         Pakete bauen (packages.sh) und nach dev hochladen
#          ./build/repo.sh stable      Stand von dev nach stable freigeben (nur LTS-Kernel)
#          ./build/repo.sh testing     Stand von dev nach testing freigeben (nur dessen Kernel)
#          ./build/repo.sh experimental   Stand von dev nach experimental freigeben (nur dessen Kernel)
#
# Freigabe = Momentaufnahme von dev: Software, die gerade in dev liegt, geht mit.
#
# Voraussetzungen: apt-utils (apt-ftparchive), gpg mit dem privaten Schlüssel von $GPG_KEY.
# Der private Schlüssel bleibt auf diesem Rechner, ins Repository kommt nur der öffentliche.
#
# Aufbau (https://soocc-crypto.github.io/kali-uconsole-cm5/):
#   pool/main/*.deb                 alle Pakete (je Paket die letzten $BEHALTEN Versionen)
#   dists/{dev,experimental,testing,stable}/…  Paketlisten + signierte Release-Dateien
#   uconsole-archive-keyring.gpg    öffentlicher Schlüssel
#
# Große Pakete (über 95 MB, z. B. OnAir): GitHub Pages nimmt keine Dateien über 100 MB an.
# Sie liegen deshalb in einer zweiten, flachen Paketquelle auf GitHub Releases – je Kanal ein
# Release „large-<kanal>“ mit den .deb, Packages und signierten Release-Dateien:
#   https://github.com/soocc-crypto/kali-uconsole-cm5/releases/download/large-<kanal>/
# uconsole-base trägt sie passend zum Kanal ein (/usr/lib/uconsole/large-source).
# Arbeitskopie: $BUILD_DIR/large/<kanal>/. Braucht gh (angemeldet: gh auth login).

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
BEHALTEN=3                        # Versionen je Paket in den Paketlisten
BEHALTEN_KERNEL=2                 # Kernel je Versionsreihe (z. B. 7.3)
GH_REPO="${GH_REPO:-soocc-crypto/kali-uconsole-cm5}"
GROSS="$BUILD_DIR/large"          # Arbeitskopie der Paketquelle für große Pakete
GROSS_MB=95
SUITEN=(dev experimental testing stable)

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }
warnung(){ printf '\033[1;33mWARNUNG:\033[0m %s\n' "$*" >&2; }

suite="${1:-}"
# „platten“ faltet nur die gh-pages-Historie zusammen (gegen Repo-Wachstum), ohne neu zu bauen.
[[ " ${SUITEN[*]} platten " == *" ${suite:-?} "* ]] || fehler "Aufruf: ./build/repo.sh dev|stable|testing|experimental|platten"
if [[ $suite != platten ]]; then
    command -v apt-ftparchive >/dev/null || fehler "apt-ftparchive fehlt: sudo apt install apt-utils"
    gpg --list-secret-keys "$GPG_KEY" >/dev/null 2>&1 || fehler "Kein privater GPG-Schlüssel für $GPG_KEY"
fi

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
        # ein schon vorhandener lokaler Zweig kann veraltet sein
        git -C "$PAGES" fetch -q origin gh-pages || fehler "Konnte gh-pages nicht holen (Netz?)"
        git -C "$PAGES" reset -q --hard FETCH_HEAD
    else
        git -C "$REPO_DIR" worktree add -f --detach "$PAGES"
        git -C "$PAGES" checkout -q --orphan gh-pages
        git -C "$PAGES" rm -rfq . 2>/dev/null || true
        find "$PAGES" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
    fi
else
    # Den Stand von GitHub übernehmen, sonst ginge verloren, was Actions dort eingetragen hat (rpi-imager.json).
    git -C "$PAGES" fetch -q origin gh-pages || fehler "Konnte gh-pages nicht holen (Netz?)"
    git -C "$PAGES" reset -q --hard FETCH_HEAD
fi
cd "$PAGES"

# „platten“: die aktuelle gh-pages (nach reset --hard auf den Fernstand) als EINEN frischen
# Commit neu setzen und force-pushen. Das wirft die angesammelte Historie weg und hält das
# Repository klein. Nur ab und zu nötig; der Alltag läuft über fortlaufende, kleine Commits.
if [[ $suite == platten ]]; then
    info "Falte gh-pages-Historie zusammen (ein Commit)"
    git checkout -q --orphan _flat
    git add -A
    git -c user.name=soocc-crypto -c user.email=soocc-crypto@users.noreply.github.com \
        commit -q -m "Paketquelle (zusammengefaltet $(date -u +%Y-%m-%dT%H:%MZ))"
    git branch -q -M gh-pages
    git push -q --force origin gh-pages
    info "gh-pages geplättet"
    exit 0
fi

for s in "${SUITEN[@]}"; do mkdir -p "dists/$s/main/binary-arm64"; done
mkdir -p pool/main
touch .nojekyll

# --- Paketquelle für große Pakete (GitHub Releases) ---------------------------------------
mkdir -p "$GROSS/dev"
# Asset-Namen bei GitHub: nur diese Zeichen kommen unverändert an
gross_name_ok() { [[ $(basename "$1") =~ ^[A-Za-z0-9._-]+$ ]]; }

gross_aufnehmen() {   # $1 = .deb → $GROSS/dev (je Paket nur die neueste Version, jede kostet ~100+ MB)
    local deb=$1 name alt
    gross_name_ok "$deb" || fehler "Dateiname für GitHub Releases ungeeignet: $(basename "$deb")"
    name=$(dpkg-deb -f "$deb" Package)
    [[ -e $GROSS/dev/$(basename "$deb") ]] && return 0
    for alt in "$GROSS"/dev/*.deb; do
        [[ -e $alt && $(dpkg-deb -f "$alt" Package) == "$name" ]] && rm -f "$alt"
    done
    cp "$deb" "$GROSS/dev/"
    info "große Paketquelle (dev): $(basename "$deb") ($(du -h "$deb" | cut -f1))"
}

gross_veroeffentlichen() {   # $1 = Kanal: Paketliste schreiben, signieren, Release-Assets abgleichen
    local k=$1 tag="large-$1" d="$GROSS/$1" f datei
    command -v gh >/dev/null || fehler "gh fehlt (sudo apt install gh) – nötig für die große Paketquelle"
    gh auth status >/dev/null 2>&1 || fehler "gh ist nicht angemeldet: gh auth login"
    mkdir -p "$d"
    ( cd "$GROSS"
      # flache Paketquelle: Suite „large-<kanal>/“, Filename relativ zu …/releases/download/
      # Suite/Codename „large-<kanal>“: apt vergleicht sie mit „large-<kanal>/“ ohne Schrägstrich, sonst Warnung
      apt-ftparchive packages "$k" > "$k/Packages"
      # GitHub nimmt keine leeren Dateien an (HTTP 400) – eine Leerzeile ist für apt dasselbe
      [[ -s $k/Packages ]] || echo > "$k/Packages"
      sed -i "s|^Filename: $k/|Filename: $tag/|" "$k/Packages"
      gzip -9kf "$k/Packages"
      rm -f "$k/Release" "$k/InRelease" "$k/Release.gpg"
      apt-ftparchive \
          -o APT::FTPArchive::Release::Origin="soocc-crypto" \
          -o APT::FTPArchive::Release::Label="Kali uConsole CM5 (große Pakete)" \
          -o APT::FTPArchive::Release::Suite="large-$k" \
          -o APT::FTPArchive::Release::Codename="large-$k" \
          -o APT::FTPArchive::Release::Architectures="arm64 all" \
          release "$k" > "$BUILD_DIR/Release-gross.tmp"
      mv "$BUILD_DIR/Release-gross.tmp" "$k/Release"
      gpg --batch --yes --local-user "$GPG_KEY" --clearsign -o "$k/InRelease" "$k/Release"
      gpg --batch --yes --local-user "$GPG_KEY" -abs -o "$k/Release.gpg" "$k/Release" )
    if ! gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1; then
        gh release create "$tag" -R "$GH_REPO" --prerelease --title "apt: große Pakete ($k)" \
            --notes "Paketquelle für Pakete über 100 MB (Kanal $k), wird von build/repo.sh gepflegt – nicht von Hand ändern." >/dev/null
    fi
    # erst die Pakete, zuletzt die Listen hochladen; danach Assets löschen, die es lokal nicht mehr gibt
    for f in "$d"/*.deb; do
        [[ -e $f ]] || continue
        gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' | grep -qx "$(basename "$f")" \
            || { info "  lade hoch: $(basename "$f")"; gh release upload "$tag" -R "$GH_REPO" "$f"; }
    done
    gh release upload "$tag" -R "$GH_REPO" --clobber "$d/Packages" "$d/Packages.gz" "$d/Release" "$d/InRelease" "$d/Release.gpg"
    while read -r datei; do
        [[ -z $datei || -e $d/$datei ]] && continue
        gh release delete-asset "$tag" "$datei" -R "$GH_REPO" -y >/dev/null; info "  entfernt: $datei"
    done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name')
    info "Große Paketquelle veröffentlicht: $tag ($(ls "$d"/*.deb 2>/dev/null | wc -l) Pakete)"
}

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
# Je Paket nur die neuesten $BEHALTEN Versionen in der Liste lassen. Kernel tragen die Version im
# Namen, darum zählt dort die Reihe (linux-image-7.3.*): je Reihe die neuesten $BEHALTEN_KERNEL.
kuerzen() {   # $1 = Paketliste
    awk -v RS= -v FS='\n' '
        { n = v = d = ""
          for (i = 1; i <= NF; i++) { if ($i ~ /^Package: /) n = substr($i, 10)
              if ($i ~ /^Version: /) v = substr($i, 10); if ($i ~ /^Filename: /) d = substr($i, 11) }
          art = "P"
          if (n ~ /^linux-(image|headers)-[0-9][0-9.]*-uconsole$/) { art = "K"; sub(/[.][0-9]+-uconsole$/, "", n) }
          if (n ~ /^linux-(image|headers)-uconsole-/) art = "K"      # Metapakete wie ihre Kernel
          if (v !~ /^[0-9]+:/) v = "0:" v
          print art, n, v, d }' "$1" \
        | sort -k2,2 -k3,3Vr \
        | awk -v p="$BEHALTEN" -v k="$BEHALTEN_KERNEL" '++z[$2] <= ($1 == "K" ? k : p) { print $4 }' > "$1.bleibt"
    awk -v ORS='\n\n' 'NR == FNR { ok[$0]; next }
        { for (i = 1; i <= NF; i++) if ($i ~ /^Filename: / && substr($i, 11) in ok) { print; break } }' \
        "$1.bleibt" RS= FS='\n' "$1" > "$1.tmp"
    mv "$1.tmp" "$1"; rm -f "$1.bleibt"
}
KERNEL="^linux-(image|headers)-[0-9][0-9.]*-uconsole$"          # echte Kernel-Pakete
KERNEL_META="^linux-(image|headers)-uconsole-(lts|7|experimental)$"
# Versionsreihe (z. B. 7.3), auf die das neueste Metapaket eines Zweigs in dev zeigt
kernel_serie() {   # $1 = Paketliste, $2 = Zweig (lts|7|experimental)
    awk -v RS= -v FS='\n' -v p="linux-image-uconsole-$2" '
        { n = v = d = ""
          for (i = 1; i <= NF; i++) { if ($i ~ /^Package: /) n = substr($i, 10)
              if ($i ~ /^Version: /) v = substr($i, 10); if ($i ~ /^Depends: /) d = $i }
          if (n == p) print v, d }' "$1" | sort -V | tail -1 | sed -nE 's/.*linux-image-([0-9]+\.[0-9]+)\..*/\1/p'
}
KERNEL_ALT="^linux-(image|headers)-uconsole$"                    # altes Metapaket bis 02.12.2026
# Pakete, die wir nicht mehr anbieten (Namen mit Leerzeichen getrennt): fallen aus dev und mit der
# nächsten Freigabe aus dem jeweiligen Kanal. Ohne Eintrag bliebe ein altes Paket für immer liegen.
AUFGEGEBEN="libfdt1 device-tree-compiler"

if [[ $suite == dev ]]; then
    info "Übernehme Pakete nach pool/main"
    shopt -s nullglob
    for deb in "$BUILD_DIR"/out/packages/*.deb \
               "$BUILD_DIR"/out/kernel/linux-{image,headers}-*-uconsole_*.deb \
               "$BUILD_DIR"/out/kernel-7/linux-{image,headers}-*-uconsole_*.deb \
               "$BUILD_DIR"/out/kernel-experimental/linux-{image,headers}-*-uconsole_*.deb \
               "$BUILD_DIR"/out/thirdparty/*.deb \
               "$BUILD_DIR"/out/zephcore/*.deb \
               "$BUILD_DIR"/out/rnode-nomu/*.deb \
               "$BUILD_DIR"/out/reticulum/*.deb \
               "$BUILD_DIR"/out/meshchatx/*.deb \
               "$BUILD_DIR"/out/sdrpp-brown/*.deb \
               "$BUILD_DIR"/out/tar1090/*.deb \
               "$BUILD_DIR"/out/pygpsclient/*.deb \
               "$BUILD_DIR"/out/onair/*.deb \
               "$BUILD_DIR"/out/urh/*.deb \
               "$BUILD_DIR"/out/ais-catcher/*.deb \
               "$BUILD_DIR"/out/satdump/*.deb \
               "$BUILD_DIR"/out/tempest-sdr/*.deb \
               "$BUILD_DIR"/out/openwebrx/*.deb \
               "$BUILD_DIR"/out/hermes-agent/*.deb \
               "$BUILD_DIR"/out/artex/*.deb \
               "$BUILD_DIR"/out/sdrangel-wisdom/*.deb; do
        # GitHub Pages nimmt keine Dateien über 100 MB an → Paketquelle für große Pakete
        if (( $(stat -c %s "$deb") > GROSS_MB*1024*1024 )); then
            gross_aufnehmen "$deb"; continue
        fi
        cp -n "$deb" pool/main/
    done
    for name in $AUFGEGEBEN; do
        for d in pool/main/"${name}"_*.deb; do
            grep -qx "Filename: $d" dists/{stable,testing,experimental}/main/binary-arm64/Packages \
                2>/dev/null && continue      # ein Kanal braucht die Datei noch
            rm -f "$d"; info "aufgegeben: $(basename "$d")"
        done
    done
    f=dists/dev/main/binary-arm64/Packages
    apt-ftparchive --arch arm64 packages pool > "$f.alle"
    ohne "$f.alle" "$f" "$KERNEL_ALT|^(${AUFGEGEBEN// /|})$"; rm -f "$f.alle"   # nicht $f.tmp: das benutzt ohne() selbst
    kuerzen "$f"
    grep -q '^Package: uconsole-base$' "$f" || fehler "Paketliste von dev ist leer oder unvollständig"
else
    dev=dists/dev/main/binary-arm64/Packages
    [[ -s $dev ]] || fehler "dev ist leer – zuerst ./build/repo.sh dev"
    ziel=dists/$suite/main/binary-arm64/Packages
    case $suite in stable) zweig=lts ;; testing) zweig=7 ;; experimental) zweig=experimental ;; esac
    serie=$(kernel_serie "$dev" "$zweig")
    [[ -n $serie ]] || fehler "In dev liegt kein Kernel für $suite – zuerst bauen, dann ./build/holen.sh und ./build/repo.sh dev"
    info "Gebe dev nach $suite frei (Kernel $serie + Software)"
    # von den Kerneln nur diese Reihe, von den Metapaketen nur das des Kanals
    ohne "$dev" "$ziel" "$KERNEL|$KERNEL_META" \
        "^linux-(image|headers)-(${serie//./[.]}[.][0-9]+-uconsole|uconsole-$zweig)$"
    kuerzen "$ziel"
    grep -q '^Package: uconsole-base$' "$ziel" || fehler "Paketliste von $suite ist leer oder unvollständig"
fi

# Dateien löschen, die in keinem Kanal mehr stehen
cat dists/*/main/binary-arm64/Packages | sed -n 's/^Filename: //p' | sort -u > "$BUILD_DIR/gebraucht.tmp"
while read -r d; do
    rm -f "$d"; info "entfernt: $(basename "$d")"
done < <(find pool/main -name '*.deb' | sort | comm -23 - "$BUILD_DIR/gebraucht.tmp")
rm -f "$BUILD_DIR/gebraucht.tmp"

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
<p>Kanäle: <code>stable</code> (LTS-Kernel), <code>testing</code> (neuer Kernel), <code>experimental</code> (neuester Kernel), <code>dev</code> (ungetestet, nur zum Testen) · Schlüssel: <a href="uconsole-archive-keyring.gpg">uconsole-archive-keyring.gpg</a></p>
<p>Raspberry Pi Imager (ab 2.0): App-Optionen → Content Repository → eigene URL <a href="rpi-imager.json">rpi-imager.json</a></p>
EOF

# --- Größenprüfung (GitHub Pages: höchstens 100 MB pro Datei) ---------------------------------
gross=$(find . -path ./.git -prune -o -type f -size +95M -print)
[[ -z $gross ]] || fehler "Dateien über 95 MB – GitHub lehnt den Upload ab, bitte entfernen: $gross"

# --- große Pakete: Kanal abgleichen und veröffentlichen ------------------------------------------
if [[ $suite != dev ]]; then
    mkdir -p "$GROSS/$suite"
    rm -f "$GROSS/$suite"/*.deb
    for f in "$GROSS"/dev/*.deb; do [[ -e $f ]] && cp "$f" "$GROSS/$suite/"; done
fi
for s in "${SUITEN[@]}"; do
    # der aktuelle Kanal immer; die anderen nur, wenn ihrem Release die Paketliste fehlt (sonst 404 bei apt update)
    if [[ $s == "$suite" ]]; then gross_veroeffentlichen "$s"
    elif command -v gh >/dev/null && ! gh release view "large-$s" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null | grep -qx InRelease; then
        gross_veroeffentlichen "$s"
    fi
done

# --- hochladen ----------------------------------------------------------------------------------
# GitHub bricht eine laufende Veröffentlichung ab, sobald die nächste kommt („cancelled“ in Actions,
# z. B. bei „alles freigeben“). Darum vorher warten, bis die vorige durch ist, höchstens 5 Minuten.
pages_laeuft() {
    gh api "repos/$GH_REPO/actions/runs?branch=gh-pages&per_page=10" \
        --jq '.workflow_runs[] | select(.name == "pages build and deployment" and .status != "completed") | .id' 2>/dev/null | grep -q .
}
pages_abwarten() {
    pages_laeuft || return 0
    info "Warte, bis GitHub die vorige Veröffentlichung fertig hat"
    for _ in $(seq 60); do sleep 5; pages_laeuft || return 0; done
    warnung "GitHub veröffentlicht nach 5 Minuten noch – lade trotzdem hoch"
}
git add -A
if git diff --cached --quiet; then
    info "Keine Änderungen"
else
    # Fortlaufender Commit auf dem Fernstand (kein --amend/--force): so lädt der Push nur den
    # echten Unterschied hoch (wenige MB) statt den ganzen Pool. Gegen Historienwachstum gibt es
    # „./build/repo.sh platten“ für ab und zu.
    git -c user.name=soocc-crypto -c user.email=soocc-crypto@users.noreply.github.com \
        commit -q -m "Paketquelle ($(date -u +%Y-%m-%dT%H:%MZ))"
    pages_abwarten
    if ! git push -q origin gh-pages; then
        # Fernstand hat sich bewegt (z. B. Actions schrieb rpi-imager.json): neu aufsetzen und
        # den eigenen Commit obendrauf legen, dann erneut pushen.
        warnung "Push abgelehnt – hole Fernstand und versuche es erneut"
        git fetch -q origin gh-pages
        git rebase -q FETCH_HEAD || fehler "Rebase auf gh-pages fehlgeschlagen – bitte von Hand ansehen"
        git push -q origin gh-pages || fehler "Push nach gh-pages fehlgeschlagen (Netz?)"
    fi
    info "Veröffentlicht: $suite"
fi
