#!/usr/bin/env bash
# thirdparty.sh – holt fremde Pakete unverändert für unsere Paketquelle
#                 (Raspberry Pi; Meshtastic über den openSUSE Build Service)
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
# nur was es ausschließlich bei Raspberry Pi bzw. Meshtastic gibt, landet in $BUILD_DIR/out/thirdparty/.
#
# Meshtastic (meshtasticd): Paketquelle des Projekts auf download.opensuse.org, Kanal „beta“
# (= Releases). Zuerst Debian_13; passen die Abhängigkeiten nicht zu Kali, Debian_Testing.
# Der Schlüssel des OBS-Projekts network:Meshtastic wird gegen MESH_KEY_FPR geprüft
# (zuerst gesehen am 04.12.2026).
# repo.sh dev nimmt diese Pakete mit in die Paketquelle. Neue Versionen meldet versionen.sh,
# geholt werden sie über „Software bauen“ (thirdparty) oder „Alles Neue bauen“.
#
# Aufruf: ./build/thirdparty.sh

set -euo pipefail

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
# Build-Platte wird beim ersten Zugriff eingehängt (Automount): anstoßen und kurz warten,
# bis sie beschreibbar ist – sonst scheitert das erste mkdir mit „Keine Berechtigung“
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/thirdparty"
# Gewünschte Pakete (Abhängigkeiten ergeben sich automatisch)
PAKETE="${THIRDPARTY_PAKETE:-rpi-eeprom raspi-utils-core}"
RPI_URL="http://archive.raspberrypi.com/debian"
RPI_KEY_URL="https://archive.raspberrypi.com/debian/raspberrypi.gpg.key"
# Fingerabdruck des Raspberry-Pi-Archivschlüssels (Raspberry Pi Archive Signing Key)
RPI_KEY_FPR="${RPI_KEY_FPR:-CF8A1AF502A2AA2D763BAE7E82B129927FA3303E}"
MESH_PAKETE="${MESH_PAKETE:-meshtasticd}"
MESH_URL="https://download.opensuse.org/repositories/network:/Meshtastic:/beta"
MESH_DISTS="${MESH_DISTS:-Debian_13 Debian_Testing}"
MESH_KEY_FPR="${MESH_KEY_FPR:-426AA6B0285C2096B70D9FC2528423A469A77D9A}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    # In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
    [[ -n ${GITHUB_ACTIONS:-} ]] || mountpoint -q "$BUILD_DIR" \
        || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    mkdir -p "$OUT" "$BUILD_DIR/cache/thirdparty"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # Container immer in der Architektur des Rechners (nativ, ohne Emulation)
    arch=$(podman info --format '{{.Host.Arch}}')
    image="kali-uconsole-thirdparty-$arch:$(sha256sum "$dir/Containerfile.thirdparty" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue Container (einmalig)"
        podman build -q --platform "linux/$arch" -t "$image" -f "$dir/Containerfile.thirdparty" "$dir" >/dev/null
    fi
    info "Hole fremde Pakete: $PAKETE $MESH_PAKETE"
    podman run --rm --platform "linux/$arch" \
        -v "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/thirdparty.sh:/thirdparty.sh:ro" \
        -v "$OUT:/out" -v "$BUILD_DIR/cache/thirdparty:/cache" \
        -e THIRDPARTY_PAKETE="$PAKETE" -e RPI_KEY_FPR="$RPI_KEY_FPR" \
        -e MESH_PAKETE="$MESH_PAKETE" -e MESH_DISTS="$MESH_DISTS" -e MESH_KEY_FPR="$MESH_KEY_FPR" \
        "$image" bash /thirdparty.sh --im-container
    # apt übernimmt das Datum vom Server – „heute geholt“ zählt, sonst übersehen es die Workflows
    touch "$OUT"/*.deb
    # GitHub ersetzt „~“ in Dateinamen durch einen Punkt. Für ci-bau umschreiben, holen.sh macht
    # es rückgängig.
    if [[ -n ${GITHUB_ACTIONS:-} ]]; then
        for f in "$OUT"/*~*.deb; do
            [[ -e $f ]] || continue
            n=${f##*/}; mv "$f" "$OUT/${n//\~/TILDE}"
        done
    fi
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

info "Meshtastic-Schlüssel prüfen"
mesh_dist=${MESH_DISTS%% *}
curl -fsSL "$MESH_URL/$mesh_dist/Release.key" | gpg --dearmor > /usr/share/keyrings/meshtastic.gpg
mfpr=$(gpg --show-keys --with-colons /usr/share/keyrings/meshtastic.gpg | awk -F: '$1 == "fpr" { print $10; exit }')
[[ -n $mfpr ]] || fehler "Meshtastic-Schlüssel nicht lesbar"
[[ $mfpr == "$MESH_KEY_FPR" ]] || fehler "Unerwarteter Meshtastic-Schlüssel ($mfpr) – prüfen, ggf. MESH_KEY_FPR setzen"

# Eigene apt-Umgebung für arm64: nichts gilt als installiert, Listen im Zwischenspeicher
A=/cache/apt; mkdir -p "$A/lists/partial" "$A/archives/partial" "$A/etc/preferences.d"
: > "$A/status"
cat > "$A/etc/sources.list" <<EOF
deb http://http.kali.org/kali kali-rolling main
deb [signed-by=/usr/share/keyrings/raspberrypi.gpg] $RPI_URL trixie main
deb [signed-by=/usr/share/keyrings/meshtastic.gpg] $MESH_URL/@MESH_DIST@/ /
EOF
cp "$A/etc/sources.list" "$A/etc/sources.list.vorlage"
# Raspberry Pi nur, wenn Kali das Paket nicht hat
cat > "$A/etc/preferences.d/raspberrypi" <<'EOF'
Package: *
Pin: origin archive.raspberrypi.com
Pin-Priority: 1

Package: *
Pin: origin download.opensuse.org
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
# Welche Pakete würde apt von Raspberry Pi bzw. Meshtastic holen?
FREMD='(archive\.raspberrypi\.com|download\.opensuse\.org)'
uris=()
for mesh_dist in $MESH_DISTS; do
    sed "s|@MESH_DIST@|$mesh_dist|" "$A/etc/sources.list.vorlage" > "$A/etc/sources.list"
    info "Paketlisten aktualisieren (Meshtastic: $mesh_dist)"
    apt-get update -qq
    # shellcheck disable=SC2086
    if ausgabe=$(apt-get install -y --no-install-recommends --print-uris $PAKETE $MESH_PAKETE 2>&1); then
        mapfile -t uris < <(grep -oE "'[^']*${FREMD}[^']*\.deb'" <<< "$ausgabe" | tr -d "'")
        break
    fi
    info "Meshtastic $mesh_dist passt nicht zu Kali:"; grep -E '^ |E:' <<< "$ausgabe" | head -8 >&2
done
[[ ${#uris[@]} -gt 0 ]] || fehler "Keine passende Meshtastic-Quelle (versucht: $MESH_DISTS)"
for p in $PAKETE; do
    printf '%s\n' "${uris[@]}" | grep -q "raspberrypi.*/${p}_" || fehler "$p kommt nicht von Raspberry Pi (oder fehlt) – Liste prüfen"
done
for p in $MESH_PAKETE; do
    printf '%s\n' "${uris[@]}" | grep -q "opensuse.*/${p}_" || fehler "$p kommt nicht von Meshtastic (oder fehlt) – Liste prüfen"
done
info "Quelle Meshtastic: $mesh_dist"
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
