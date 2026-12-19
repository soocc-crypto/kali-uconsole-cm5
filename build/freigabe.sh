#!/usr/bin/env bash
# freigabe.sh – die bei GitHub gebauten Pakete signieren und veröffentlichen
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Führt durch den ganzen Ablauf auf dem Laptop, ohne dass man sich die einzelnen
# Befehle merken muss: erst das frisch Gebaute holen und nach dev veröffentlichen,
# dann – nach dem Test auf dem Gerät – nach stable oder testing freigeben.
# Signiert wird dabei immer hier (GPG-Schlüssel bleibt auf dem Laptop).
#
#   ./build/freigabe.sh        Menü
#
# Die eigentliche Arbeit machen build/holen.sh und build/repo.sh; dieses Skript
# ruft sie nur in der richtigen Reihenfolge auf und zeigt vorher, was sich ändert.

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GH_REPO="${GH_REPO:-soocc-crypto/kali-uconsole-cm5}"
TAG=ci-bau

rot='\033[1;31m'; gruen='\033[1;32m'; blau='\033[1;34m'; gelb='\033[1;33m'; grau='\033[0;90m'; aus='\033[0m'
info()  { printf "${blau}==>${aus} %s\n" "$*"; }
ok()    { printf "${gruen}✓${aus} %s\n" "$*"; }
warn()  { printf "${gelb}!${aus} %s\n" "$*"; }
fehler(){ printf "${rot}FEHLER:${aus} %s\n" "$*" >&2; }

# Ja/Nein, Vorgabe über $2 (j oder n)
frage() {
    local vorgabe=${2:-n} hinweis antwort
    [[ $vorgabe == j ]] && hinweis="[J/n]" || hinweis="[j/N]"
    printf "%s %s " "$1" "$hinweis"
    read -r antwort </dev/tty || return 1
    antwort=${antwort:-$vorgabe}
    [[ $antwort == [jJyY]* ]]
}

# --- Vorprüfungen -----------------------------------------------------------------------
vorpruefung() {
    local fehlt=0
    command -v gh            >/dev/null || { fehler "gh fehlt (sudo apt install gh)"; fehlt=1; }
    command -v apt-ftparchive>/dev/null || { fehler "apt-ftparchive fehlt (sudo apt install apt-utils)"; fehlt=1; }
    command -v gpg           >/dev/null || { fehler "gpg fehlt"; fehlt=1; }
    (( fehlt )) && exit 1
    gh auth status >/dev/null 2>&1 || { fehler "gh ist nicht angemeldet: gh auth login"; exit 1; }
    local key=${GPG_KEY:-soocc-crypto@users.noreply.github.com}
    gpg --list-secret-keys "$key" >/dev/null 2>&1 \
        || { fehler "Kein privater GPG-Schlüssel für $key – auf dem richtigen Rechner?"; exit 1; }
}

# --- Stand lesen ------------------------------------------------------------------------
# Paketliste eines Kanals von gh-pages: je Zeile "name version"
pakete_im_kanal() {
    git -C "$REPO_DIR" show "origin/gh-pages:dists/$1/main/binary-arm64/Packages" 2>/dev/null \
        | awk '/^Package: /{p=$2} /^Version: /{print p" "$2}'
}

gh_pages_holen() {
    git -C "$REPO_DIR" fetch -q origin gh-pages 2>/dev/null || true
}

# eine Kernel-/Programmübersicht eines Kanals
kanal_zeile() {   # $1 = Kanal
    local liste kern anz
    liste=$(pakete_im_kanal "$1")
    if [[ -z $liste ]]; then printf "  %-8s ${grau}leer${aus}\n" "$1"; return; fi
    kern=$(awk '/^linux-image-[0-9]/{print $1}' <<< "$liste" | sed 's/linux-image-//; s/-uconsole$//' | sort -V | tail -1)
    anz=$(wc -l <<< "$liste")
    printf "  %-8s %3s Pakete" "$1" "$anz"
    [[ -n $kern ]] && printf "   Kernel %s" "$kern"
    printf "\n"
}

stand_anzeigen() {
    gh_pages_holen
    info "Stand der Paketquelle"
    for k in dev stable testing; do kanal_zeile "$k"; done
    echo
    # was an ci-bau wartet
    if gh release view "$TAG" -R "$GH_REPO" >/dev/null 2>&1; then
        local n
        n=$(gh release view "$TAG" -R "$GH_REPO" --json assets -q '[.assets[].name|select(endswith(".deb"))]|length' 2>/dev/null)
        info "Bei GitHub fertig gebaut (ci-bau): ${n:-0} .deb"
    else
        info "Kein ci-bau – es wurde noch nichts bei GitHub gebaut"
    fi
}

# zeigt, was eine Freigabe nach $1 ändern würde (Vergleich dev gegen Ziel)
unterschied() {   # $1 = Zielkanal
    local ziel=$1 d z
    d=$(pakete_im_kanal dev)
    z=$(pakete_im_kanal "$ziel")
    [[ -z $d ]] && { warn "dev ist leer – zuerst Punkt 1"; return 1; }
    # Kernel je Kanal unterschiedlich (lts vs 7) – beim Vergleich ausklammern
    local filter='linux-(image|headers)-(uconsole-(lts|7)|[0-9])'
    local nurziel neuer
    neuer=$(comm -23 \
        <(grep -Ev "^($filter)" <<< "$d" | sort) \
        <(grep -Ev "^($filter)" <<< "$z" | sort) | awk '{print $1" "$2}')
    if [[ -z $neuer ]]; then
        printf "  ${grau}Software in dev und %s identisch${aus}\n" "$ziel"
    else
        printf "  Diese Pakete kämen neu/aktualisiert nach %s:\n" "$ziel"
        local cnt=0
        while read -r name ver; do
            [[ -z $name ]] && continue
            printf "    ${gruen}%s${aus} %s\n" "$name" "$ver"
            (( ++cnt >= 20 )) && { printf "    ${grau}…${aus}\n"; break; }
        done <<< "$neuer"
    fi
}

# --- Aktionen ---------------------------------------------------------------------------
nach_dev() {
    echo
    info "Was bei GitHub fertig ist und noch nicht hier liegt:"
    "$REPO_DIR/build/holen.sh" --liste 2>/dev/null || { fehler "ci-bau nicht erreichbar"; return 1; }
    echo
    frage "Holen und nach dev veröffentlichen (wird signiert)?" j || { info "Übersprungen"; return 0; }
    "$REPO_DIR/build/holen.sh"      || { fehler "Holen fehlgeschlagen"; return 1; }
    "$REPO_DIR/build/repo.sh" dev   || { fehler "repo.sh dev fehlgeschlagen"; return 1; }
    echo
    ok "Nach dev veröffentlicht."
    printf "   Auf der uConsole (Kanal dev) testen:\n   ${grau}sudo apt update && sudo apt full-upgrade${aus}\n"
    printf "   Danach dieses Skript erneut starten und nach stable/testing freigeben.\n"
}

freigeben() {   # $1 = stable|testing
    local ziel=$1 kern
    [[ $ziel == stable ]] && kern="LTS-Kernel 6.18er" || kern="7er-Kernel"
    gh_pages_holen
    echo
    info "Freigabe dev → $ziel ($kern + Software)"
    unterschied "$ziel" || return 1
    echo
    warn "Nur freigeben, was du auf dem Gerät getestet hast."
    frage "Jetzt nach $ziel freigeben (wird signiert)?" n || { info "Übersprungen"; return 0; }
    "$REPO_DIR/build/repo.sh" "$ziel" || { fehler "repo.sh $ziel fehlgeschlagen"; return 1; }
    echo; ok "Nach $ziel freigegeben."
}

# --- Menü -------------------------------------------------------------------------------
vorpruefung
while true; do
    echo
    printf "${blau}── uConsole: Builds freigeben ──${aus}\n"
    stand_anzeigen
    echo
    echo "  1) Neue Builds holen und nach dev veröffentlichen"
    echo "  2) dev → stable freigeben   (getestet, LTS-Kernel)"
    echo "  3) dev → testing freigeben  (getestet, 7er-Kernel)"
    echo "  4) Stand neu anzeigen"
    echo "  5) Beenden"
    printf "Auswahl: "
    read -r wahl </dev/tty || break
    case "$wahl" in
        1) nach_dev ;;
        2) freigeben stable ;;
        3) freigeben testing ;;
        4) ;;   # Schleife zeigt den Stand ohnehin neu
        5|q|Q) break ;;
        *) warn "Bitte 1–5" ;;
    esac
done
echo "Tschüss."
