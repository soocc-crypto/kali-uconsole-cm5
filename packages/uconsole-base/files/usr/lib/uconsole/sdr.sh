# /usr/lib/uconsole/sdr.sh – gemeinsame Bausteine für Programme am RTL-SDR des AIO-Boards
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Der RTL-SDR kann immer nur von einem Programm benutzt werden. Jedes Programm hält den
# SDR-Strom über einen eigenen Dienst (uconsole-sdr@<name>.service bzw. uconsole-aprs.service,
# beide Requires=uconsole-sdr-power.service). Diese Datei wird von den Startern eingebunden:
#
#   . /usr/lib/uconsole/sdr.sh
#   sdr_starten sdrpp "SDR++" || exit 1     # prüft Belegung, Strom an, wartet auf den Stick
#   … Programm …
#   sdr_stoppen sdrpp                        # Strom aus (nur wenn sdr_starten ihn eingeschaltet hat)
#
# Neue SDR-Programme: Kennung + Anzeigename in SDR_NAMEN eintragen.

# Anzeigenamen der Programme (Kennung → Name), für Hinweise „belegt durch …“
declare -gA SDR_NAMEN=(
    [aprs]="APRS (Xastir)"
    [dab]="DAB+-Radio (welle.io)"
    [sdrpp]="SDR++"
    [adsb]="Flugradar (readsb)"
    [rtl433]="Funksensoren (rtl_433)"
    [gqrx]="GQRX"
    [urh]="Universal Radio Hacker"
    [onair]="OnAir"
)
SDR_GESTARTET=0

# Text auf Deutsch oder Englisch – je nach Sprache der Sitzung
sdr_t() { case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in de*) printf '%s' "$1" ;; *) printf '%s' "$2" ;; esac; }

# Hinweis im Terminal und als Desktop-Meldung: $1 = Titel, $2 = Text, $3 = Symbol
sdr_meldung() {
    echo "$1: $2" >&2
    command -v notify-send >/dev/null && notify-send -i "${3:-dialog-warning}" "$1" "$2"
    return 0
}

# Wer benutzt den SDR gerade? Gibt die Kennung aus (leer = frei). $1 = eigene Kennung (wird ignoriert)
sdr_belegt_durch() {
    local eigen=${1:-} u k
    if [[ $eigen != aprs ]] && systemctl -q is-active uconsole-aprs.service 2>/dev/null; then
        echo aprs; return 0
    fi
    while read -r u; do
        k=${u#uconsole-sdr@}; k=${k%.service}
        [[ -n $k && $k != "$eigen" ]] && { echo "$k"; return 0; }
    done < <(systemctl list-units --state=active --no-legend --plain 'uconsole-sdr@*.service' 2>/dev/null | awk '{print $1}')
    # Strom an, aber kein bekanntes Programm (z. B. von Hand per uconsole-ctl oder ein älterer Starter)
    if systemctl -q is-active uconsole-sdr-power.service 2>/dev/null \
       && ! systemctl -q is-active "uconsole-sdr@$eigen.service" 2>/dev/null \
       && ! systemctl -q is-active uconsole-aprs.service 2>/dev/null; then
        echo unbekannt; return 0
    fi
    return 1
}

sdr_name() { [[ $1 == unbekannt ]] && sdr_t "einem anderen Programm" "another program" || printf '%s' "${SDR_NAMEN[$1]:-$1}"; }

# RTL2832U am USB? (Realtek 0bda:2832 bzw. 0bda:2838)
sdr_da() {
    local d
    for d in /sys/bus/usb/devices/*; do
        [[ -r $d/idVendor && $(<"$d/idVendor") == 0bda ]] || continue
        [[ $(<"$d/idProduct") == 283[28] ]] && return 0
    done
    return 1
}

# SDR für Programm $1 (Kennung) belegen; $2 = Anzeigename für Meldungen. Rückgabe 1 = belegt/Fehler
sdr_starten() {
    local kennung=$1 titel=${2:-$1} wer
    SDR_GESTARTET=0
    if wer=$(sdr_belegt_durch "$kennung"); then
        sdr_meldung "$titel" "$(sdr_t "Der RTL-SDR wird gerade von $(sdr_name "$wer") benutzt. Erst dieses Programm schließen." \
                                     "The RTL-SDR is in use by $(sdr_name "$wer"). Close that program first.")"
        return 1
    fi
    if ! systemctl -q is-active "uconsole-sdr@$kennung.service"; then
        if ! systemctl start "uconsole-sdr@$kennung.service"; then
            sdr_meldung "$titel" "$(sdr_t "Der RTL-SDR konnte nicht eingeschaltet werden (journalctl -u uconsole-sdr@$kennung)." \
                                         "The RTL-SDR could not be switched on (journalctl -u uconsole-sdr@$kennung).")" dialog-error
            return 1
        fi
        SDR_GESTARTET=1
    fi
    # Der Stick braucht nach dem Einschalten einige Sekunden, bis er am USB erscheint;
    # viele Programme suchen nur beim Start nach einem Gerät (max. 15 s warten).
    local _
    for _ in $(seq 30); do sdr_da && break; sleep 0.5; done
    if sdr_da; then
        # frisch eingeschaltet: noch kurz Zeit geben, bis er sich öffnen lässt
        (( SDR_GESTARTET )) && sleep 2
    else
        sdr_meldung "$titel" "$(sdr_t "Der RTL-SDR ist nicht am USB erschienen – das Programm startet ohne Empfänger." \
                                     "The RTL-SDR did not appear on USB – the program starts without a receiver.")"
    fi
    return 0
}

# SDR für Programm $1 wieder freigeben (nur, wenn sdr_starten ihn eingeschaltet hat)
sdr_stoppen() {
    (( SDR_GESTARTET )) && systemctl stop "uconsole-sdr@$1.service"
    SDR_GESTARTET=0
    return 0
}
