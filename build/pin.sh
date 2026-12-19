#!/usr/bin/env bash
# pin.sh – setzt die festgenagelte Version in einem Build-Skript hoch
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Nach einem erfolgreichen Build steht im Build-Skript noch die alte Version. Dieses
# Skript trägt die neue ein, damit versionen.sh das Programm nicht weiter als „NEU“
# meldet. Welche Variable gemeint ist, steht im Build-Skript selbst (<NAME>_TAG,
# _COMMIT oder _VERSION) – hier muss für ein neues Programm nichts nachgetragen werden.
#
#   ./build/pin.sh ais-catcher v0.71               nur die Datei ändern
#   ./build/pin.sh ais-catcher v0.71 --eintragen   zusätzlich committen und pushen
#
# Rückgabe: 0 = geändert oder stand schon so, 1 = Fehler

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

skript=${1:-}; version=${2:-}; was=${3:-}
[[ -n $skript && -n $version ]] || fehler "Aufruf: $0 <skript> <version> [--eintragen]"

# Nur das, was auch ein Tag oder ein Commit sein kann – damit unten kein sed verrutscht
[[ $version =~ ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$ ]] || fehler "Unbrauchbare Version: $version"

datei="$REPO_DIR/build/${skript}.sh"
[[ -f $datei ]] || fehler "Kein Build-Skript: build/${skript}.sh"

lies_variable() { sed -n 's/^\([A-Z0-9_]*_\(TAG\|COMMIT\|VERSION\)\)="${\1:-.*/\1/p' "$datei" | head -1; }
lies_wert()     { sed -n "s/^$1=\"\${$1:-\([^}\"]*\)}\".*/\1/p" "$datei" | head -1; }

# Trägt die Version ein. Rückgabe 0 = geändert, 10 = stand schon so.
eintragen() {
    local var alt neu
    var=$(lies_variable)
    [[ -n $var ]] || fehler "build/${skript}.sh hat keine festgenagelte Version"
    alt=$(lies_wert "$var")
    [[ -n $alt ]] || fehler "$var in build/${skript}.sh nicht lesbar"
    if [[ $alt == "$version" ]]; then
        info "$skript: $var steht schon auf $version"
        return 10
    fi
    sed -i "s|^$var=\"\${$var:-$alt}\"|$var=\"\${$var:-$version}\"|" "$datei"
    neu=$(lies_wert "$var")
    [[ $neu == "$version" ]] || fehler "$var konnte nicht gesetzt werden (steht auf ${neu:-nichts})"
    info "$skript: $var $alt -> $version"
    VARIABLE=$var
    return 0
}

eintragen || { (( $? == 10 )) && exit 0; exit 1; }
[[ $was == --eintragen ]] || exit 0

# --- committen und pushen -------------------------------------------------------
cd "$REPO_DIR"
git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

festschreiben() {
    git add "build/${skript}.sh"
    git diff --cached --quiet && return 10
    git commit -q -m "$skript: $VARIABLE auf $version (gebaut)"
}

festschreiben || { (( $? == 10 )) && { info "Nichts zu committen"; exit 0; }; exit 1; }

# Mehrere Programme werden gleichzeitig gebaut und pushen gleichzeitig. Bei Gedränge
# holen wir den neuen Stand, setzen darauf auf und tragen noch einmal ein. Kein Rebase:
# die Arbeitskopie von Actions ist flach, da gibt es keinen gemeinsamen Vorfahren.
for versuch in 1 2 3 4 5; do
    if git push -q origin HEAD:main 2>/dev/null; then
        info "Eingetragen (Versuch $versuch)"
        exit 0
    fi
    sleep $(( RANDOM % 5 + 1 ))
    git fetch -q --depth=1 origin main || fehler "Konnte den neuen Stand nicht holen"
    git reset -q --hard FETCH_HEAD
    eintragen || { (( $? == 10 )) && exit 0; exit 1; }
    festschreiben || { (( $? == 10 )) && exit 0; exit 1; }
done
fehler "Konnte nicht pushen"
