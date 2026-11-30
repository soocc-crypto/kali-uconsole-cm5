#!/bin/bash
# image-customize.sh – wird von mmdebstrap als --customize-hook aufgerufen ($1 = Root-Dateisystem)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail
T="$1"
LOG=/work/out/image/build-pakete.log
im() { chroot "$T" env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"; }
info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

# --- eigener Kernel ------------------------------------------------------------
info "Installiere uConsole-Kernel"
cp /work/image/kernel.deb "$T/tmp/kernel.deb"
im apt-get install -y /tmp/kernel.deb
rm -f "$T/tmp/kernel.deb"

# --- optionale Pakete einzeln, Fehler nur protokollieren -------------------------
info "Installiere optionale Pakete"
: > "$LOG"
grep -vE '^\s*(#|$)' /repo/config/pakete-optional.txt | while read -r paket; do
    if im apt-get install -y "$paket" >>"$LOG" 2>&1; then
        echo "OK      $paket" | tee -a "$LOG"
    else
        echo "FEHLT   $paket" | tee -a "$LOG"
    fi
done

# --- Systemdateien aus dem Repository --------------------------------------------
info "Kopiere Systemdateien"
cp -r /repo/config/system/. "$T/"
chmod 755 "$T/usr/local/sbin/uconsole-resize"
install -D -m755 /repo/kernel/hooks/zz-uconsole-firmware "$T/etc/kernel/postinst.d/zz-uconsole-firmware"
install -D -m755 /repo/kernel/hooks/zz-uconsole-firmware "$T/etc/kernel/postrm.d/zz-uconsole-firmware"

# --- Name, Sprache, Zeit ---------------------------------------------------------
echo uconsole > "$T/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tuconsole\n::1\t\tlocalhost ip6-localhost ip6-loopback\n' > "$T/etc/hosts"
sed -i 's/^# *\(en_US.UTF-8 UTF-8\)/\1/' "$T/etc/locale.gen"
im locale-gen
echo 'LANG=en_US.UTF-8' > "$T/etc/default/locale"
ln -sf /usr/share/zoneinfo/Etc/UTC "$T/etc/localtime"
echo Etc/UTC > "$T/etc/timezone"

# --- Benutzer kali / kali (Kali-Standard) ----------------------------------------
info "Lege Benutzer kali an"
gruppen=""
for g in sudo adm dialout plugdev netdev video audio input bluetooth i2c spi gpio render; do
    im getent group "$g" >/dev/null && gruppen+="${gruppen:+,}$g"
done
im useradd -m -s /usr/bin/zsh -G "$gruppen" kali 2>/dev/null || im useradd -m -s /bin/bash -G "$gruppen" kali
echo 'kali:kali' | im chpasswd

# --- Dienste ---------------------------------------------------------------------
im systemctl enable NetworkManager.service uconsole-resize.service || true
im systemctl enable bluetooth.service 2>/dev/null || true
im systemctl disable ssh.service 2>/dev/null || true   # SSH installiert, aber aus (Passwort ist kali/kali)

# GPT-Erkennung abschalten: Wir nutzen MBR, der Generator meldet sonst bei jedem Start einen Fehler
mkdir -p "$T/etc/systemd/system-generators"
ln -sf /dev/null "$T/etc/systemd/system-generators/systemd-gpt-auto-generator"

# Kein Ruhezustand: Der Pi-Kernel unterstützt ihn nicht, Desktops sollen ihn nicht anbieten
install -D -m644 /dev/stdin "$T/etc/systemd/sleep.conf.d/uconsole.conf" <<'EOF'
[Sleep]
AllowSuspend=no
AllowHibernation=no
AllowHybridSleep=no
AllowSuspendThenHibernate=no
EOF

# smartd nur starten, wenn eine NVMe da ist (SD-Karten haben kein SMART)
install -D -m644 /dev/stdin "$T/etc/systemd/system/smartmontools.service.d/uconsole.conf" <<'EOF'
[Unit]
ConditionPathExistsGlob=/dev/nvme[0-9]*
EOF

# --- Aufräumen -------------------------------------------------------------------
im apt-get clean
rm -rf "$T/var/lib/apt/lists/"*
: > "$T/etc/machine-id"
info "Anpassung fertig"
