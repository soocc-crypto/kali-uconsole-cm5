#!/bin/sh
# luks-remote-unlock.sh – Bausteine für die LUKS-Fernentsperrung (Dropbear + WLAN im
# initramfs). Funktionsbibliothek; wird von uconsole-firstboot und uconsole-config
# eingebunden (per „. …/luks-remote-unlock.sh").
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Die Fernentsperrung erlaubt es, die LUKS-Passphrase beim Start aus der Ferne per SSH
# einzugeben: entweder über Ethernet oder über WLAN (z. B. den Hotspot des Handys). Die
# statischen initramfs-Skripte (hooks/uconsole-wifi, init-premount/00-uconsole-wifi,
# init-bottom/uconsole-wifi) werden erst aktiv, sobald eine Netz-Konfig existiert.

WPADIR=/etc/initramfs-tools/wpa
WPACONF="$WPADIR/wpa_supplicant.conf"
DROPBEAR_DIR=/etc/dropbear/initramfs

# Ein WLAN-Netz in die initramfs-Konfig aufnehmen. Das erste hinzugefügte Netz bekommt
# die höchste Priorität. $1=SSID $2=Passphrase (>=8 Zeichen) [$3=Priorität]
# Rückgabe: 0 = eingetragen, 1 = ungültige Eingabe.
remote_wlan_hinzufuegen() {
    ssid=$1; psk=$2; prio=${3:-10}
    [ -n "$ssid" ] && [ "${#psk}" -ge 8 ] || return 1
    command -v wpa_passphrase >/dev/null || return 1
    mkdir -p "$WPADIR"
    if [ ! -f "$WPACONF" ]; then
        printf 'ctrl_interface=/run/wpa_supplicant\nupdate_config=1\n' > "$WPACONF"
    fi
    wpa_passphrase "$ssid" "$psk" | sed "s/^}/\tpriority=$prio\n}/" >> "$WPACONF"
    chmod 600 "$WPACONF"
}

# Alle gespeicherten WLAN-Netze der Fernentsperrung entfernen (nur WLAN, Ethernet bleibt).
remote_wlan_leeren() {
    rm -f "$WPACONF"
}

# Dropbear im initramfs auf einen eigenen Port legen (Standard 2222), damit sein
# Host-Schlüssel nicht mit dem des normalen SSH-Servers (Port 22) kollidiert. $1=Port
remote_dropbear_port() {
    port=${1:-2222}
    # Neuere dropbear-initramfs nutzen dropbear.conf, ältere config – richtige Datei treffen.
    cfg="$DROPBEAR_DIR/dropbear.conf"
    [ -f "$cfg" ] || cfg="$DROPBEAR_DIR/config"
    mkdir -p "$DROPBEAR_DIR"
    touch "$cfg"
    sed -i '/^#*[[:space:]]*DROPBEAR_OPTIONS=/d' "$cfg"
    echo "DROPBEAR_OPTIONS=\"-p $port\"" >> "$cfg"
}

# Einen öffentlichen SSH-Schlüssel zum Entsperren hinterlegen. $1=Schlüssel-Zeile.
# Rückgabe: 0 = hinterlegt, 1 = leer/ungültig.
remote_key_hinzufuegen() {
    key=$1
    case "$key" in
        ssh-*|ecdsa-*|sk-*) : ;;
        *) return 1 ;;
    esac
    mkdir -p "$DROPBEAR_DIR"
    touch "$DROPBEAR_DIR/authorized_keys"
    chmod 600 "$DROPBEAR_DIR/authorized_keys"
    grep -qxF "$key" "$DROPBEAR_DIR/authorized_keys" 2>/dev/null \
        || echo "$key" >> "$DROPBEAR_DIR/authorized_keys"
}

# Liegt mindestens ein Schlüssel für die Fernentsperrung vor?
remote_key_vorhanden() {
    [ -s "$DROPBEAR_DIR/authorized_keys" ]
}

# Reste von „ip=" aus der cmdline entfernen: sie bremsen NetworkManager aus und können
# wlan0 im gebooteten System als unverwaltet markieren.
remote_cmdline_saeubern() {
    for c in /boot/firmware/cmdline.txt /boot/cmdline.txt; do
        [ -f "$c" ] && sed -i -E 's/ ip=[^ ]*//' "$c"
    done
}

# initramfs neu bauen und als initramfs_2712 auf die Boot-Partition legen (dieselbe Datei,
# die der Kernel-Hook sonst beim Kernel-Update ablegt). Für ein bereits laufendes System.
remote_initramfs_neu() {
    ver=$(uname -r)
    boot=""
    for b in /boot/firmware /boot; do
        if mountpoint -q "$b" && [ "$(findmnt -n -o FSTYPE "$b" 2>/dev/null)" = vfat ]; then
            boot="$b"; break
        fi
    done
    [ -n "$boot" ] || return 1
    update-initramfs -u -k "$ver" || return 1
    cp "/boot/initrd.img-$ver" "$boot/initramfs_2712" || return 1
    sync
}
