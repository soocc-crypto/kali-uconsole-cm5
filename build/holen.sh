#!/usr/bin/env bash
# holen.sh – holt die von GitHub Actions gebauten Pakete auf den Freigabe-Rechner
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Actions baut (Kernel, Software) und hängt die .debs an das Vorab-Release „ci-bau“.
# Dieses Skript lädt sie herunter und legt sie in die Ordner, aus denen repo.sh liest.
# Signiert und veröffentlicht wird nur hier – der GPG-Schlüssel liegt nie bei GitHub.
#
#   ./build/holen.sh            alles holen, was neuer ist als das, was schon da liegt
#   ./build/holen.sh hermes     nur Dateien, deren Name das Wort enthält
#   ./build/holen.sh --liste    nur anzeigen, was bereitliegt
#
# Danach wie gewohnt: ./build/repo.sh dev
# Voraussetzung: gh (angemeldet).

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
GH_REPO="${GH_REPO:-soocc-crypto/kali-uconsole-cm5}"
TAG=ci-bau
GROSS_TAG=large-dev          # große Pakete (hermes-agent, onair) liegen hier, nicht in ci-bau
OUT="$BUILD_DIR/out"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

command -v gh >/dev/null || fehler "gh fehlt"
gh auth status >/dev/null 2>&1 || fehler "gh ist nicht angemeldet: gh auth login"
gh release view "$TAG" -R "$GH_REPO" >/dev/null 2>&1 || fehler "Kein Release $TAG – hat Actions schon gebaut?"

# Welcher Raspberry-Pi-Zweig zu welchem Kanal gehört, steht in kernel.sh
kernel_zweig() { sed -n "s/^KERNEL_$1=//p" "$(dirname "${BASH_SOURCE[0]}")/kernel.sh"; }

# Welche Datei gehört in welchen Ordner (repo.sh liest genau diese)
ordner_fuer() {
    case $1 in
        linux-image-*-uconsole_*|linux-headers-*-uconsole_*)
            local serie; serie=$(sed -E 's/^linux-(image|headers)-([0-9]+\.[0-9]+).*/\2/' <<< "$1")
            case "rpi-$serie.y" in
                "$(kernel_zweig STABLE)")       echo kernel ;;
                "$(kernel_zweig TESTING)")      echo kernel-7 ;;
                "$(kernel_zweig EXPERIMENTAL)") echo kernel-experimental ;;
                rpi-6.*)                        echo kernel ;;      # ältere Reihen
                *)                              echo kernel-7 ;;
            esac ;;
        uconsole-*|linux-image-uconsole-*|linux-headers-uconsole-*) echo packages ;;
        hermes-agent_*)     echo hermes-agent ;;
        zephcore_*)         echo zephcore ;;
        rnode-nomu_*)       echo rnode-nomu ;;
        reticulum_*)        echo reticulum ;;
        meshchatx_*)        echo meshchatx ;;
        sdrpp-brown_*)      echo sdrpp-brown ;;
        tar1090_*)          echo tar1090 ;;
        pygpsclient_*)      echo pygpsclient ;;
        onair_*)            echo onair ;;
        urh_*)              echo urh ;;
        ais-catcher_*)      echo ais-catcher ;;
        satdump_*)          echo satdump ;;
        tempest-sdr_*)      echo tempest-sdr ;;
        artex_*)            echo artex ;;
        sdrangel-wisdom_*)  echo sdrangel-wisdom ;;
        # unveränderte Pakete von Raspberry Pi und Meshtastic (thirdparty.sh)
        meshtasticd_*|rpi-eeprom*|rpieepromab*|raspi-utils*|raspinfo_*|libdtovl*|libgpiolib*|kms++*|libkms++*)
                            echo thirdparty ;;
        # die OpenWebRX-Kette: alles, was zu ihr gehört
        csdr*|libcsdr*|pycsdr*|python3-csdr*|nmux*|owrx*|libowrx*|*-connector_*|js8py*|python3-js8py*|codecserver*|libcodecserver*|digiham*|libdigiham*|pydigiham*|python3-digiham*|redsea*|libacars*|acarsdec*|dumpvdl2*|dumphfdl*|dump978*|nrsc5*|multimon-ng*|openwebrx*)
                            echo openwebrx ;;
        *)                  echo "" ;;
    esac
}

# .deb aus ci-bau UND aus large-dev sammeln. Die großen Pakete (hermes-agent, onair) werden
# nicht jedes Mal neu gebaut; damit repo.sh sie nicht aus der großen Quelle entfernt, holen wir
# sie aus large-dev mit – außer sie liegen ohnehin frisch in ci-bau (das hat Vorrang).
quellen=("$TAG")
if command -v gh >/dev/null && gh release view "$GROSS_TAG" -R "$GH_REPO" >/dev/null 2>&1; then
    quellen+=("$GROSS_TAG")
fi
declare -A quelle_von=()
dateien=()
for tag in "${quellen[@]}"; do
    while IFS= read -r name; do
        [[ -n $name ]] || continue
        [[ -n ${quelle_von[$name]:-} ]] && continue   # ci-bau hat Vorrang (neuerer Build)
        quelle_von[$name]="$tag"
        dateien+=("$name")
    done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' | grep '\.deb$' || true)
done
(( ${#dateien[@]} )) || fehler "Keine Pakete in $TAG oder $GROSS_TAG"

if [[ ${1:-} == --liste ]]; then
    for d in "${dateien[@]}"; do printf '%-60s (%s) -> out/%s\n' "$d" "${quelle_von[$d]}" "$(ordner_fuer "$d")"; done
    exit 0
fi

filter=${1:-}
geholt=0; da=0; unklar=()
for d in "${dateien[@]}"; do
    [[ -n $filter && $d != *"$filter"* ]] && continue
    ziel=$(ordner_fuer "$d")
    if [[ -z $ziel ]]; then unklar+=("$d"); continue; fi
    lokal=${d//TILDE/\~}          # „~“ verträgt GitHub nicht, siehe thirdparty.sh
    if [[ -f $OUT/$ziel/$lokal ]]; then da=$((da+1)); continue; fi
    mkdir -p "$OUT/$ziel"
    info "hole $d -> out/$ziel (aus ${quelle_von[$d]})"
    gh release download "${quelle_von[$d]}" -R "$GH_REPO" -p "$d" -D "$OUT/$ziel" --clobber
    [[ $lokal == "$d" ]] || mv "$OUT/$ziel/$d" "$OUT/$ziel/$lokal"
    geholt=$((geholt+1))
done

(( da )) && info "$da Paket(e) lagen schon da"
if (( ${#unklar[@]} )); then
    printf '\033[1;33mOhne Zuordnung (bitte von Hand einsortieren):\033[0m\n'
    printf '  %s\n' "${unklar[@]}"
fi
if (( geholt )); then
    info "$geholt Paket(e) geholt. Weiter mit: ./build/repo.sh dev"
else
    info "Nichts Neues."
fi
