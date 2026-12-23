#!/usr/bin/env bash
# versionen.sh – prüft, ob es für die selbst gebauten Programme neuere Versionen gibt
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Liest die festgenagelten Versionen aus den Build-Skripten (<NAME>_TAG bzw. <NAME>_COMMIT)
# und vergleicht sie mit dem, was beim Hersteller liegt. Fragt nur ab, ändert nichts.
# Läuft wöchentlich in GitHub Actions und schreibt das Ergebnis als Issue.
#
#   ./build/versionen.sh            Tabelle ausgeben
#   ./build/versionen.sh --markdown Tabelle als Markdown (für das Issue)
#
# Rückgabe: 0 = alles aktuell, 1 = es gibt Neues, 2 = Fehler beim Abfragen

set -uo pipefail
export LC_ALL=C

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PAGES_URL="${PAGES_URL:-https://soocc-crypto.github.io/kali-uconsole-cm5}"
KERNEL_ORG="${KERNEL_ORG:-https://www.kernel.org/releases.json}"
KANAL="${KANAL:-dev}"            # Kanal, aus dem die eingebaute Kernelversion gelesen wird
MD=0; JSON=0
case ${1:-} in
    --markdown) MD=1 ;;
    --neu)      JSON=1 ;;   # nur die neuen, als JSON (für die Matrix in GitHub Actions)
esac

# Tags, die kein Versionsstand sind (Datums-Tags, Vorabversionen, Hilfs-Tags)
AUSSCHLUSS='^v?20[0-9][0-9][0-9.]|(^|[-.])(rc|alpha|beta|pre|preview|nightly|waived)'

neues=0; fehler=0
zeilen=()

# Die Paketliste des Kanals wird mehrfach gebraucht (Kernel, Programme ohne feste Version):
# einmal holen, dann daraus lesen.
PAKETLISTE=$(curl -fsSL --max-time 30 "$PAGES_URL/dists/$KANAL/main/binary-arm64/Packages" 2>/dev/null || true)
neu_json=()   # je Eintrag: Skriptname, Variable, neue Version

# Neuesten brauchbaren Tag eines Repos holen
neuester_tag() {
    # Ohne eigenes Muster: reine Versionsnummern, Datums- und Vorabversionen fliegen raus.
    # Mit eigenem Muster (z. B. ZephCore) gilt nur dieses.
    local repo=$1 muster=${2:-} liste
    liste=$(git ls-remote --tags --refs "$repo" 2>/dev/null | awk -F'refs/tags/' '{print $2}')
    if [[ -n $muster ]]; then
        grep -E "$muster" <<< "$liste" | sort -V | tail -1
    else
        grep -Ev "$AUSSCHLUSS" <<< "$liste" | grep -E '^v?[0-9]+(\.[0-9]+)*$' | sort -V | tail -1
    fi
}

pruefe_tag() {   # Anzeigename Skript Variable [Tag-Muster] [Präfix, das der Tag mehr hat]
    local name=$1 skript=$2 var=$3 muster=${4:-} schnitt=${5:-} repo ist soll
    local datei="$REPO_DIR/build/$skript"
    [[ -f $datei ]] || return
    repo=$(sed -n "s/^[A-Z0-9_]*_REPO=\"\${[A-Z0-9_]*:-\(https:\/\/[^}\"]*\)}\".*/\1/p" "$datei" | head -1)
    ist=$(sed -n "s/^$var=\"\${$var:-\([^}\"]*\)}\".*/\1/p" "$datei" | head -1)
    [[ -n $repo && -n $ist ]] || { zeilen+=("$name|?|?|Angaben nicht gefunden"); fehler=1; return; }
    soll=$(neuester_tag "$repo" ${muster:+"$muster"})
    # Manche tragen den Tag mit v ein, die Version im Skript steht ohne (OnAir: Tag v5.3,
    # ONAIR_VERSION=5.3). Dann hier abschneiden, sonst meldet es dauerhaft etwas Neues.
    [[ -n $schnitt && -n $soll ]] && soll=${soll#"$schnitt"}
    if [[ -z $soll ]]; then
        zeilen+=("$name|$ist|?|Abfrage fehlgeschlagen"); fehler=1
    elif [[ $soll == "$ist" ]]; then
        zeilen+=("$name|$ist|$soll|aktuell")
    else
        zeilen+=("$name|$ist|$soll|**NEU**"); neues=1
        neu_json+=("{\"skript\":\"${skript%.sh}\",\"variable\":\"$var\",\"version\":\"$soll\"}")
    fi
}

# Programme ohne festgenagelte Version: die bauen immer den neuesten Stand. „Eingebaut“ ist
# darum das, was in der Paketquelle liegt; „beim Hersteller“ die Version in der Quelldatei,
# aus der auch der Build sie nimmt. Gebaut werden sie ohne Versionsangabe, deshalb steht in
# der Bauliste eine leere Variable.
pruefe_quelle() {   # Anzeigename Skript Paketname Pfad-beim-Hersteller sed-Ausdruck
    local name=$1 skript=$2 paket=$3 pfad=$4 ausdruck=$5 ist soll
    ist=$(awk -v p="$paket" '
            /^Package: /{treffer = ($2 == p)}
            /^Version: /{if (treffer) {print $2; treffer=0}}' <<< "$PAKETLISTE" | sort -V | tail -1)
    ist=${ist%%+*}          # 3.14.1827+git20261121.9e1b6a4 -> 3.14.1827
    ist=${ist%-[0-9]*}      # 1.8.1-202612061602            -> 1.8.1
    soll=$(curl -fsSL --max-time 30 "https://raw.githubusercontent.com/$pfad" 2>/dev/null \
            | sed -n "$ausdruck" | head -1 | tr -d '[:space:]')
    if [[ -z $soll ]]; then
        zeilen+=("$name|${ist:--}|?|Abfrage fehlgeschlagen"); fehler=1
    elif [[ -z $ist ]]; then
        zeilen+=("$name|-|$soll|noch nichts veröffentlicht")
        neu_json+=("{\"skript\":\"${skript%.sh}\",\"variable\":\"\",\"version\":\"$soll\"}"); neues=1
    elif [[ $ist == "$soll" ]]; then
        zeilen+=("$name|$ist|$soll|aktuell")
    else
        zeilen+=("$name|$ist|$soll|**NEU**"); neues=1
        neu_json+=("{\"skript\":\"${skript%.sh}\",\"variable\":\"\",\"version\":\"$soll\"}")
    fi
}

pruefe_commit() {   # Anzeigename Skript Variable
    local name=$1 skript=$2 var=$3 repo ist soll
    local datei="$REPO_DIR/build/$skript"
    [[ -f $datei ]] || return
    repo=$(sed -n "s/^[A-Z0-9_]*_REPO=\"\${[A-Z0-9_]*:-\(https:\/\/[^}\"]*\)}\".*/\1/p" "$datei" | head -1)
    ist=$(sed -n "s/^$var=\"\${$var:-\([0-9a-f]*\)}\".*/\1/p" "$datei" | head -1)
    [[ -n $repo && -n $ist ]] || { zeilen+=("$name|?|?|Angaben nicht gefunden"); fehler=1; return; }
    soll=$(git ls-remote "$repo" HEAD 2>/dev/null | awk '{print $1}')
    if [[ -z $soll ]]; then
        zeilen+=("$name|${ist:0:10}|?|Abfrage fehlgeschlagen"); fehler=1
    elif [[ $soll == "$ist" ]]; then
        zeilen+=("$name|${ist:0:10}|${soll:0:10}|aktuell")
    else
        zeilen+=("$name|${ist:0:10}|${soll:0:10}|**NEU** (fester Commit)"); neues=1
        neu_json+=("{\"skript\":\"${skript%.sh}\",\"variable\":\"$var\",\"version\":\"$soll\"}")
    fi
}

# Kernel: es gibt keinen festen Tag, sondern Zweige. Verglichen wird je Zweig die
# Kernelversion, die zuletzt in die Paketquelle veröffentlicht wurde, mit der Version
# am Kopf des Zweigs (steht im Makefile). Gebaut wird der Kernel mit „Kernel bauen“,
# nicht mit „Alles Neue bauen“ – deshalb kommen die Zweige nicht in neu_json.

# Die Zweige, die der Workflow „Kernel bauen“ anbietet. Kommt dort einer dazu,
# erscheint er hier von selbst.
kernel_zweige() {
    local wf="$REPO_DIR/.github/workflows/kernel.yml" liste=""
    [[ -f $wf ]] && liste=$(sed -n 's/^ *options: *\[\(.*\)\] *$/\1/p' "$wf" | head -1 | tr -d ' ' | tr ',' ' ')
    [[ -n $liste ]] || liste=$(sed -n 's/^KERNEL_BRANCH="${KERNEL_BRANCH:-\([^}"]*\)}".*/\1/p' \
                                      "$REPO_DIR/build/kernel.sh" | head -1)
    printf '%s\n' $liste
}

pruefe_zweige() {
    local datei="$REPO_DIR/build/kernel.sh" repo roh zweig serie ist soll gepflegt
    repo=$(sed -n 's/^KERNEL_REPO="${KERNEL_REPO:-\([^}"]*\)}".*/\1/p' "$datei" | head -1)
    [[ -n $repo ]] || { zeilen+=("Kernel|?|?|Angaben nicht gefunden"); fehler=1; return; }
    roh=${repo%.git}; roh=${roh/github.com/raw.githubusercontent.com}

    # Reihen, die kernel.org noch pflegt, z. B. "7.4 7.3 6.18" (leer = Abfrage fehlgeschlagen)
    gepflegt=$(curl -fsSL --max-time 30 "$KERNEL_ORG" 2>/dev/null \
                | jq -r '.releases[] | select(.iseol | not) | .version' 2>/dev/null \
                | grep -oE '^[0-9]+\.[0-9]+' | tr '\n' ' ')

    for zweig in $(kernel_zweige); do
        serie=${zweig#rpi-}; serie=${serie%.y}
        ist=$(sed -n "s/^Package: linux-image-\(${serie//./\\.}[^ ]*\)-uconsole$/\1/p" <<< "$PAKETLISTE" \
                | sort -V | tail -1)
        # Neuer 7.x-Zweig, von dem noch nichts veröffentlicht ist: mit dem bisherigen 7er vergleichen
        [[ -z $ist && $serie == 7.* ]] \
            && ist=$(sed -n 's/^Package: linux-image-\(7\.[^ ]*\)-uconsole$/\1/p' <<< "$PAKETLISTE" | sort -V | tail -1)
        soll=$(curl -fsSL --max-time 30 "$roh/$zweig/Makefile" 2>/dev/null \
                | awk -F' *= *' '/^VERSION/{v=$2} /^PATCHLEVEL/{p=$2} /^SUBLEVEL/{print v"."p"."$2; exit}')
        if [[ -z $soll ]]; then
            zeilen+=("Kernel ($zweig)|${ist:--}|?|Abfrage fehlgeschlagen"); fehler=1
        elif [[ -n $gepflegt && " $gepflegt" != *" $serie "* ]]; then
            zeilen+=("Kernel ($zweig)|${ist:--}|$soll|**Zweig eingestellt**, bitte wechseln")
        elif [[ -z $ist ]]; then
            zeilen+=("Kernel ($zweig)|-|$soll|noch nichts veröffentlicht")
        elif [[ $ist == "$soll" ]]; then
            zeilen+=("Kernel ($zweig)|$ist|$soll|aktuell")
        else
            zeilen+=("Kernel ($zweig)|$ist|$soll|**NEU** (Kernel bauen)")
        fi
    done
}


# Hermes hat neben den Releases (vX.Y.Z) auch Datums-Tags (v2026.9.24) -> Hauptnummer max. 3-stellig
pruefe_tag    "Hermes Agent"   hermes-agent.sh HERMES_TAG   '^v[0-9]{1,3}\.[0-9]+\.[0-9]+$'
pruefe_tag    "SatDump"        satdump.sh      SATDUMP_TAG
pruefe_tag    "URH"            urh.sh          URH_TAG
pruefe_tag    "AIS-catcher"    ais-catcher.sh  AIS_TAG
# ZephCore: die Datums-Tags (vJJJJMMTT.HHMMSS) sind alt und enden im Juli 2026,
# seitdem wird nach Version getaggt (x.y.z-zephcore, gelegentlich mit Buchstabe)
pruefe_tag    "ZephCore"       zephcore.sh     ZEPHCORE_TAG '^[0-9]+\.[0-9]+\.[0-9]+[a-z]?-zephcore$'
pruefe_tag    "OnAir"          onair.sh        ONAIR_VERSION '^v[0-9]+\.[0-9]+$' v
# Diese beiden nageln keine Version fest – verglichen wird die veröffentlichte Version
# mit der Quelldatei beim Hersteller, aus der auch der Build die Version nimmt.
pruefe_commit "tar1090"        tar1090.sh      TAR1090_COMMIT
pruefe_quelle "PyGPSClient"    pygpsclient.sh  pygpsclient  \
              "semuconsulting/PyGPSClient/master/src/pygpsclient/_version.py" 's/^__version__ *= *"\(.*\)".*/\1/p'
pruefe_quelle "OpenWebRX"      openwebrx.sh    openwebrx    \
              "luarvique/openwebrx/master/owrx/version.py" 's/^_versionstring *= *"\(.*\)".*/\1/p'
pruefe_commit "SDR++Brown"     sdrpp-brown.sh  BROWN_COMMIT
pruefe_commit "Tempest-SDR"    tempest-sdr.sh  TEMPEST_COMMIT
pruefe_zweige

if (( JSON )); then
    printf '['; (IFS=,; printf '%s' "${neu_json[*]:-}"); printf ']\n'
    exit $(( neues ? 1 : 0 ))
fi

if (( MD )); then
    echo "| Programm | eingebaut | beim Hersteller | Stand |"
    echo "|---|---|---|---|"
    printf '| %s |\n' "${zeilen[@]//|/ | }"
    echo
    (( neues )) && echo "Neue Versionen vorhanden – Build anstoßen und nach \`dev\` freigeben." \
                || echo "Alles aktuell."
    (( fehler )) && echo; (( fehler )) && echo "Bei mindestens einem Programm ist die Abfrage fehlgeschlagen."
else
    printf '%-20s %-24s %-24s %s\n' Programm eingebaut Hersteller Stand
    for z in "${zeilen[@]}"; do IFS='|' read -r a b c d <<< "$z"; printf '%-20s %-24s %-24s %s\n' "$a" "$b" "$c" "${d//\*/}"; done
fi

(( fehler )) && exit 2
exit $(( neues ? 1 : 0 ))
