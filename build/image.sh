#!/usr/bin/env bash
# image.sh – baut das Kali-Image für den ClockworkPi uConsole (CM5)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Voraussetzungen auf dem Build-Rechner (x86-64-Debian):
#   sudo apt install podman qemu-user-binfmt     (bei älteren Systemen: qemu-user-static)
#   vorher ./build/kernel.sh  → Kernel-Paket in $BUILD_DIR/out/kernel/
#
# Ergebnis: $BUILD_DIR/out/image/kali-uconsole-cm5-DATUM.img.xz (+ .sha256)
# Aufbau:   Boot FAT32 1 GiB  |  Root Btrfs mit Subvolumes @, @home, @log, @snapshots
#
# Der Build braucht Loop-Geräte und läuft deshalb mit sudo in einem privilegierten Container.

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
MIRROR="${MIRROR:-http://kali.download/kali}"
BOOT_MB=1024
CONTAINER_IMAGE="kali-uconsole-image:$(sha256sum "$(dirname "${BASH_SOURCE[0]}")/Containerfile.image" | cut -c1-12)"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mWARNUNG:\033[0m %s\n' "$*" >&2; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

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
    local bf=/proc/sys/fs/binfmt_misc/qemu-aarch64
    [[ -f $bf ]] || fehler "arm64-Emulation fehlt: sudo apt install qemu-user-binfmt (oder qemu-user-static)"
    grep -q '^flags:.*F' "$bf" || fehler "arm64-Emulation ohne F-Flag – funktioniert nicht im Container. Bitte qemu-user-binfmt/qemu-user-static installieren."

    # Build-Platte: eigener Datenträger, per fstab unter $BUILD_DIR (siehe build/README.md)
    if ! mountpoint -q "$BUILD_DIR"; then
        info "Hänge Build-Platte unter $BUILD_DIR ein"
        sudo mount "$BUILD_DIR" 2>/dev/null \
            || fehler "Build-Platte nicht eingehängt: $BUILD_DIR ist kein Mountpoint (Platte angesteckt? fstab-Eintrag?)"
    fi
    ls "$BUILD_DIR"/out/kernel/linux-image-*-uconsole_*_arm64.deb >/dev/null 2>&1 \
        || fehler "Kein Kernel-Paket in $BUILD_DIR/out/kernel/ – zuerst ./build/kernel.sh ausführen."
    # Kernel-Paket muss neuer sein als die letzte Änderung an kernel/ im Repo
    local deb_zeit repo_zeit
    deb_zeit=$(stat -c %Y "$(ls -t "$BUILD_DIR"/out/kernel/linux-image-*-uconsole_*_arm64.deb | head -1)")
    repo_zeit=$(git -C "$REPO_DIR" log -1 --format=%ct -- kernel/ 2>/dev/null || echo 0)
    if (( repo_zeit > deb_zeit )) && [[ -z ${KERNEL_ALT_OK:-} ]]; then
        fehler "Kernel-Paket ist älter als die letzte Änderung in kernel/ – zuerst ./build/kernel.sh ausführen (bewusst überspringen: KERNEL_ALT_OK=1)."
    fi
    local frei_gb=$(( $(df --output=avail -k "$BUILD_DIR" | tail -1) / 1024 / 1024 ))
    (( frei_gb >= 20 )) || fehler "Nur ${frei_gb} GB frei in $BUILD_DIR, mindestens 20 GB nötig."

    if ! sudo podman image exists "$CONTAINER_IMAGE"; then
        info "Baue Image-Container (einmalig)"
        sudo podman build --network=host -t "$CONTAINER_IMAGE" -f "$REPO_DIR/build/Containerfile.image" "$REPO_DIR/build"
    fi

    # --network=host: das Root-Netz von podman (Bridge) ist auf vielen Desktops blockiert
    info "Starte Image-Build (dauert – arm64 wird emuliert)"
    local tty=(); [[ -t 0 ]] && tty=(-it)
    sudo podman run --rm "${tty[@]}" --privileged --network=host \
        -v /dev:/dev \
        -v "$REPO_DIR:/repo:ro" \
        -v "$BUILD_DIR:/work" \
        -e MIRROR -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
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
    for (( i=${#MOUNTS[@]}-1; i>=0; i-- )); do umount "${MOUNTS[i]}" 2>/dev/null || true; done
    for l in "${LOOPS[@]}"; do losetup -d "$l" 2>/dev/null || true; done
}
einhaengen() { mount "$@"; MOUNTS+=("${@: -1}"); }

container_main() {
    trap aufraeumen EXIT
    local work=/work/image out=/work/out/image
    local rootfs=$work/rootfs
    mkdir -p "$work" "$out"

    # --- Kernel-Paket ----------------------------------------------------------
    local deb; deb=$(ls /work/out/kernel/linux-image-*-uconsole_*_arm64.deb | sort -V | tail -1)
    local kver; kver=$(basename "$deb" | sed -E 's/^linux-image-([^_]+)_.*/\1/')
    cp "$deb" "$work/kernel.deb"
    info "Kernel: $kver"

    # --- Root-Dateisystem mit mmdebstrap ----------------------------------------
    info "Erzeuge Kali-Root-Dateisystem (arm64)"
    rm -rf "$rootfs"
    local basis; basis=$(grep -vE '^\s*(#|$)' /repo/config/packages-base.txt | paste -sd, -)
    mmdebstrap --mode=root --variant=important --architectures=arm64 \
        --keyring=/usr/share/keyrings/kali-archive-keyring.gpg \
        --include="kali-archive-keyring,$basis" \
        --customize-hook='bash /repo/build/image-customize.sh "$1"' \
        kali-rolling "$rootfs" \
        "deb $MIRROR kali-rolling main contrib non-free non-free-firmware"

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
    local bt="$ziel/boot/firmware" b="$ziel/boot/firmware/uconsole" mod="$rootfs/usr/lib/linux-image-$kver"
    mkdir -p "$b"
    if gzip -t "$rootfs/boot/vmlinuz-$kver" 2>/dev/null; then
        gzip -dc "$rootfs/boot/vmlinuz-$kver" > "$b/kernel_2712.img"
    else
        cp "$rootfs/boot/vmlinuz-$kver" "$b/kernel_2712.img"
    fi
    mkdir -p "$b/overlays"
    find "$mod" -name 'bcm2712*.dtb' -exec cp {} "$b/" \;
    find "$mod" -path '*overlays*' \( -name '*.dtbo' -o -name 'overlay_map.dtb' -o -name README \) -exec cp {} "$b/overlays/" \;
    # Ohne README ignoriert die Firmware os_prefix für Overlays
    [[ -f "$b/overlays/README" ]] || echo "uConsole: Overlays für diesen Kernel" > "$b/overlays/README"
    [[ -f "$b/overlays/clockworkpi-uconsole-cm5.dtbo" ]] || fehler "uConsole-Overlay fehlt im Kernel-Paket"
    cp /repo/config/config.txt "$bt/config.txt"
    echo "console=tty1 root=PARTUUID=${id}-02 rootfstype=btrfs rootflags=subvol=@ rootwait fsck.repair=yes loglevel=3 systemd.gpt_auto=0" > "$b/cmdline.txt"
    cp "$b/cmdline.txt" "$bt/cmdline.txt"     # Vorlage für den Kernel-Hook
    echo "$kver" > "$b/uconsole-kernel-version"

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
    local name="kali-uconsole-cm5-$(date +%Y%m%d)"
    info "Packe $name.img.xz (dauert einige Minuten)"
    mv "$img" "$out/$name.img"
    rm -f "$out/$name.img.xz"
    xz -T0 -6 "$out/$name.img"
    (cd "$out" && sha256sum "$name.img.xz" > "$name.img.xz.sha256")
    {
        echo "kernel=$kver"
        echo "built=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "disk_id=0x$id"
    } > "$out/$name.info"
    chown -R "${HOST_UID:-0}:${HOST_GID:-0}" "$out" 2>/dev/null || true
    rm -rf "$rootfs" "$work/kernel.deb"      # Zwischenstand löschen (mehrere GB)
    info "Fertig: $out/$name.img.xz"
}

if [[ ${1:-} == --im-container ]]; then container_main; else host_main; fi
