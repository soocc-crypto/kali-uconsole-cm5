#!/bin/bash
# image-customize.sh – uConsole-Anpassungen im Grundsystem ($1 = Root-Dateisystem)
# Wird von image.sh aufgerufen, wenn proc/sys/dev und der Paket-Zwischenspeicher eingehängt sind.
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail
T="$1"
LOG=/work/out/image/build-packages.log
im() { chroot "$T" env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"; }
info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

# --- Kernel und eigene Pakete aus dem freigegebenen Kanal ---------------------------
# Nichts davon wird hier gebaut: Das Image bekommt genau den Stand, den auch apt auf dem
# Gerät sieht. Die Quelle ist nur für diesen Schritt da, danach gilt die aus uconsole-base.
KANAL="${KANAL:-stable}"
[ "$KANAL" = testing ] && META=7 || META=lts
info "Installiere Kernel und eigene Pakete aus dem Kanal $KANAL"
SCHLUESSEL=/usr/share/keyrings/uconsole-build.gpg
BAUQUELLE=/etc/apt/sources.list.d/uconsole-build.sources
install -m644 /work/cache/uconsole-archive-keyring.gpg "$T$SCHLUESSEL"
cat > "$T$BAUQUELLE" <<EOF
Types: deb
URIs: $QUELLE/
Suites: $KANAL
Components: main
Signed-By: $SCHLUESSEL
EOF
im apt-get update
im apt-get install -y "linux-image-uconsole-$META"
im apt-get install -y uconsole-base uconsole-ctl uconsole-tools
# Nur Empfehlung: Ändert Kali eine Bibliothek, soll daran nicht das ganze Image scheitern
im apt-get install -y rpi-eeprom || info "WARNUNG: rpi-eeprom nicht installierbar – Startreihenfolge im Menü geht nicht"
rm -f "$T$BAUQUELLE" "$T$SCHLUESSEL"
im dpkg-query -W uconsole-base uconsole-ctl uconsole-tools "linux-image-uconsole-$META"

# --- Kanal der Paketquelle im Image ------------------------------------------------
# uconsole-base liefert die Quelle mit „Suites: stable“. Für ein Testing-Image muss sie
# umgestellt werden, sonst holt sich das Gerät beim ersten Upgrade den LTS-Kernel zurück.
if [ "$KANAL" != stable ]; then
    info "Paketquelle im Image auf $KANAL stellen"
    sed -i "s/^Suites:.*/Suites: $KANAL/" "$T/etc/apt/sources.list.d/uconsole.sources"
    im /usr/lib/uconsole/large-source
fi

# --- optionale Pakete einzeln, Fehler nur protokollieren -------------------------
info "Installiere optionale Pakete"
: > "$LOG"
grep -vE '^\s*(#|$)' /repo/config/packages-optional.txt | while read -r paket; do
    if im apt-get install -y "$paket" >>"$LOG" 2>&1; then
        echo "OK      $paket" | tee -a "$LOG"
    else
        echo "FEHLT   $paket" | tee -a "$LOG"
    fi
done

# --- Systemdateien, die nur ins Image gehören (alles andere liefert uconsole-base) ---
info "Kopiere Systemdateien"
cp -r /repo/config/system/. "$T/"

# --- Name, Sprache, Zeit ---------------------------------------------------------
echo uconsole > "$T/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tuconsole\n::1\t\tlocalhost ip6-localhost ip6-loopback\n' > "$T/etc/hosts"
sed -i 's/^# *\(en_US.UTF-8 UTF-8\)/\1/' "$T/etc/locale.gen"
im locale-gen
echo 'LANG=en_US.UTF-8' > "$T/etc/default/locale"
ln -sf /usr/share/zoneinfo/Etc/UTC "$T/etc/localtime"
echo Etc/UTC > "$T/etc/timezone"

# --- Ersteinrichtung statt Standardbenutzer ---------------------------------------
# Kein kali/kali: Benutzer, Passwörter, Sprache, WLAN und Desktop fragt
# uconsole-firstboot beim ersten Start ab. Root bleibt bis dahin gesperrt.
im passwd -l root
# SSH-Schlüssel nicht im Image (sonst hätte jede uConsole dieselben) – die Ersteinrichtung erzeugt neue
rm -f "$T"/etc/ssh/ssh_host_*

# --- Dienste ---------------------------------------------------------------------
im systemctl enable NetworkManager.service uconsole-resize.service uconsole-firstboot.service || true
im systemctl enable bluetooth.service 2>/dev/null || true
im systemctl disable ssh.service 2>/dev/null || true   # SSH an/aus entscheidet die Ersteinrichtung

# --- Aufräumen (apt-get clean macht image.sh nach dem Aushängen des Zwischenspeichers) ---
rm -rf "$T/var/lib/apt/lists/"*
: > "$T/etc/machine-id"
info "Anpassung fertig"
