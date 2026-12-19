#!/usr/bin/env bash
# image.sh – baut das Kali-Image für den ClockworkPi uConsole (CM5)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Voraussetzungen auf dem Build-Rechner (x86-64-Debian):
#   sudo apt install podman qemu-user-binfmt     (bei älteren Systemen: qemu-user-static)
#   vorher ./build/kernel.sh  → Kernel-Paket in $BUILD_DIR/out/kernel/
#
# Aufruf:   ./build/image.sh          Grundsystem aus dem Zwischenspeicher, nur aktualisieren
#           ./build/image.sh --neu    Grundsystem komplett neu installieren
#           KANAL=testing ./build/image.sh   Image mit dem 7er-Kernel (Standard: stable, 6.18er)
#
# Der Kanal entscheidet dreierlei: welcher Kernel hineinkommt (out/kernel bzw. out/kernel-7),
# welches Metapaket mitgeht und welchen Kanal die Paketquelle im Image einträgt.
# Zwischenspeicher: $BUILD_DIR/cache/apt (Pakete), $BUILD_DIR/cache/rootfs-*.tar.zst (Grundsystem)
#
# Ergebnis: $BUILD_DIR/out/image/kali-uconsole-cm5-DATUM.img.xz (+ .sha256)
# Aufbau:   Boot FAT32 1 GiB  |  Root Btrfs mit Subvolumes @, @home, @log, @snapshots
#
# Der Build braucht Loop-Geräte und läuft deshalb mit sudo in einem privilegierten Container.

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten,
# bis sie beschreibbar ist – sonst scheitert das erste mkdir mit „Keine Berechtigung“
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
MIRROR="${MIRROR:-http://kali.download/kali}"
KANAL="${KANAL:-stable}"          # stable = 6.18er-Kernel, testing = 7er-Kernel
BOOT_MB=1024
CONTAINER_IMAGE="kali-uconsole-image:$(sha256sum "$(dirname "${BASH_SOURCE[0]}")/Containerfile.image" | cut -c1-12)"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mWARNUNG:\033[0m %s\n' "$*" >&2; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

[[ $KANAL == stable || $KANAL == testing ]] || fehler "KANAL ist stable oder testing, nicht „$KANAL“"

# Loop-Gerät für einen Bereich der Image-Datei anlegen und Größe prüfen (Angaben in MiB)
loop_anlegen() {
    local img=$1 start_mb=$2 groesse_mb=$3 dev ist soll=$(( $3 * 1048576 ))
    dev=$(losetup --find --show --offset $(( start_mb * 1048576 )) --sizelimit "$soll" "$img")
    for _ in 1 2 3 4 5; do
        ist=$(blockdev --getsize64 "$dev")
        if [[ $ist -eq $soll ]]; then echo "$dev"; return 0; fi
        losetup -c "$dev"; sleep 1
    done
    losetup -d "$dev"
    fehler "Loop-Gerät $dev hat $ist statt $soll Bytes"
}

# ===========================================================================
# Teil 1: auf dem Rechner
# ===========================================================================
host_main() {
    [[ $EUID -ne 0 ]] || fehler "Bitte als normaler Benutzer starten (sudo wird selbst angefragt)."
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"

    # arm64-Programme müssen über qemu laufen können (binfmt mit F-Flag, damit es im Container geht)
    # Auf einem arm64-Rechner (GitHub-Actions-Runner) wird nativ gebaut, ohne Emulation.
    if [[ $(dpkg --print-architecture) != arm64 ]]; then
        local bf=/proc/sys/fs/binfmt_misc/qemu-aarch64
        [[ -f $bf ]] || fehler "arm64-Emulation fehlt: sudo apt install qemu-user-binfmt (oder qemu-user-static)"
        grep -q '^flags:.*F' "$bf" || fehler "arm64-Emulation ohne F-Flag – funktioniert nicht im Container. Bitte qemu-user-binfmt/qemu-user-static installieren."
    fi

    # Build-Platte: eigener Datenträger, per fstab unter $BUILD_DIR (siehe build/README.md).
    # In GitHub Actions gibt es keine: dort wird im Arbeitsverzeichnis gebaut.
    if [[ -z ${GITHUB_ACTIONS:-} ]] && ! mountpoint -q "$BUILD_DIR"; then
        info "Hänge Build-Platte unter $BUILD_DIR ein"
        sudo mount "$BUILD_DIR" 2>/dev/null \
            || fehler "Build-Platte nicht eingehängt: $BUILD_DIR ist kein Mountpoint (Platte angesteckt? fstab-Eintrag?)"
    fi
    local kordner=kernel; [[ $KANAL == testing ]] && kordner=kernel-7
    ls "$BUILD_DIR"/out/$kordner/linux-image-*-uconsole_*_arm64.deb >/dev/null 2>&1 \
        || fehler "Kein Kernel-Paket in $BUILD_DIR/out/$kordner/ – zuerst ./build/kernel.sh ausführen."
    # Kernel-Paket muss neuer sein als die letzte Änderung an kernel/ im Repo
    local deb_zeit repo_zeit
    # kernel/hooks zählt nicht: der Hook liegt seit dem 30.11. in uconsole-base, nicht im Kernel-Paket
    deb_zeit=$(stat -c %Y "$(ls -t "$BUILD_DIR"/out/$kordner/linux-image-*-uconsole_*_arm64.deb | head -1)")
    repo_zeit=$(git -C "$REPO_DIR" log -1 --format=%ct -- kernel/ ':!kernel/README.md' ':!kernel/hooks' 2>/dev/null || echo 0)
    if (( repo_zeit > deb_zeit )) && [[ -z ${KERNEL_ALT_OK:-} ]]; then
        fehler "Kernel-Paket ist älter als die letzte Änderung in kernel/ – zuerst ./build/kernel.sh ausführen (bewusst überspringen: KERNEL_ALT_OK=1)."
    fi
    local frei_gb=$(( $(df --output=avail -k "$BUILD_DIR" | tail -1) / 1024 / 1024 ))
    (( frei_gb >= 20 )) || fehler "Nur ${frei_gb} GB frei in $BUILD_DIR, mindestens 20 GB nötig."

    if ! sudo podman image exists "$CONTAINER_IMAGE"; then
        info "Baue Image-Container (einmalig)"
        sudo podman build --network=host -t "$CONTAINER_IMAGE" -f "$REPO_DIR/build/Containerfile.image" "$REPO_DIR/build"
    fi

    info "Baue eigene Pakete"
    BUILD_DIR="$BUILD_DIR" "$REPO_DIR/build/packages.sh"

    # --network=host: das Root-Netz von podman (Bridge) ist auf vielen Desktops blockiert
    info "Starte Image-Build (dauert – arm64 wird emuliert)"
    local tty=(); [[ -t 0 ]] && tty=(-it)
    sudo podman run --rm "${tty[@]}" --privileged --network=host \
        -v /dev:/dev \
        -v "$REPO_DIR:/repo:ro" \
        -v "$BUILD_DIR:/work" \
        -e MIRROR -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -e NEU="$NEU" -e KANAL="$KANAL" \
        -e COMMIT="$(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo unbekannt)" \
        "$CONTAINER_IMAGE" \
        bash /repo/build/image.sh --im-container

    info "Fertig:"
    ls -lh "$BUILD_DIR"/out/image/*.img.xz 2>/dev/null | tail -3
}

# ===========================================================================
# Teil 2: im Container
# ===========================================================================
LOOPS=(); MOUNTS=()
aufraeumen() {
    local m l
    for (( i=${#CHROOT_MOUNTS[@]}-1; i>=0; i-- )); do umount "${CHROOT_MOUNTS[i]}" 2>/dev/null || true; done
    for (( i=${#MOUNTS[@]}-1; i>=0; i-- )); do umount "${MOUNTS[i]}" 2>/dev/null || true; done
    for l in "${LOOPS[@]}"; do losetup -d "$l" 2>/dev/null || true; done
}
einhaengen() { mount "$@"; MOUNTS+=("${@: -1}"); }

# chroot ins Grundsystem vorbereiten: proc/sys/dev, Paket-Zwischenspeicher, DNS, keine Dienststarts
CHROOT_MOUNTS=()
chroot_an() {
    local r=$1 m
    mkdir -p "$r/var/cache/apt/archives"
    mount -t proc proc "$r/proc";            CHROOT_MOUNTS+=("$r/proc")
    mount --bind /sys "$r/sys";              CHROOT_MOUNTS+=("$r/sys")
    mount --bind /dev "$r/dev";              CHROOT_MOUNTS+=("$r/dev")
    mount --bind /dev/pts "$r/dev/pts";      CHROOT_MOUNTS+=("$r/dev/pts")
    mount --bind "$APT_CACHE" "$r/var/cache/apt/archives"; CHROOT_MOUNTS+=("$r/var/cache/apt/archives")
    [[ -e $r/etc/resolv.conf || -L $r/etc/resolv.conf ]] && mv "$r/etc/resolv.conf" "$r/etc/resolv.conf.uconsole"
    cp /etc/resolv.conf "$r/etc/resolv.conf"
    printf '#!/bin/sh\nexit 101\n' > "$r/usr/sbin/policy-rc.d"; chmod 755 "$r/usr/sbin/policy-rc.d"
}
chroot_aus() {
    local r=$1 i
    for (( i=${#CHROOT_MOUNTS[@]}-1; i>=0; i-- )); do umount "${CHROOT_MOUNTS[i]}" 2>/dev/null || true; done
    CHROOT_MOUNTS=()
    rm -f "$r/usr/sbin/policy-rc.d" "$r/etc/resolv.conf"
    [[ -e $r/etc/resolv.conf.uconsole || -L $r/etc/resolv.conf.uconsole ]] && mv "$r/etc/resolv.conf.uconsole" "$r/etc/resolv.conf"
    return 0
}

container_main() {
    trap aufraeumen EXIT
    local work=/work/image out=/work/out/image
    local rootfs=$work/rootfs
    mkdir -p "$work" "$out"

    # --- Kernel-Paket ----------------------------------------------------------
    local kordner=kernel; [[ $KANAL == testing ]] && kordner=kernel-7
    local deb; deb=$(ls /work/out/$kordner/linux-image-*-uconsole_*_arm64.deb | sort -V | tail -1)
    local kver; kver=$(basename "$deb" | sed -E 's/^linux-image-([^_]+)_.*/\1/')
    cp "$deb" "$work/kernel.deb"
    info "Kernel: $kver"

    # --- Grundsystem: aus dem Zwischenspeicher oder neu mit mmdebstrap ------------
    APT_CACHE=/work/cache/apt
    mkdir -p "$APT_CACHE"
    local liste; liste=$(printf "%s\n" "$MIRROR" | cat - /repo/config/packages-base.txt | sha256sum | cut -c1-12)
    local basis_tar=/work/cache/rootfs-$liste.tar.zst
    rm -rf "$rootfs"; mkdir -p "$rootfs"

    if [[ ${NEU:-nein} != ja && -f $basis_tar ]]; then
        info "Grundsystem aus dem Zwischenspeicher ($(basename "$basis_tar"))"
        tar --numeric-owner --xattrs --acls --zstd -xpf "$basis_tar" -C "$rootfs"
        chroot_an "$rootfs"
        info "Aktualisiere Grundsystem (apt full-upgrade)"
        chroot "$rootfs" env DEBIAN_FRONTEND=noninteractive LC_ALL=C apt-get update
        chroot "$rootfs" env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
            apt-get -y -o Dpkg::Options::=--force-confold full-upgrade
        chroot "$rootfs" apt-get -y autoremove --purge
        chroot_aus "$rootfs"
    else
        [[ ${NEU:-nein} == ja ]] && info "--neu: Grundsystem wird komplett neu installiert"
        info "Erzeuge Kali-Grundsystem (arm64)"
        local basis; basis=$(grep -vE '^\s*(#|$)' /repo/config/packages-base.txt | paste -sd, -)
        # Pakete aus dem Zwischenspeicher einspielen und neue zurückschreiben (siehe man mmdebstrap)
        mmdebstrap --mode=root --variant=important --architectures=arm64 \
            --keyring=/usr/share/keyrings/kali-archive-keyring.gpg \
            --include="kali-archive-keyring,$basis" \
            --skip=essential/unlink \
            --setup-hook='mkdir -p "$1"/var/cache/apt/archives/' \
            --setup-hook="sync-in $APT_CACHE /var/cache/apt/archives/" \
            --customize-hook="sync-out /var/cache/apt/archives $APT_CACHE" \
            kali-rolling "$rootfs" \
            "deb $MIRROR kali-rolling main contrib non-free non-free-firmware"
    fi

    # Grundsystem für den nächsten Build sichern (vor allen uConsole-Anpassungen)
    info "Sichere Grundsystem im Zwischenspeicher"
    rm -f /work/cache/rootfs-*.tar.zst.tmp
    tar --numeric-owner --xattrs --acls --zstd -cpf "$basis_tar.tmp" -C "$rootfs" .
    rm -f /work/cache/rootfs-*.tar.zst
    mv "$basis_tar.tmp" "$basis_tar"
    rm -f "$APT_CACHE"/partial/* 2>/dev/null || true

    # --- uConsole-Anpassungen (Kernel, optionale Pakete, Systemdateien) ------------
    chroot_an "$rootfs"
    chroot "$rootfs" env DEBIAN_FRONTEND=noninteractive LC_ALL=C apt-get update
    bash /repo/build/image-customize.sh "$rootfs"
    {
        echo "NAME=\"Kali uConsole CM5\""
        echo "VERSION=$(date -u +%Y.%m.%d)"
        echo "BUILD=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "COMMIT=${COMMIT:-unbekannt}"
        echo "KERNEL=$kver"
    } > "$rootfs/etc/uconsole-release"
    chroot_aus "$rootfs"
    chroot "$rootfs" apt-get clean

    # --- Image-Datei mit Partitionen --------------------------------------------
    local rootfs_mb; rootfs_mb=$(du -sm --exclude=./proc --exclude=./sys "$rootfs" | cut -f1)
    local root_mb=$(( (rootfs_mb * 13 / 10 + 512 + 255) / 256 * 256 ))   # +30 % und Reserve
    local img="$work/kali-uconsole-cm5.img"
    local gesamt_mb=$(( 8 + BOOT_MB + root_mb ))
    local id; id=$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')
    info "Image: ${gesamt_mb} MB (Boot ${BOOT_MB} MB, Root ${root_mb} MB), Disk-ID 0x$id"
    rm -f "$img"; truncate -s "${gesamt_mb}M" "$img"
    # Partitionen mit festen Grenzen in MiB – nichts aus sfdisk-Ausgaben herauslesen
    local p1_start_mb=8 p1_mb=$BOOT_MB
    local p2_start_mb=$(( 8 + BOOT_MB )) p2_mb=$root_mb
    sfdisk -q "$img" <<EOF
label: dos
label-id: 0x$id
start=${p1_start_mb}MiB, size=${p1_mb}MiB, type=c, bootable
start=${p2_start_mb}MiB, size=${p2_mb}MiB, type=83
EOF
    sfdisk -d "$img" | grep -i 'img[12]'

    local l_boot l_root
    l_boot=$(loop_anlegen "$img" "$p1_start_mb" "$p1_mb"); LOOPS+=("$l_boot")
    l_root=$(loop_anlegen "$img" "$p2_start_mb" "$p2_mb"); LOOPS+=("$l_root")
    info "Boot: $l_boot ($(blockdev --getsize64 "$l_boot") Bytes), Root: $l_root ($(blockdev --getsize64 "$l_root") Bytes)"

    mkfs.vfat -F 32 -n BOOT "$l_boot" >/dev/null
    mkfs.btrfs -q -f -L kali-root "$l_root"

    # --- Btrfs-Subvolumes ----------------------------------------------------------
    local top=/mnt/top ziel=/mnt/ziel
    mkdir -p "$top" "$ziel"
    einhaengen "$l_root" "$top"
    for sv in @ @home @log @snapshots; do btrfs -q subvolume create "$top/$sv"; done
    umount "$top"; MOUNTS=("${MOUNTS[@]/$top}")

    local opts="compress=zstd:1,noatime"
    einhaengen -o "subvol=@,$opts" "$l_root" "$ziel"
    mkdir -p "$ziel/home" "$ziel/var/log" "$ziel/.snapshots" "$ziel/boot/firmware"
    einhaengen -o "subvol=@home,$opts" "$l_root" "$ziel/home"
    einhaengen -o "subvol=@log,$opts" "$l_root" "$ziel/var/log"
    einhaengen -o "subvol=@snapshots,$opts" "$l_root" "$ziel/.snapshots"
    einhaengen "$l_boot" "$ziel/boot/firmware"

    info "Kopiere Root-Dateisystem ins Image"
    (cd "$rootfs" && tar --numeric-owner --xattrs --acls -cpf - --exclude=./boot/firmware/* .) \
        | (cd "$ziel" && tar --numeric-owner --xattrs --acls -xpf -)

    # --- Boot-Partition ------------------------------------------------------------
    info "Fülle Boot-Partition"
    local b="$ziel/boot/firmware" mod="$rootfs/usr/lib/linux-image-$kver"
    if gzip -t "$rootfs/boot/vmlinuz-$kver" 2>/dev/null; then
        gzip -dc "$rootfs/boot/vmlinuz-$kver" > "$b/kernel_2712.img"
    else
        cp "$rootfs/boot/vmlinuz-$kver" "$b/kernel_2712.img"
    fi
    mkdir -p "$b/overlays"
    find "$mod" -name 'bcm2712*.dtb' -exec cp {} "$b/" \;
    find "$mod" -path '*overlays*' \( -name '*.dtbo' -o -name 'overlay_map.dtb' -o -name README \) -exec cp {} "$b/overlays/" \;
    [[ -f "$b/overlays/clockworkpi-uconsole-cm5.dtbo" ]] || fehler "uConsole-Overlay fehlt im Kernel-Paket"
    cp /repo/config/config.txt "$b/config.txt"
    echo "console=tty1 root=PARTUUID=${id}-02 rootfstype=btrfs rootflags=subvol=@ rootwait fsck.repair=yes loglevel=3 systemd.gpt_auto=0" > "$b/cmdline.txt"
    echo "$kver (Paket $(dpkg-deb -f "$work/kernel.deb" Version))" > "$b/uconsole-kernel-version"

    # --- fstab -------------------------------------------------------------------
    local uuid_root uuid_boot
    uuid_root=$(blkid -s UUID -o value "$l_root"); uuid_boot=$(blkid -s UUID -o value "$l_boot")
    cat > "$ziel/etc/fstab" <<EOF
# <Gerät>                                 <Ziel>          <Typ>  <Optionen>                         <dump> <pass>
UUID=$uuid_root  /               btrfs  subvol=@,$opts            0 0
UUID=$uuid_root  /home           btrfs  subvol=@home,$opts        0 0
UUID=$uuid_root  /var/log        btrfs  subvol=@log,$opts         0 0
UUID=$uuid_root  /.snapshots     btrfs  subvol=@snapshots,$opts   0 0
UUID=$uuid_boot                            /boot/firmware  vfat   defaults                           0 2
EOF

    sync
    aufraeumen; MOUNTS=(); LOOPS=()
    trap - EXIT

    # --- Packen ------------------------------------------------------------------
    local zusatz=""; [[ $KANAL == testing ]] && zusatz="-testing"
    local name="kali-uconsole-cm5${zusatz}-$(date +%Y%m%d)"
    info "Packe $name.img.xz (dauert einige Minuten)"
    mv "$img" "$out/$name.img"
    rm -f "$out/$name.img.xz"
    xz -T0 -6 "$out/$name.img"
    (cd "$out" && sha256sum "$name.img.xz" > "$name.img.xz.sha256")
    {
        echo "kernel=$kver"
        echo "kanal=$KANAL"
        echo "built=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "disk_id=0x$id"
    } > "$out/$name.info"
    chown -R "${HOST_UID:-0}:${HOST_GID:-0}" "$out" 2>/dev/null || true
    rm -rf "$rootfs" "$work/kernel.deb"      # Zwischenstand löschen (mehrere GB)
    info "Fertig: $out/$name.img.xz"
}

NEU=nein
case "${1:-}" in
    --im-container) container_main; exit ;;
    --neu)          NEU=ja ;;
    "")             ;;
    *)              fehler "Unbekannte Option: $1 (erlaubt: --neu)" ;;
esac
host_main
