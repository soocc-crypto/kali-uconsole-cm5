# desktop.sh – gemeinsame Desktop-Funktionen für uconsole-firstboot und uconsole-config
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
# (wird mit „. /usr/lib/uconsole/desktop.sh“ eingebunden)

UCONSOLE_DATEN=/usr/share/uconsole

# Desktop-Kürzel → "Paket Anmeldemanager"
desktop_paket() {
    case $1 in
        kde)   echo "kali-desktop-kde sddm" ;;
        gnome) echo "kali-desktop-gnome gdm3" ;;
        xfce)  echo "kali-desktop-xfce lightdm" ;;
        mate)  echo "kali-desktop-mate lightdm" ;;
        lxde)  echo "kali-desktop-lxde lightdm" ;;
        i3)    echo "kali-desktop-i3 lightdm" ;;
        e17)   echo "kali-desktop-e17 lightdm" ;;
        *)     return 1 ;;
    esac
}

# Zusatzpakete: Tray-Programm von uconsole-ctl; GNOME zeigt Tray-Symbole nur mit AppIndicator
desktop_extra() {
    echo python3-pyqt6
    [ "$1" = gnome ] && echo gnome-shell-extension-appindicator
}

# Installierter Desktop (Kürzel) oder leer
desktop_aktuell() {
    local d
    for d in kde gnome xfce mate lxde i3 e17; do
        dpkg-query -W -f '${db:Status-Abbrev}' "kali-desktop-$d" 2>/dev/null | grep -q '^ii' && { echo "$d"; return; }
    done
}

dsi_name() {   # z. B. DSI-2
    local s
    for s in /sys/class/drm/card*-DSI-*; do
        [ -e "$s/status" ] || continue
        if [ "$(cat "$s/status")" = connected ]; then
            basename "$s" | sed 's/^card[0-9]*-//'
            return
        fi
    done
    echo DSI-1
}

# Bildschirmdrehung für einen Desktop einrichten; $1 = Desktop, weitere = Benutzer
drehung_einrichten_fuer() {
    local desktop=$1 dsi u h; shift
    dsi=$(dsi_name)
    case $desktop in
        kde)
            install -D -m644 "$UCONSOLE_DATEN/sddm/10-wayland.conf" /etc/sddm.conf.d/10-wayland.conf
            sed "s/@DSI@/$dsi/" "$UCONSOLE_DATEN/kde/kwinoutputconfig.json" > /tmp/kwinoutputconfig.json
            install -D -m644 /tmp/kwinoutputconfig.json /etc/skel/.config/kwinoutputconfig.json
            for u in "$@"; do
                h=$(getent passwd "$u" | cut -d: -f6); [ -d "$h" ] || continue
                [ -f "$h/.config/kwinoutputconfig.json" ] && continue   # eigene Einstellung behalten
                install -D -m644 -o "$u" -g "$u" /tmp/kwinoutputconfig.json "$h/.config/kwinoutputconfig.json"
            done
            if getent passwd sddm >/dev/null; then
                h=$(getent passwd sddm | cut -d: -f6)
                install -D -m644 -o sddm -g sddm /tmp/kwinoutputconfig.json "$h/.config/kwinoutputconfig.json"
            fi
            rm -f /tmp/kwinoutputconfig.json
            ;;
        gnome) ;;   # GNOME dreht und skaliert von selbst
        *)
            install -D -m644 "$UCONSOLE_DATEN/x11/90-uconsole-rotation.conf" /etc/X11/xorg.conf.d/90-uconsole-rotation.conf
            ;;
    esac
}

# Tray-Programm von uconsole-ctl beim Anmelden starten; $1 = Desktop, weitere = Benutzer
tray_einrichten() {
    local desktop=$1 u h; shift
    if [ "$desktop" = gnome ]; then
        mkdir -p /etc/dconf/profile /etc/dconf/db/local.d
        [ -f /etc/dconf/profile/user ] || printf 'user-db:user\nsystem-db:local\n' > /etc/dconf/profile/user
        printf "[org/gnome/shell]\nenabled-extensions=['appindicatorsupport@rgcjonas.gmail.com']\n" \
            > /etc/dconf/db/local.d/00-uconsole-appindicator
        dconf update 2>/dev/null || true
    fi
    [ -x /usr/bin/uconsole-ctl ] || return 0
    for u in "$@"; do
        h=$(getent passwd "$u" | cut -d: -f6); [ -d "$h" ] || continue
        runuser -u "$u" -- env HOME="$h" /usr/bin/uconsole-ctl gui-auto on >/dev/null 2>&1 || true
    done
}

# Normale Benutzer (UID 1000–59999)
benutzer_liste() { awk -F: '$3 >= 1000 && $3 < 60000 {print $1}' /etc/passwd; }
