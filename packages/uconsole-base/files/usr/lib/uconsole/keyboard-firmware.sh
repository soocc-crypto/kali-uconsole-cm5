# keyboard-firmware.sh – Tastatur-Firmware der uConsole aufspielen (zum Einbinden mit „.“)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Die uConsole-Tastatur ist ein eigener STM32-Controller mit Maple-Bootloader (LeafLabs).
# Im Normalbetrieb meldet sie sich als 1eaf:0024 und stellt /dev/ttyACM0 bereit, im
# Bootloader als 1eaf:0003. Geschrieben wird mit dfu-util (sauber lizenziert, aus Debian);
# den Sprung in den Bootloader löst ein kurzer 1200-Baud-Reset auf ttyACM0 aus – dasselbe,
# was das Arduino-Werkzeug maple_upload macht.
#
# Die Firmware-DATEI liegt NICHT in diesem Paket (Lizenz von ClockworkPi ist unklar). Der
# Nutzer legt eine *.bin in den Ordner unten und bestimmt eine davon als Reserve (bekannt
# gut). Ein echter Probestart wie beim Kernel ist nicht möglich – der Tastatur-Chip hat nur
# einen Firmware-Platz und kann sich nicht selbst zurückrollen. Stattdessen: nach dem
# Aufspielen prüft ein Mensch per Tastendruck; kommt keine Taste, wird die Reserve
# automatisch zurückgespielt (siehe kbdfw_tasten_test).

KBDFW_DIR=/var/lib/uconsole/keyboard-firmware   # hierhin legt der Nutzer seine *.bin
KBDFW_TTY=/dev/ttyACM0
KBDFW_DFU_ID=1eaf:0003                           # Bootloader (Maple/stm32duino)
KBDFW_MIN=1024                                   # Plausibilitätsgrenzen der Dateigröße
KBDFW_MAX=262144
[ -r /etc/uconsole/keyboard-firmware.conf ] && . /etc/uconsole/keyboard-firmware.conf

# Meldungen in der Sprache des Aufrufers (uconsole-config setzt LANG)
kbdfw_t() { case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in de*) printf '%s\n' "$1" ;; *) printf '%s\n' "$2" ;; esac; }

KBDFW_RESERVE="$KBDFW_DIR/.reserve.bin"          # versteckt → taucht nicht in der *.bin-Liste auf
KBDFW_RESERVE_NAME="$KBDFW_DIR/.reserve.name"

# Ordner (anlegen, falls er fehlt) ausgeben
kbdfw_verzeichnis() { mkdir -p "$KBDFW_DIR" 2>/dev/null; printf '%s' "$KBDFW_DIR"; }

# Namen der abgelegten *.bin, eine je Zeile (ohne die versteckte Reserve)
kbdfw_dateien() {
    local f
    for f in "$KBDFW_DIR"/*.bin; do [ -e "$f" ] && basename "$f"; done
}

# Reserve
kbdfw_reserve_pfad() { printf '%s' "$KBDFW_RESERVE"; }
kbdfw_reserve_vorhanden() { [ -s "$KBDFW_RESERVE" ]; }
kbdfw_reserve_name() { [ -s "$KBDFW_RESERVE_NAME" ] && cat "$KBDFW_RESERVE_NAME"; }
kbdfw_reserve_setzen() {   # $1 = Pfad zu einer *.bin → als Reserve merken
    local bin=$1
    [ -s "$bin" ] || return 1
    mkdir -p "$KBDFW_DIR"
    cp "$bin" "$KBDFW_RESERVE" || return 1
    basename "$bin" > "$KBDFW_RESERVE_NAME"
}

# Hängt die Tastatur gerade im Bootloader?
kbdfw_in_bootloader() { lsusb 2>/dev/null | grep -qi "$KBDFW_DFU_ID"; }

# Zustand: bootloader | normal | unbekannt
kbdfw_status() {
    if kbdfw_in_bootloader; then echo bootloader
    elif lsusb 2>/dev/null | grep -qi '1eaf:0024' || [ -e "$KBDFW_TTY" ]; then echo normal
    else echo unbekannt; fi
}

# sysfs-Pfad des Tastatur-USB-Geräts (LeafLabs 1eaf oder Produktname), leer wenn nicht da
kbdfw_usb_sys() {
    local d v p
    for d in /sys/bus/usb/devices/*; do
        [ -r "$d/idVendor" ] || continue
        v=$(cat "$d/idVendor" 2>/dev/null); p=$(cat "$d/product" 2>/dev/null)
        if [ "$v" = 1eaf ] || [[ ${p,,} == *uconsole* || ${p,,} == *clockwork* ]]; then
            printf '%s' "$d"; return 0
        fi
    done
    return 1
}

# Welche Firmware läuft wohl: stock | qmk | bootloader | none
# Erkennung an der seriellen Schnittstelle: nur die Original-Firmware stellt ttyACM0 bereit.
kbdfw_art() {
    kbdfw_in_bootloader && { echo bootloader; return; }
    local d; d=$(kbdfw_usb_sys) || { echo none; return; }
    if [ -e "$KBDFW_TTY" ] || compgen -G "$d/*/tty*" >/dev/null 2>&1; then echo stock; else echo qmk; fi
}

# USB-Kennung der Tastatur als eine Zeile (sprachneutral), leer wenn nicht gefunden
kbdfw_usb_text() {
    local d; d=$(kbdfw_usb_sys) || return 1
    printf 'USB %s:%s · %s · %s · v%s' \
        "$(cat "$d/idVendor" 2>/dev/null)" "$(cat "$d/idProduct" 2>/dev/null)" \
        "$(cat "$d/manufacturer" 2>/dev/null || echo '?')" \
        "$(cat "$d/product" 2>/dev/null || echo '?')" \
        "$(cat "$d/version" 2>/dev/null | xargs)"
}

# 1200-Baud-Touch: Port kurz mit 1200 Baud öffnen und DTR fallen lassen → Sprung in den Bootloader
kbdfw_reset_1200() {
    [ -e "$KBDFW_TTY" ] || return 1
    if command -v python3 >/dev/null 2>&1 && python3 -c 'import serial' >/dev/null 2>&1; then
        python3 - "$KBDFW_TTY" <<'PY' 2>/dev/null
import sys, time, serial
p = serial.Serial(sys.argv[1], 1200)
p.dtr = False
time.sleep(0.3)
p.close()
PY
    else
        stty -F "$KBDFW_TTY" 1200 2>/dev/null
        ( exec 3<>"$KBDFW_TTY" ) 2>/dev/null   # kurz öffnen und wieder schließen
        sleep 0.3
    fi
    return 0
}

# $1 = Pfad zur *.bin. Prüft, bringt die Tastatur in den Bootloader und schreibt mit dfu-util.
kbdfw_flashen() {
    local bin=$1 groesse i
    [ -f "$bin" ] || { kbdfw_t "Datei nicht gefunden: $bin" "File not found: $bin" >&2; return 1; }
    groesse=$(stat -c %s "$bin" 2>/dev/null || echo 0)
    if [ "$groesse" -lt "$KBDFW_MIN" ] || [ "$groesse" -gt "$KBDFW_MAX" ]; then
        kbdfw_t "Die Datei wirkt nicht wie eine Tastatur-Firmware (${groesse} Bytes)." \
                "The file does not look like a keyboard firmware (${groesse} bytes)." >&2
        return 1
    fi
    command -v dfu-util >/dev/null 2>&1 || { kbdfw_t "dfu-util fehlt (sudo apt install dfu-util)." "dfu-util is missing (sudo apt install dfu-util)." >&2; return 1; }
    if ! kbdfw_in_bootloader; then
        kbdfw_t "Tastatur in den Bootloader versetzen …" "Putting the keyboard into the bootloader …"
        kbdfw_reset_1200
        for i in $(seq 20); do kbdfw_in_bootloader && break; sleep 0.5; done
    fi
    if ! kbdfw_in_bootloader; then
        # Keine serielle Schnittstelle (z. B. QMK läuft) → automatischer Reset geht nicht
        kbdfw_t "Automatischer Sprung in den Bootloader ging nicht (keine serielle Schnittstelle – QMK?)." \
                "Automatic jump into the bootloader failed (no serial port – QMK?)."
        kbdfw_t "Falls eine QMK-Firmware läuft: die Tastatur jetzt von Hand in den Bootloader bringen" \
                "If a QMK firmware is running: put the keyboard into the bootloader by hand now"
        kbdfw_t "(Reset-/Bootloader-Tastenkombi deiner QMK-Belegung). Warte bis zu 30 s …" \
                "(reset/bootloader key combo of your QMK keymap). Waiting up to 30 s …"
        for i in $(seq 60); do kbdfw_in_bootloader && break; sleep 0.5; done
    fi
    if ! kbdfw_in_bootloader; then
        kbdfw_t "Die Tastatur ist nicht im Bootloader (USB-ID $KBDFW_DFU_ID nicht gefunden)." \
                "The keyboard is not in the bootloader (USB ID $KBDFW_DFU_ID not found)." >&2
        kbdfw_t "Es wurde nichts geschrieben. Nach einem Neustart erneut versuchen." \
                "Nothing was written. Try again after a reboot." >&2
        return 1
    fi
    kbdfw_t "Schreibe $bin …" "Writing $bin …"
    dfu-util -d "$KBDFW_DFU_ID" -a 2 -D "$bin" -R
}

# Wartet, bis die Tastatur nach dem Flashen wieder da ist, und meldet, ob eine Taste
# gedrückt wird. 0 = Taste erkannt (Tastatur geht), 1 = nichts/kam nicht zurück, 2 = kein python3.
# $1 = Gesamtzeit in Sekunden (Standard 40).
kbdfw_tasten_test() {
    local timeout=${1:-40}
    command -v python3 >/dev/null 2>&1 || return 2
    python3 - "$timeout" <<'PY'
import sys, os, re, struct, select, fcntl, time
timeout = float(sys.argv[1])
EV_KEY = 1
EVIOCGRAB = 0x40044590
ende = time.time() + timeout
finde_bis = time.time() + min(15.0, timeout)   # so lange auf die Rückkehr der Tastatur warten

def finde_event():
    try:
        blocks = open('/proc/bus/input/devices').read().split('\n\n')
    except OSError:
        return None
    for b in blocks:
        if re.search(r'Name=.*(uconsole|clockwork)', b, re.I):
            m = re.search(r'Handlers=.*\b(event\d+)', b)
            if m:
                return '/dev/input/' + m.group(1)
    return None

ev = None
while time.time() < finde_bis:
    ev = finde_event()
    if ev and os.path.exists(ev):
        break
    time.sleep(0.5)
if not ev or not os.path.exists(ev):
    sys.exit(1)   # Tastatur kam nicht zurück → harter Fehler

try:
    fd = os.open(ev, os.O_RDONLY | os.O_NONBLOCK)
except OSError:
    sys.exit(1)
try:
    fcntl.ioctl(fd, EVIOCGRAB, 1)   # Tasten nicht ins Terminal durchlassen
except OSError:
    pass

sz = struct.calcsize('llHHi')
rc = 1
while time.time() < ende:
    r, _, _ = select.select([fd], [], [], max(0.0, ende - time.time()))
    if not r:
        continue
    try:
        data = os.read(fd, sz * 64)
    except OSError:
        continue
    for i in range(0, len(data) - sz + 1, sz):
        _, _, typ, code, val = struct.unpack('llHHi', data[i:i + sz])
        if typ == EV_KEY and val == 1:   # Taste gedrückt
            rc = 0
            break
    if rc == 0:
        break

try:
    fcntl.ioctl(fd, EVIOCGRAB, 0)
except OSError:
    pass
os.close(fd)
sys.exit(rc)
PY
}
