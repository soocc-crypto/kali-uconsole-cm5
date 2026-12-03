# battery.sh – Akkukapazität der uConsole lesen und setzen (zum Einbinden mit „.“)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Die Kapazität steht als Overlay-Parameter in der config.txt:
#   dtoverlay=clockworkpi-uconsole-cm5,batt_uah=<µAh gesamt>
# Ohne Parameter gilt der Standard des Overlays (2 × 3350 mAh = 6700 mAh).
# Die uConsole hat 2 Zellen (parallel) – abgefragt wird die Angabe auf einer Zelle.
# Wirksam nach dem nächsten Neustart.

AKKU_ZELLEN=2
AKKU_STANDARD_MAH=3350          # je Zelle, Standard im Overlay
AKKU_MIN_MAH=1000
AKKU_MAX_MAH=6000
AKKU_CONFIG=${AKKU_CONFIG:-/boot/firmware/config.txt}

# mAh je Zelle aus der config.txt, leer = Standard des Overlays
akku_lesen() {
    local uah
    uah=$(sed -n 's/^[[:space:]]*dtoverlay=clockworkpi-uconsole-cm5,.*batt_uah=\([0-9]*\).*/\1/p' "$AKKU_CONFIG" 2>/dev/null | head -1)
    [ -n "$uah" ] && echo $(( uah / 1000 / AKKU_ZELLEN ))
}

# Gültige Eingabe? (ganze Zahl im erlaubten Bereich)
akku_gueltig() {
    [[ $1 =~ ^[0-9]+$ ]] && [ "$1" -ge "$AKKU_MIN_MAH" ] && [ "$1" -le "$AKKU_MAX_MAH" ]
}

# $1 = mAh je Zelle oder „standard“. Ändert config.txt und, falls ein Probestart wartet, tryboot.txt.
akku_setzen() {
    local wert=$1 datei zeile
    if [ "$wert" != standard ]; then
        akku_gueltig "$wert" || return 1
    fi
    for datei in "$AKKU_CONFIG" "$(dirname "$AKKU_CONFIG")/tryboot.txt"; do
        [ -f "$datei" ] || continue
        grep -q '^[[:space:]]*dtoverlay=clockworkpi-uconsole-cm5' "$datei" || continue
        # vorhandenen Parameter entfernen, dann ggf. neu anhängen
        sed -i -E '/^[[:space:]]*dtoverlay=clockworkpi-uconsole-cm5/ s/,batt_uah=[0-9]*//' "$datei"
        if [ "$wert" != standard ]; then
            zeile="batt_uah=$(( wert * AKKU_ZELLEN * 1000 ))"
            sed -i -E "/^[[:space:]]*dtoverlay=clockworkpi-uconsole-cm5/ s/\$/,$zeile/" "$datei"
        fi
    done
    sync
}
