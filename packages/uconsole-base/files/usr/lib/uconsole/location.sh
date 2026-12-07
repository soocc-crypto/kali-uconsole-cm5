# /usr/lib/uconsole/location.sh – gemeinsamer Standort der uConsole (GPS zuerst, Heimat als Rückfall)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Ein Standort für alle Programme, die eine Position brauchen (Flugradar, gpredict …).
# Reihenfolge: aktueller GPS-Fix (gpsd), sonst die in uconsole-config gesetzte Heimatposition.
# Einbinden:  . /usr/lib/uconsole/location.sh
#   pos=$(standort_holen 8) && set -- --lat "${pos% *}" --lon "${pos#* }"
#
# Die Heimatposition steht in /etc/uconsole/location (LAT=/LON= in Dezimalgrad).

UCONSOLE_LOCATION="${UCONSOLE_LOCATION:-/etc/uconsole/location}"

# Zahl mit optionalem Vorzeichen und Dezimalstellen?
standort_zahl() { case $1 in ''|*[!0-9.+-]*) return 1 ;; *) return 0 ;; esac; }

# Heimatposition lesen → „LAT LON“ (Rückgabe 1 = nicht gesetzt)
standort_heim() {
    [ -r "$UCONSOLE_LOCATION" ] || return 1
    local LAT='' LON=''
    . "$UCONSOLE_LOCATION" 2>/dev/null
    [ -n "$LAT" ] && [ -n "$LON" ] && standort_zahl "$LAT" && standort_zahl "$LON" || return 1
    printf '%s %s\n' "$LAT" "$LON"
}

# Standort ermitteln: erst GPS (bis $1 Sekunden, Standard 8), sonst Heimat. „LAT LON“ oder leer (1).
standort_holen() {
    local to=${1:-8} pos=''
    if [ -x /usr/lib/uconsole-gps/gpsd-client ]; then
        pos=$(/usr/lib/uconsole-gps/gpsd-client position "$to" 2>/dev/null) || pos=''
    fi
    if [ -n "$pos" ]; then printf '%s\n' "$pos"; return 0; fi
    standort_heim
}

# Heimatposition setzen (root): standort_heim_setzen LAT LON
standort_heim_setzen() {
    standort_zahl "$1" && standort_zahl "$2" || return 1
    mkdir -p "$(dirname "$UCONSOLE_LOCATION")"
    printf '# Heimatstandort der uConsole (Dezimalgrad, von uconsole-config gesetzt)\nLAT=%s\nLON=%s\n' "$1" "$2" > "$UCONSOLE_LOCATION"
}

# Heimatposition löschen (root)
standort_heim_loeschen() {
    mkdir -p "$(dirname "$UCONSOLE_LOCATION")"
    printf '# Heimatstandort der uConsole (Dezimalgrad, von uconsole-config gesetzt)\nLAT=\nLON=\n' > "$UCONSOLE_LOCATION"
}
