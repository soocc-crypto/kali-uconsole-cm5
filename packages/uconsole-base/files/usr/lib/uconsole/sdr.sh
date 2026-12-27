# /usr/lib/uconsole/sdr.sh – gemeinsame Bausteine für Programme am RTL-SDR des AIO-Boards
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Der RTL-SDR kann immer nur von EINEM Programm benutzt werden. Die Verriegelung läuft über
# eine echte Dateisperre (flock auf /run/uconsole-sdr.lock): wer sie hält, hat den SDR – egal
# ob ein anderes Programm oder dasselbe zweimal. Zusätzlich hält jedes Programm den SDR-Strom
# über einen Dienst (uconsole-sdr@<name>.service bzw. uconsole-aprs.service). Diese Datei wird
# von den Startern eingebunden:
#
#   . /usr/lib/uconsole/sdr.sh
#   sdr_starten sdrpp "SDR++" || exit 1     # Sperre holen, Strom an, auf den Stick warten
#   … Programm …
#   sdr_stoppen sdrpp                        # Strom aus + Sperre frei (nur was sdr_starten tat)
#
# Die Sperre wird vom Starter-Prozess gehalten (Dateikennung 9). Stürzt er ab, gibt der Kernel
# sie von selbst frei. Neue SDR-Programme: Kennung + Anzeigename in SDR_NAMEN eintragen.

SDR_LOCK=/run/uconsole-sdr.lock
SDR_HAELT_LOCK=0        # hält dieser Starter die Sperre gerade? (Dateikennung 9)
SDR_BELEGT=             # nach sdr_lock_nehmen: Kennung des Belegenden, falls belegt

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
    [ais]="Schiffsradar (AIS-catcher)"
    [acars]="ACARS (acarsdec)"
    [vdl2]="VDL2 (dumpvdl2)"
    [sdrangel]="SDRangel"
    [wmbus]="wM-Bus-Zähler (wmbusmeters)"
    [satdump]="SatDump"
    [tempest]="Tempest-SDR"
    [openwebrx]="OpenWebRX"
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

# Kennung des aktuellen Sperr-Halters (leer, wenn keiner eingetragen ist)
sdr_owner() {
    local w=
    [[ -r $SDR_LOCK ]] && IFS= read -r w < "$SDR_LOCK" 2>/dev/null
    printf '%s' "$w"
}

# Sperre für Programm $1 (Kennung) exklusiv holen. Rückgabe 0 = geholt, 1 = belegt.
# Bei Erfolg bleibt die Dateikennung 9 offen (Sperre gehalten) bis sdr_lock_geben.
# Bei „belegt“ steht der Belegende in $SDR_BELEGT.
sdr_lock_nehmen() {
    local kennung=$1
    SDR_BELEGT=
    # <> öffnet ohne zu leeren (sonst würde ein zweiter Starter den Halter-Namen löschen)
    # Klammern: „exec … 2>/dev/null“ allein würde alle Fehlermeldungen des Programms verschlucken
    { exec 9<>"$SDR_LOCK"; } 2>/dev/null || return 0   # Datei nicht da/öffenbar → ohne Sperre weiter
    if flock -n 9; then
        printf '%s\n' "$kennung" > "$SDR_LOCK" 2>/dev/null
        SDR_HAELT_LOCK=1
        return 0
    fi
    SDR_BELEGT=$(sdr_owner); [[ -n $SDR_BELEGT ]] || SDR_BELEGT=unbekannt
    { exec 9>&-; } 2>/dev/null
    return 1
}

# Sperre wieder freigeben (nur wenn dieser Starter sie hält)
sdr_lock_geben() {
    (( SDR_HAELT_LOCK )) || return 0
    flock -u 9 2>/dev/null
    { exec 9>&-; } 2>/dev/null
    SDR_HAELT_LOCK=0
    return 0
}

# Wer benutzt den SDR gerade? Gibt die Kennung aus (leer/Rückgabe 1 = frei).
# $1 = eigene Kennung (nur noch für Aufrufer, die vor dem Start fragen; wird nicht ausgenommen,
# damit auch ein zweiter Start desselben Programms als „belegt“ erkannt wird).
sdr_belegt_durch() {
    local w
    { exec 8<>"$SDR_LOCK"; } 2>/dev/null || return 1   # keine Sperrdatei → als frei behandeln
    if flock -n 8; then
        flock -u 8; exec 8>&-; return 1           # Sperre frei zu holen → SDR frei
    fi
    { exec 8>&-; } 2>/dev/null
    w=$(sdr_owner); [[ -n $w ]] || w=unbekannt
    echo "$w"; return 0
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
    local kennung=$1 titel=${2:-$1}
    SDR_GESTARTET=0
    if ! sdr_lock_nehmen "$kennung"; then
        sdr_meldung "$titel" "$(sdr_t "Der RTL-SDR wird gerade von $(sdr_name "$SDR_BELEGT") benutzt. Erst dieses Programm schließen." \
                                     "The RTL-SDR is in use by $(sdr_name "$SDR_BELEGT"). Close that program first.")"
        return 1
    fi
    if ! systemctl -q is-active "uconsole-sdr@$kennung.service"; then
        if ! systemctl start "uconsole-sdr@$kennung.service"; then
            sdr_meldung "$titel" "$(sdr_t "Der RTL-SDR konnte nicht eingeschaltet werden (journalctl -u uconsole-sdr@$kennung)." \
                                         "The RTL-SDR could not be switched on (journalctl -u uconsole-sdr@$kennung).")" dialog-error
            sdr_lock_geben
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

# Dienst(e) sicher stoppen. Beim Abmelden beendet systemd alle Prozesse des Starters und trifft
# dabei oft auch das gerade gestartete „systemctl stop“ – der SDR bliebe an. Darum wiederholen.
sdr_dienst_stoppen() {
    local _
    for _ in 1 2 3 4 5; do
        systemctl stop "$@" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}

# SDR für Programm $1 wieder freigeben: Strom aus (nur wenn sdr_starten ihn einschaltete) + Sperre frei
sdr_stoppen() {
    (( SDR_GESTARTET )) && sdr_dienst_stoppen "uconsole-sdr@$1.service"
    SDR_GESTARTET=0
    sdr_lock_geben
    return 0
}
