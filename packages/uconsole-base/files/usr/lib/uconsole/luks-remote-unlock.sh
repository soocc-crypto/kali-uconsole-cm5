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

# Dropbear im initramfs auf den normalen SSH-Port 22 stellen (früher 2222). Der Hook
# uconsole-lan gibt ihm denselben Host-Schlüssel wie dem System, darum warnt SSH nicht.
remote_dropbear_port() {
    # Neuere dropbear-initramfs nutzen dropbear.conf, ältere config – richtige Datei treffen.
    cfg="$DROPBEAR_DIR/dropbear.conf"
    [ -f "$cfg" ] || cfg="$DROPBEAR_DIR/config"
    mkdir -p "$DROPBEAR_DIR"
    touch "$cfg"
    sed -i '/^#*[[:space:]]*DROPBEAR_OPTIONS=/d' "$cfg"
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

# Boot-Partition finden
remote_boot() {
    local b
    for b in ${UCONSOLE_BOOT:-/boot/firmware /boot}; do
        if mountpoint -q "$b" && [ "$(findmnt -n -o FSTYPE "$b" 2>/dev/null)" = vfat ]; then
            echo "$b"; return 0
        fi
    done
    return 1
}

# Prüfsumme unserer initramfs-Bausteine; ändert sie sich durch ein Update, muss neu gebaut werden
REMOTE_STAND=/var/lib/uconsole/initramfs-stand
remote_stand() {
    find /etc/initramfs-tools/hooks /etc/initramfs-tools/scripts -type f -name '*uconsole*' \
        -exec sha256sum {} + | LC_ALL=C sort -k2 | sha256sum | cut -d' ' -f1
}

# Steht das verschlüsselte Laufwerk im gebauten initramfs ($1)? Sonst fragt der Start nie danach.
remote_initramfs_pruefen() {
    local name pruef rc
    name=$(awk '$1 !~ /^#/ && $4 ~ /luks/ { print $1; exit }' /etc/crypttab)
    [ -n "$name" ] || return 1
    pruef=$(mktemp -d /var/tmp/uconsole-initramfs.XXXXXX) || return 1
    unmkinitramfs "$1" "$pruef" >/dev/null 2>&1
    grep -qs "^$name " "$pruef"/cryptroot/crypttab "$pruef"/*/cryptroot/crypttab; rc=$?
    rm -rf "$pruef"
    return "$rc"
}

# initramfs neu bauen und als initramfs_2712 auf die Boot-Partition legen (dieselbe Datei, die der
# Kernel-Hook beim Kernel-Update ablegt): für den aktiven und einen wartenden Probe-Kernel. Der
# Reserve-Kernel behält sein altes. Erst prüfen, dann austauschen; scheitert etwas, bleibt das alte.
remote_initramfs_neu() {
    local boot ordner ver neu modus gesamt
    boot=$(remote_boot) || return 1
    gesamt=0
    for ordner in "$boot" "$boot/uconsole-neu"; do
        [ -f "$ordner/kernel_2712.img" ] || continue
        ver=$(cut -d' ' -f1 "$ordner/uconsole-kernel-version" 2>/dev/null)
        [ -n "$ver" ] || { [ "$ordner" = "$boot" ] && ver=$(uname -r); }
        [ -n "$ver" ] && [ -d "/lib/modules/$ver" ] || { gesamt=1; continue; }
        neu="$ordner/initramfs.neu"
        if [ -f "/boot/initrd.img-$ver" ]; then modus=-u; else modus=-c; fi
        if update-initramfs $modus -k "$ver" && remote_initramfs_pruefen "/boot/initrd.img-$ver" \
           && cp "/boot/initrd.img-$ver" "$neu" && cmp -s "/boot/initrd.img-$ver" "$neu"; then
            sync
            mv -f "$neu" "$ordner/initramfs_2712" || gesamt=1
        else
            rm -f "$neu"; gesamt=1
        fi
    done
    sync
    [ "$gesamt" -eq 0 ] || return 1
    mkdir -p "${REMOTE_STAND%/*}" && remote_stand > "$REMOTE_STAND"
}

# Nach einem Paket-Update: nötig nur, wenn die Fernentsperrung eingerichtet ist und sich unsere
# Bausteine seit dem letzten Bau geändert haben.
remote_initramfs_noetig() {
    remote_key_vorhanden && grep -qs luks /etc/crypttab && remote_boot >/dev/null || return 1
    [ "$(remote_stand)" != "$(cat "$REMOTE_STAND" 2>/dev/null)" ]
}
