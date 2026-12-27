#!/usr/bin/env bash
# imager.sh – veröffentlicht das neueste Image für den Raspberry Pi Imager (eigene Quelle)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Ablauf:
#   1. neuestes $BUILD_DIR/out/image/kali-uconsole-cm5-DATUM.img.xz nehmen (von image.sh)
#   2. als GitHub Release „image-DATUM“ hochladen (Vorabversion, .img.xz + .sha256)
#   3. rpi-imager.json auf GitHub Pages (Zweig gh-pages) schreiben bzw. ergänzen
#
# Im Raspberry Pi Imager (ab 2.0): App-Optionen → Content Repository → eigene URL:
#   https://soocc-crypto.github.io/kali-uconsole-cm5/rpi-imager.json
# Kommandozeile:  rpi-imager --repo https://soocc-crypto.github.io/kali-uconsole-cm5/rpi-imager.json
#
# init_format = none: Der Imager bietet keine eigenen Voreinstellungen (Benutzer, WLAN, SSH) an –
# das macht allein unsere Ersteinrichtung beim ersten Start.
#
# Aufruf:  ./build/imager.sh              neuestes Image veröffentlichen
#          ./build/imager.sh DATEI.img.xz  bestimmtes Image veröffentlichen
#
# Die Liste enthält die letzten $BEHALTEN Images (neuestes zuerst); ältere Releases bleiben
# auf GitHub, stehen aber nicht mehr im Imager.
# Voraussetzungen: gh (angemeldet: gh auth login), python3, xz. Arbeitskopie gh-pages wie repo.sh.

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PAGES="$BUILD_DIR/gh-pages"
GH_REPO="${GH_REPO:-soocc-crypto/kali-uconsole-cm5}"
PAGES_URL="https://soocc-crypto.github.io/kali-uconsole-cm5"
BEHALTEN=3
GROESSE_MAX=$((2 * 1024 * 1024 * 1024 - 1))   # GitHub Releases: Dateien unter 2 GiB

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

for b in gh python3 xz sha256sum; do command -v "$b" >/dev/null || fehler "$b fehlt"; done
gh auth status >/dev/null 2>&1 || fehler "gh ist nicht angemeldet: gh auth login"

# --- Image wählen ---------------------------------------------------------------------------
if [[ -n ${1:-} ]]; then
    img=$(readlink -f "$1")
else
    img=$(ls -1 "$BUILD_DIR"/out/image/kali-uconsole-cm5-*.img.xz 2>/dev/null | sort | tail -1 || true)
fi
[[ -n $img && -f $img ]] || fehler "Kein Image gefunden (erst ./build/image.sh)"
name=$(basename "$img")
# Zwei Varianten: kali-uconsole-cm5-DATUM (stable) und kali-uconsole-cm5-testing-DATUM
[[ $name =~ ^kali-uconsole-cm5(-testing)?-([0-9]{8})\.img\.xz$ ]] || fehler "Unerwarteter Dateiname: $name"
variante=${BASH_REMATCH[1]}        # leer oder „-testing“
datum=${BASH_REMATCH[2]}
tag="image${variante}-$datum"
basis=${img%.img.xz}

groesse=$(stat -c %s "$img")
(( groesse <= GROESSE_MAX )) || fehler "$name ist größer als 2 GiB – GitHub Releases nimmt das nicht an"

# Prüfsumme der gepackten Datei: vorhandene .sha256 von image.sh prüfen statt blind übernehmen
if [[ -f $img.sha256 ]]; then
    info "Prüfe $name.sha256"
    (cd "$(dirname "$img")" && sha256sum -c --quiet "$name.sha256") || fehler "Prüfsumme stimmt nicht: $name"
else
    (cd "$(dirname "$img")" && sha256sum "$name" > "$name.sha256")
fi
dl_sha=$(cut -d' ' -f1 "$img.sha256")

# Größe und Prüfsumme des entpackten Images (braucht der Imager für Fortschritt und Prüfung)
info "Entpacke zum Prüfen (dauert einige Minuten)"
read -r ex_sha ex_size < <(xz -dc "$img" | python3 -c '
import hashlib, sys
h = hashlib.sha256(); n = 0
while True:
    b = sys.stdin.buffer.read(1 << 20)
    if not b: break
    h.update(b); n += len(b)
print(h.hexdigest(), n)')
[[ ${#ex_sha} == 64 && ${ex_size:-0} -gt 0 ]] || fehler "Entpacken von $name fehlgeschlagen (Datei beschädigt?)"

# Datum: Bauzeit aus der .info von image.sh, sonst Dateiname
built=$(sed -n 's/^built=\(.\{10\}\).*/\1/p' "$basis.info" 2>/dev/null || true)
[[ -n $built ]] || built="${datum:0:4}-${datum:4:2}-${datum:6:2}"
kernel=$(sed -n 's/^kernel=//p' "$basis.info" 2>/dev/null || true)

# --- GitHub Release -----------------------------------------------------------------------------
url="https://github.com/$GH_REPO/releases/download/$tag/$name"
if ! gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1; then
    info "Lege Release $tag an (Vorabversion)"
    gh release create "$tag" -R "$GH_REPO" --prerelease --title "Image $built" \
        --notes "Kali uConsole CM5 – Image vom $built${kernel:+ (Kernel $kernel)}. Prüfsumme: $name.sha256" >/dev/null
fi
# Am selben Tag neu gebaut heißt gleicher Name, aber anderer Inhalt: nur überspringen, wenn
# die Prüfsumme im Release dieselbe ist – sonst passt das Image nicht zum Katalog.
sha_dort=$(gh release download "$tag" -R "$GH_REPO" -p "$name.sha256" -O - 2>/dev/null | cut -d' ' -f1 || true)
if [[ $sha_dort == "$dl_sha" ]] \
   && grep -qx "$name" <<< "$(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name')"; then
    info "$name liegt schon genau so im Release"
else
    info "Lade $name hoch ($((groesse / 1024 / 1024)) MB)"
    gh release upload "$tag" -R "$GH_REPO" --clobber "$img" "$img.sha256"
fi

# --- „latest“ je Kanal ------------------------------------------------------------------------
# Der neueste Bau eines Kanals ist das volle Release, ältere desselben Kanals werden wieder
# Vorabversion. GitHub kennt nur EINE „Latest“-Plakette – die bekommt Stable (Produktivsystem),
# Testing bleibt volles Release ohne Plakette. So liegt kein Image doppelt herum.
kanal=stable; [[ -n $variante ]] && kanal=testing
if [[ $kanal == stable ]]; then latest=true; titel="Stable"; else latest=false; titel="Testing"; fi
info "Markiere $tag als aktuelles $kanal-Image (volles Release)"
gh release edit "$tag" -R "$GH_REPO" --prerelease=false --draft=false --latest="$latest" \
    --title "Kali uConsole CM5 $titel – $built" >/dev/null
# Frühere volle Releases desselben Kanals zurück auf Vorabversion
while read -r alt; do
    [[ -z $alt || $alt == "$tag" ]] && continue
    case "$alt" in
        image-testing-*) [[ $kanal == testing ]] || continue ;;
        image-*)         [[ $kanal == stable  ]] || continue ;;
        *)               continue ;;
    esac
    info "  frühere Version $alt → Vorabversion"
    gh release edit "$alt" -R "$GH_REPO" --prerelease=true >/dev/null
done < <(gh release list -R "$GH_REPO" --limit 100 --json tagName,isPrerelease \
         -q '.[]|select(.isPrerelease==false)|.tagName')

# --- Arbeitskopie gh-pages (dieselbe wie repo.sh) -----------------------------------------------
if [[ ! -d $PAGES/.git && ! -f $PAGES/.git ]]; then
    info "Lege Arbeitskopie für gh-pages an ($PAGES)"
    git -C "$REPO_DIR" fetch -q origin gh-pages
    git -C "$REPO_DIR" worktree add -f "$PAGES" gh-pages
fi
# Immer den Stand von GitHub nehmen, sonst ginge verloren, was inzwischen freigegeben wurde
git -C "$PAGES" fetch -q origin gh-pages || fehler "Konnte gh-pages nicht holen (Netz?)"
git -C "$PAGES" reset -q --hard FETCH_HEAD
cd "$PAGES"
install -m644 "$REPO_DIR/packages/uconsole-ctl/pcb-board.png" imager-icon.png

# --- rpi-imager.json (Repository JSON V4) -------------------------------------------------------
NAME="$name" URL="$url" DATUM="$built" KERNEL="$kernel" DL_SIZE="$groesse" DL_SHA="$dl_sha" \
EX_SIZE="$ex_size" EX_SHA="$ex_sha" ICON="$PAGES_URL/imager-icon.png" BEHALTEN="$BEHALTEN" \
VARIANTE="$variante" \
python3 - <<'EOF'
import json, os
e = os.environ
datei = "rpi-imager.json"
try:
    alt = json.load(open(datei)).get("os_list", [])
except (OSError, ValueError):
    alt = []

beschreibung = ("Kali Linux für die ClockworkPi uConsole mit CM5. Ersteinrichtung beim ersten Start "
                "(Desktop, Sprache, SD oder NVMe, optional LUKS). / Kali Linux for the ClockworkPi "
                "uConsole with CM5. Setup on first boot (desktop, language, SD or NVMe, optional LUKS).")
if e["KERNEL"]:
    beschreibung += f" Kernel {e['KERNEL']}."

variante = "Testing" if e["VARIANTE"] else "Stable"
if e["VARIANTE"]:
    beschreibung += " Testing-Zweig mit dem 7er-Kernel. / Testing branch with the 7.x kernel."

neu = {
    "name": f"Kali uConsole CM5 {variante} ({e['DATUM']})",
    "description": beschreibung,
    "icon": e["ICON"],
    "website": "https://github.com/soocc-crypto/kali-uconsole-cm5",
    "url": e["URL"],
    "release_date": e["DATUM"],
    "image_download_size": int(e["DL_SIZE"]),
    "image_download_sha256": e["DL_SHA"],
    "extract_size": int(e["EX_SIZE"]),
    "extract_sha256": e["EX_SHA"],
    "devices": ["uconsole-cm5"],
    "init_format": "none",
    "architecture": "armv8",
}

# Gleiche Download-Adresse ersetzen, neuestes zuerst. Die beiden Varianten zählen
# getrennt: ein Testing-Image darf die Stable-Images nicht aus der Liste drängen.
liste = [neu] + [o for o in alt if o.get("url") != e["URL"]]
liste.sort(key=lambda o: o.get("release_date", ""), reverse=True)
behalten, gezaehlt = [], {}
for o in liste:
    art = "testing" if "-testing-" in o.get("url", "") else "stable"
    gezaehlt[art] = gezaehlt.get(art, 0) + 1
    if gezaehlt[art] <= int(e["BEHALTEN"]):
        behalten.append(o)
liste = behalten

daten = {
    "imager": {
        "latest_version": "2.0.0",
        "url": "https://www.raspberrypi.com/software/",
        "devices": [{
            "name": "ClockworkPi uConsole (CM5)",
            "tags": ["uconsole-cm5"],
            "icon": e["ICON"],
            "description": "uConsole mit Compute Module 5 / uConsole with Compute Module 5",
            "matching_type": "exclusive",
            "default": True,
            "capabilities": [],
        }],
    },
    "os_list": liste,
}
with open(datei, "w") as f:
    json.dump(daten, f, ensure_ascii=False, indent=2)
    f.write("\n")
EOF
info "rpi-imager.json: $(python3 -c 'import json; print(len(json.load(open("rpi-imager.json"))["os_list"]))') Image(s) in der Liste"

# --- hochladen: normaler Commit auf dem Fernstand, wie repo.sh. Kein --force: sonst ginge eine
# Freigabe verloren, die gerade gleichzeitig läuft.
git add -A
if git diff --cached --quiet; then
    info "Keine Änderungen"
else
    git config user.name soocc-crypto
    git config user.email soocc-crypto@users.noreply.github.com
    git commit -q -m "Imager-Katalog ($(date -u +%Y-%m-%dT%H:%MZ))"
    for versuch in 1 2 3; do
        git push -q origin HEAD:gh-pages && break
        (( versuch < 3 )) || fehler "Push nach gh-pages fehlgeschlagen"
        info "gh-pages hat sich geändert – hole den Stand und versuche es erneut"
        git fetch -q origin gh-pages
        git rebase -q FETCH_HEAD || fehler "Rebase auf gh-pages fehlgeschlagen – bitte von Hand ansehen"
    done
fi
info "Fertig. Imager-Quelle: $PAGES_URL/rpi-imager.json"
