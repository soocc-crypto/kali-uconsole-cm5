# install-target.sh – System von der SD-Karte auf die NVMe übertragen (zum Einbinden mit „.“)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Genutzt von uconsole-firstboot: Gleich nach der Sprachwahl, bevor etwas eingerichtet ist,
# wird das noch frische System auf die NVMe kopiert. Danach startet die uConsole von der NVMe
# und die Ersteinrichtung läuft dort weiter. Die SD-Karte bleibt unverändert (Notfall-/Installkarte).
#
# Aufbau auf der NVMe wie im Image: MBR, 1 GiB FAT32 „BOOT“ ab 8 MiB, Rest Btrfs „kali-root“
# mit @, @home, @log, @snapshots. Neue Kennungen (PARTUUID/UUID), damit SD-Karte und NVMe
# sich nicht in die Quere kommen.

ZIEL_BOOT_MB=1024
ZIEL_MNT=/run/uconsole-ziel

# Meldung Deutsch/Englisch: SPRACHE setzen uconsole-firstboot und uconsole-config
ziel_t() { case ${SPRACHE:-${LANG:-}} in de*) echo "$1" ;; *) echo "$2" ;; esac; }

# Laufwerk, von dem das System gerade läuft (z. B. mmcblk0, nvme0n1)
ziel_root_disk() {
    local quelle
    quelle=$(findmnt -n -o SOURCE /); quelle=${quelle%%\[*}
    lsblk -no PKNAME "$quelle" 2>/dev/null | head -1
}

# Erste NVMe (leer = keine)
ziel_nvme() {
    lsblk -dn -o NAME,TYPE 2>/dev/null | awk '$1 ~ /^nvme/ && $2 == "disk" { print $1; exit }'
}

# „238,5G Samsung …“
ziel_info() {
    local groesse modell
    groesse=$(lsblk -dn -o SIZE "/dev/$1" 2>/dev/null | tr -d ' ')
    modell=$(lsblk -dn -o MODEL "/dev/$1" 2>/dev/null | sed 's/[[:space:]]*$//')
    echo "$groesse${modell:+ $modell}"
}

# Was liegt auf dem Laufwerk? Gefundene Systeme (os-release), sonst Dateisysteme, sonst leer.
ziel_inhalt() {
    local disk=$1 teil fs m name liste="" systeme=""
    m=$(mktemp -d)
    while read -r teil fs; do
        [ -n "$fs" ] || continue
        liste+="${liste:+, }$teil ($fs)"
        if mount -o ro "/dev/$teil" "$m" 2>/dev/null; then
            for f in "$m/etc/os-release" "$m/@/etc/os-release" "$m/@rootfs/etc/os-release"; do
                if [ -f "$f" ]; then
                    name=$(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$f")
                    [ -n "$name" ] && systeme+="${systeme:+, }$name"
                    break
                fi
            done
            umount "$m"
        fi
    done < <(lsblk -ln -o NAME,FSTYPE "/dev/$disk" | tail -n +2)
    rmdir "$m"
    if [ -n "$systeme" ]; then echo "$systeme"
    elif [ -n "$liste" ]; then echo "$liste"
    fi
}

# Kopiert das laufende System auf /dev/$1. $3 = LUKS-Passphrase (leer = unverschlüsselt),
# $4 = „behalten“ behält die machine-id (Umzug aus uconsole-config). $2 = Inhalt für
# /var/lib/uconsole/firstboot-language auf dem Ziel (optional). Ausgaben = Fortschritt.
ziel_auf_nvme_installieren() {
    local disk=$1 sprache=${2:-} luks_pw=${3:-} kennung=${4:-neu} dev="/dev/$1" p1 p2 quelle t partuuid uuid_root uuid_boot alt_root alt_boot sv root_dev mapper=kali-root kopie
    p1="${dev}p1"; p2="${dev}p2"
    quelle=$(findmnt -n -o SOURCE /); quelle=${quelle%%\[*}

    ziel_t "==> Bereite $dev vor" "==> Preparing $dev"
    # alles von der NVMe aushängen
    for t in $(lsblk -ln -o NAME "$dev" | tail -n +2); do
        findmnt -rn -S "/dev/$t" -o TARGET | while read -r m; do umount "$m"; done
    done
    # Verschlüsselt: vorher die ganze NVMe freigeben, damit von früher nichts Unverschlüsseltes
    # lesbar bleibt. Dauert Sekunden; kann das Laufwerk es nicht, geht es ohne weiter.
    if [ -n "$luks_pw" ]; then
        ziel_t "==> Lösche alte Daten auf der NVMe" "==> Erasing old data on the NVMe"
        blkdiscard -f "$dev" 2>/dev/null \
            || ziel_t "    Vom Laufwerk nicht unterstützt – weiter ohne" "    Not supported by the drive – continuing without"
    fi
    wipefs -a -f "$dev" >/dev/null || return 1
    parted -s "$dev" mklabel msdos \
        mkpart primary fat32 8MiB $(( 8 + ZIEL_BOOT_MB ))MiB \
        mkpart primary btrfs $(( 8 + ZIEL_BOOT_MB ))MiB 100% \
        set 1 boot on || return 1
    partprobe "$dev" 2>/dev/null; udevadm settle
    for t in 1 2 3 4 5; do [ -b "$p2" ] && break; sleep 1; done
    [ -b "$p1" ] && [ -b "$p2" ] || return 1

    ziel_t "==> Lege Dateisysteme an" "==> Creating file systems"
    mkfs.vfat -F 32 -n BOOT "$p1" >/dev/null || return 1
    if [ -n "$luks_pw" ]; then
        ziel_t "==> Verschlüssele die NVMe (LUKS2)" "==> Encrypting the NVMe (LUKS2)"
        printf '%s' "$luks_pw" | cryptsetup -q luksFormat --type luks2 --cipher aes-xts-plain64 --pbkdf argon2id --key-file=- "$p2" || return 1
        printf '%s' "$luks_pw" | cryptsetup open --type luks --key-file=- "$p2" "$mapper" || return 1
        root_dev="/dev/mapper/$mapper"
    else
        root_dev="$p2"
    fi
    mkfs.btrfs -q -f -L kali-root "$root_dev" || { ziel_aushaengen; return 1; }

    mkdir -p "$ZIEL_MNT/neu" "$ZIEL_MNT/alt" "$ZIEL_MNT/boot"
    mount "$root_dev" "$ZIEL_MNT/neu" || { ziel_aushaengen; return 1; }
    for sv in @ @home @log @snapshots; do
        btrfs subvolume create "$ZIEL_MNT/neu/$sv" >/dev/null || { ziel_aushaengen; return 1; }
    done
    # Quelle: oberste Ebene der SD-Karte, dort liegen @, @home, @log ohne eingehängte Pseudo-Dateisysteme
    mount -o subvolid=5 "$quelle" "$ZIEL_MNT/alt" || { ziel_aushaengen; return 1; }

    ziel_t "==> Kopiere System (dauert ein bis zwei Minuten, bei vollem System länger)" \
           "==> Copying system (takes one or two minutes, longer if the system is full)"
    # Von einer schreibgeschützten Momentaufnahme kopieren: das System läuft dabei weiter
    # (beim Umzug aus uconsole-config schon lange), so bleibt die Kopie in sich stimmig.
    for sv in @ @home @log; do
        kopie="$ZIEL_MNT/alt/.uconsole-umzug-$sv"
        [ -e "$kopie" ] && btrfs subvolume delete "$kopie" >/dev/null 2>&1
        btrfs subvolume snapshot -r "$ZIEL_MNT/alt/$sv" "$kopie" >/dev/null || { ziel_aushaengen; return 1; }
        cp -a "$kopie/." "$ZIEL_MNT/neu/$sv/"; t=$?
        btrfs subvolume delete "$kopie" >/dev/null 2>&1
        [ "$t" -eq 0 ] || { ziel_aushaengen; return 1; }
    done

    ziel_t "==> Kopiere Boot-Partition" "==> Copying boot partition"
    mount "$p1" "$ZIEL_MNT/boot" || { ziel_aushaengen; return 1; }
    cp -r /boot/firmware/. "$ZIEL_MNT/boot/" || { ziel_aushaengen; return 1; }

    ziel_t "==> Trage neue Kennungen ein" "==> Writing new IDs"
    partuuid=$(blkid -s PARTUUID -o value "$p2")
    uuid_root=$(blkid -s UUID -o value "$root_dev"); uuid_boot=$(blkid -s UUID -o value "$p1")
    alt_root=$(blkid -s UUID -o value "$quelle")
    alt_boot=$(blkid -s UUID -o value "$(findmnt -n -o SOURCE /boot/firmware)")
    [ -n "$partuuid" ] && [ -n "$uuid_root" ] && [ -n "$uuid_boot" ] || { ziel_aushaengen; return 1; }
    # Auch für den Probe- und den Reserve-Kernel, die eine eigene cmdline.txt haben
    for t in "$ZIEL_MNT/boot/cmdline.txt" "$ZIEL_MNT"/boot/uconsole-*/cmdline.txt; do
        [ -f "$t" ] || continue
        if [ -n "$luks_pw" ]; then
            # Verschlüsselt: die Wurzel liegt im LUKS-Mapper; das initramfs öffnet ihn via crypttab
            sed -i -E "s#root=(PARTUUID=)?[^ ]*#root=/dev/mapper/$mapper#" "$t"
        else
            sed -i -E "s/root=PARTUUID=[^ ]*/root=PARTUUID=$partuuid/" "$t"
        fi
    done
    sed -i -e "s/$alt_root/$uuid_root/g" -e "s/$alt_boot/$uuid_boot/g" "$ZIEL_MNT/neu/@/etc/fstab"
    # Frische Ersteinrichtung: eigene Maschinenkennung. Umzug eines eingerichteten Systems
    # ($4 = behalten): Kennung bleibt – sonst hielte systemd den nächsten Start für den
    # allerersten und würde u. a. Dienst-Voreinstellungen (Presets) neu anwenden.
    [ "$kennung" = behalten ] || : > "$ZIEL_MNT/neu/@/etc/machine-id"
    if [ -n "$sprache" ]; then
        mkdir -p "$ZIEL_MNT/neu/@/var/lib/uconsole"
        echo "$sprache" > "$ZIEL_MNT/neu/@/var/lib/uconsole/firstboot-language"
    fi
    if [ -n "$luks_pw" ]; then
        ziel_verschluesseln_einrichten "$partuuid" "$mapper" || { ziel_aushaengen; return 1; }
    else
        grep -q "root=PARTUUID=$partuuid" "$ZIEL_MNT/boot/cmdline.txt" || { ziel_aushaengen; return 1; }
    fi
    sync
    ziel_aushaengen
    ziel_t "==> Fertig" "==> Done"
}

# Richtet auf dem verschlüsselten Ziel crypttab + initramfs ein. $1 = PARTUUID der
# LUKS-Partition (p2), $2 = Mapper-Name. Das initramfs wird IM ZIEL (chroot) gebaut,
# damit die crypttab einkompiliert wird, und als initramfs_2712 auf die Boot-Partition
# gelegt (dieselbe Datei, die der Kernel-Hook sonst beim Kernel-Update ablegt).
ziel_verschluesseln_einrichten() {
    local partuuid=$1 mapper=$2 wurzel="$ZIEL_MNT/neu/@" ver rc d
    ver=$(uname -r)
    ziel_t "==> Richte Verschlüsselung ein (crypttab + initramfs)" "==> Setting up encryption (crypttab + initramfs)"
    # Option „initramfs“: der Eintrag kommt immer ins initramfs. Von selbst nimmt cryptsetup nur
    # das Root-Laufwerk auf, und das erkennt es im chroot nicht sicher -> keine Passphrase-Abfrage.
    echo "$mapper PARTUUID=$partuuid none luks,initramfs" > "$wurzel/etc/crypttab"
    grep -q '^initramfs initramfs_2712' "$ZIEL_MNT/boot/config.txt" 2>/dev/null \
        || printf '\n# Verschlüsselung: initramfs fragt die LUKS-Passphrase ab\ninitramfs initramfs_2712 followkernel\n' >> "$ZIEL_MNT/boot/config.txt"
    mount --bind "$wurzel" "$wurzel"   # eigener Einhängepunkt, damit „/“ im chroot erkennbar ist
    mount --bind /proc "$wurzel/proc"
    mount --bind /sys  "$wurzel/sys"
    mount --bind /dev  "$wurzel/dev"
    mount --bind /dev/pts "$wurzel/dev/pts"
    ziel_initramfs "$wurzel" "$ver" && ziel_initramfs_pruefen "$wurzel" "$ver" "$mapper"; rc=$?
    # Probe- und Reserve-Kernel brauchen ihr eigenes initramfs mit der crypttab. Lässt es sich
    # nicht bauen, kommen sie nicht mit – sie könnten die NVMe sonst nicht entsperren.
    for d in uconsole-neu uconsole-alt; do
        [ -d "$ZIEL_MNT/boot/$d" ] || continue
        ver=$(cut -d' ' -f1 "$ZIEL_MNT/boot/$d/uconsole-kernel-version" 2>/dev/null)
        if [ -n "$ver" ] && [ -d "$wurzel/usr/lib/modules/$ver" ] && ziel_initramfs "$wurzel" "$ver" \
           && cp "$wurzel/boot/initrd.img-$ver" "$ZIEL_MNT/boot/$d/initramfs_2712"; then
            [ "$d" = uconsole-neu ] && [ -f "$ZIEL_MNT/boot/tryboot.txt" ] \
                && sed -i -e '/^[[:space:]]*initramfs[[:space:]]/d' \
                          -e '/^overlay_prefix=/a initramfs uconsole-neu/initramfs_2712 followkernel' "$ZIEL_MNT/boot/tryboot.txt"
        else
            rm -rf "$ZIEL_MNT/boot/$d"
            [ "$d" = uconsole-neu ] && rm -f "$ZIEL_MNT/boot/tryboot.txt"
        fi
    done
    ver=$(uname -r)
    umount "$wurzel/dev/pts" "$wurzel/dev" "$wurzel/sys" "$wurzel/proc" "$wurzel" 2>/dev/null
    [ $rc -eq 0 ] && [ -f "$wurzel/boot/initrd.img-$ver" ] || { ziel_t "initramfs-Bau im Ziel fehlgeschlagen" "Building the initramfs on the target failed" >&2; return 1; }
    cp "$wurzel/boot/initrd.img-$ver" "$ZIEL_MNT/boot/initramfs_2712" || return 1
}

# initramfs für Kernel $2 im Ziel $1 bauen. -c scheitert, wenn das kopierte System schon ein
# initrd dieser Version mitbringt -> dann -u.
ziel_initramfs() {
    if [ -f "$1/boot/initrd.img-$2" ]; then
        chroot "$1" update-initramfs -u -k "$2"
    else
        chroot "$1" update-initramfs -c -k "$2"
    fi
}

# Steht der Eintrag zum Entsperren ($3) wirklich im gebauten initramfs? Sonst fragt der Start
# nie nach der Passphrase – das soll hier auffallen und nicht erst beim Einschalten.
ziel_initramfs_pruefen() {
    local rc
    rm -rf "$1/var/tmp/uconsole-initramfs"
    chroot "$1" unmkinitramfs "/boot/initrd.img-$2" /var/tmp/uconsole-initramfs >/dev/null 2>&1
    grep -qs "^$3 " "$1"/var/tmp/uconsole-initramfs/cryptroot/crypttab \
                    "$1"/var/tmp/uconsole-initramfs/*/cryptroot/crypttab; rc=$?
    rm -rf "$1/var/tmp/uconsole-initramfs"
    [ "$rc" -eq 0 ] || ziel_t "Der Eintrag zum Entsperren fehlt im initramfs" "The unlock entry is missing in the initramfs" >&2
    return "$rc"
}

ziel_aushaengen() {
    local m
    for m in neu/@/dev/pts neu/@/dev neu/@/sys neu/@/proc neu/@; do mountpoint -q "$ZIEL_MNT/$m" && umount "$ZIEL_MNT/$m"; done
    for m in boot alt neu; do mountpoint -q "$ZIEL_MNT/$m" && umount "$ZIEL_MNT/$m"; done
    cryptsetup status kali-root >/dev/null 2>&1 && cryptsetup close kali-root
    return 0
}

# Startreihenfolge im EEPROM. Die Ziffern werden von rechts gelesen:
#   1 = SD-Karte, 4 = USB, 6 = NVMe, f = von vorn versuchen
#
# Standard ist SD-Karte ZUERST (0xf461): Steckt keine startfähige SD-Karte, startet die NVMe –
# man nimmt die Karte also einfach heraus. Steckt eine mit Image, will man meist genau davon
# starten (Notfall, Neuinstallation); eine reine Daten-SD-Karte startet ohnehin nicht.
# Umstellen nur im Menü (uconsole-config → System → Startreihenfolge); weder die
# Ersteinrichtung noch der NVMe-Umzug ändern sie von sich aus.
EEPROM_SD_ZUERST=0xf461
EEPROM_NVME_ZUERST=0xf416

# Aktuelle Startreihenfolge ausgeben (leer, wenn nicht lesbar)
eeprom_bootreihenfolge() {
    command -v rpi-eeprom-config >/dev/null || return 1
    rpi-eeprom-config 2>/dev/null | sed -n 's/^BOOT_ORDER=//p' | head -1
}

# Startreihenfolge setzen. $1 = Wert, z. B. $EEPROM_SD_ZUERST
# Rückgabe: 0 = gesetzt (wirkt beim nächsten Start), 1 = Werkzeug fehlt, 2 = fehlgeschlagen
eeprom_bootreihenfolge_setzen() {
    local wert=$1
    command -v rpi-eeprom-config >/dev/null || return 1
    local tmp; tmp=$(mktemp)
    rpi-eeprom-config > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 2; }
    if grep -q '^BOOT_ORDER=' "$tmp"; then
        sed -i "s/^BOOT_ORDER=.*/BOOT_ORDER=$wert/" "$tmp"
    else
        echo "BOOT_ORDER=$wert" >> "$tmp"
    fi
    rpi-eeprom-config --apply "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 2; }
    rm -f "$tmp"
    return 0
}
