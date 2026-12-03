#!/usr/bin/env bash
# thirdparty.sh – holt Pakete des Herstellers (Raspberry Pi) unverändert für unsere Paketquelle
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Kali hat einige Raspberry-Pi-Werkzeuge nicht (z. B. rpi-eeprom für die Startreihenfolge,
# vcgencmd). Wir bauen sie nicht nach, sondern übernehmen die fertigen Pakete von
# Raspberry Pi OS (Debian 13 „trixie“) unverändert – signaturgeprüft durch apt.
#
# Ablauf: Kali-Container (nativ, ohne Emulation) mit einer eigenen apt-Konfiguration für arm64
# (eigene Paketlisten, leerer Paketstatus) + Raspberry-Pi-Quelle mit Priorität 1.
# Die Paketlisten bleiben in $BUILD_DIR/cache/thirdparty, der nächste Lauf lädt nur Änderungen.
# apt löst die Abhängigkeiten auf: Was Kali selbst hat, kommt von Kali (wird nicht übernommen),
# nur was es ausschließlich bei Raspberry Pi gibt, landet in $BUILD_DIR/out/thirdparty/.
# repo.sh dev nimmt diese Pakete mit in die Paketquelle.
#
# Aufruf: ./build/thirdparty.sh

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
OUT="$BUILD_DIR/out/thirdparty"
# Gewünschte Pakete (Abhängigkeiten ergeben sich automatisch)
PAKETE="${THIRDPARTY_PAKETE:-rpi-eeprom raspi-utils-core}"
RPI_URL="http://archive.raspberrypi.com/debian"
RPI_KEY_URL="https://archive.raspberrypi.com/debian/raspberrypi.gpg.key"
# Fingerabdruck des Raspberry-Pi-Archivschlüssels (Raspberry Pi Archive Signing Key)
RPI_KEY_FPR="${RPI_KEY_FPR:-CF8A1AF502A2AA2D763BAE7E82B129927FA3303E}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    mountpoint -q "$BUILD_DIR" || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    mkdir -p "$OUT" "$BUILD_DIR/cache/thirdparty"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    image="kali-uconsole-thirdparty:$(sha256sum "$dir/Containerfile.thirdparty" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue Container (einmalig)"
        podman build -q -t "$image" -f "$dir/Containerfile.thirdparty" "$dir" >/dev/null
    fi
    info "Hole Raspberry-Pi-Pakete: $PAKETE"
    podman run --rm \
        -v "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/thirdparty.sh:/thirdparty.sh:ro" \
        -v "$OUT:/out" -v "$BUILD_DIR/cache/thirdparty:/cache" \
        -e PAKETE -e RPI_URL -e RPI_KEY_URL -e RPI_KEY_FPR \
        "$image" bash /thirdparty.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb
    exit 0
fi

# ---------------- im Container ----------------
export DEBIAN_FRONTEND=noninteractive
# Der Archivschlüssel von Raspberry Pi ist noch mit SHA-1 an seine Kennung gebunden. Kalis
# Prüfprogramm sqv lehnt das seit 01.02.2026 ab („SHA1 is not considered secure“).
# Nur hier im Wegwerf-Container wird die SHA-1-Frist in apts Sequoia-Richtlinie verlängert –
# die Signaturen werden weiterhin geprüft. Auf der uConsole kommt nichts direkt von
# Raspberry Pi, sondern alles über unsere eigene, mit ed25519 signierte Paketquelle.
richtlinie=/usr/share/apt/default-sequoia.config
[[ -f $richtlinie ]] || fehler "$richtlinie fehlt – apt-Version prüfen"
mkdir -p /etc/crypto-policies/back-ends
sed -E '/^[[:space:]]*sha1\.second_preimage_resistance/ s/[0-9]{4}-[0-9]{2}-[0-9]{2}/2030-01-01/' \
    "$richtlinie" > /etc/crypto-policies/back-ends/apt-sequoia.config
grep -q '^[[:space:]]*sha1\.second_preimage_resistance.*2030-01-01' /etc/crypto-policies/back-ends/apt-sequoia.config \
    || { grep -n sha1 "$richtlinie" >&2; fehler "SHA-1-Eintrag in $richtlinie nicht gefunden"; }

info "Raspberry-Pi-Schlüssel prüfen"
curl -fsSL "$RPI_KEY_URL" | gpg --dearmor > /usr/share/keyrings/raspberrypi.gpg
fpr=$(gpg --show-keys --with-colons /usr/share/keyrings/raspberrypi.gpg | awk -F: '$1 == "fpr" { print $10; exit }')
[[ $fpr == "$RPI_KEY_FPR" ]] || fehler "Unerwarteter Schlüssel ($fpr) – Fingerabdruck auf raspberrypi.com prüfen, ggf. RPI_KEY_FPR setzen"

# Eigene apt-Umgebung für arm64: nichts gilt als installiert, Listen im Zwischenspeicher
A=/cache/apt; mkdir -p "$A/lists/partial" "$A/archives/partial" "$A/etc/preferences.d"
: > "$A/status"
cat > "$A/etc/sources.list" <<EOF
deb http://http.kali.org/kali kali-rolling main
deb [signed-by=/usr/share/keyrings/raspberrypi.gpg] $RPI_URL trixie main
EOF
# Raspberry Pi nur, wenn Kali das Paket nicht hat
cat > "$A/etc/preferences.d/raspberrypi" <<'EOF'
Package: *
Pin: origin archive.raspberrypi.com
Pin-Priority: 1
EOF
cat > "$A/apt.conf" <<EOF
APT::Architecture "arm64";
APT::Architectures { "arm64"; };
Dir::State::status "$A/status";
Dir::State::Lists "$A/lists";
Dir::Cache "$A";
Dir::Cache::archives "$A/archives";
Dir::Etc::SourceList "$A/etc/sources.list";
Dir::Etc::SourceParts "/nonexistent";
Dir::Etc::Preferences "/nonexistent";
Dir::Etc::PreferencesParts "$A/etc/preferences.d";
Debug::NoLocking "true";
APT::Sandbox::User "root";   # Ziel /out gehört dem Build-Benutzer, nicht _apt
EOF
export APT_CONFIG="$A/apt.conf"
info "Paketlisten aktualisieren"
apt-get update -qq

# Welche Pakete würde apt von Raspberry Pi holen?
# shellcheck disable=SC2086
mapfile -t uris < <(apt-get install -y --no-install-recommends --print-uris $PAKETE \
    | grep -o "'[^']*archive\.raspberrypi\.com[^']*\.deb'" | tr -d "'")
for p in $PAKETE; do
    printf '%s\n' "${uris[@]}" | grep -q "/${p}_" || fehler "$p kommt nicht von Raspberry Pi (oder fehlt) – Liste prüfen"
done
rm -f /out/*.deb
cd /out
for u in "${uris[@]}"; do
    d=$(basename "$u"); d=${d//%/\\x}; printf -v d '%b' "$d"; info "  $d"
done
# apt-get download prüft gegen die signierte Paketliste
# shellcheck disable=SC2046
# Dateinamen sind URL-kodiert (%2b = +, %7e = ~, %3a = :) → Paket=Version
ziele=()
for u in "${uris[@]}"; do
    d=$(basename "$u"); d=${d//%/\\x}; printf -v d '%b' "$d"
    ziele+=("$(sed -E 's/^([^_]+)_([^_]+)_.*/\1=\2/' <<< "$d")")
done
apt-get download -qq "${ziele[@]}"
