#!/usr/bin/env bash
# sdrangel-wisdom.sh – berechnet die FFT-Pläne für SDRangel vorab und packt sie als .deb
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# SDRangel lässt FFTW bei jedem Start den schnellsten Rechenweg suchen (FFTW_PATIENT). Kalis FFTW
# misst auf arm64 mit einer langsamen Uhr: Das dauert auf dem CM5 rund 5 Minuten, so lange steht
# nur das Startbild da („allocate FFTs …“). Jede weitere Größe (Demodulatoren, Spektrum) hält das
# Programm noch einmal minutenlang an.
# FFTW kann das Ergebnis speichern („wisdom“). Hier wird es einmal für alle gängigen Größen erzeugt;
# der Starter aus uconsole-sdrangel gibt die Datei mit „-w“ an SDRangel weiter.
#
# Die Datei gilt nur für genau die FFTW-Version, mit der sie erzeugt wurde. Aktualisiert Kali
# FFTW, meldet versionen.sh das, dann neu bauen. Die Paketversion ist die FFTW-Version.
#
# Aufruf: ./build/sdrangel-wisdom.sh        (muss auf arm64 laufen: GitHub Actions; etwa 1 Stunde)
#   VOR_BIS=15 RUECK_BIS=13                 größte Größe als Zweierpotenz (32768 vorwärts, 8192 rückwärts)

set -euo pipefail

VOR_BIS="${VOR_BIS:-15}"
RUECK_BIS="${RUECK_BIS:-13}"
PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/sdrangel-wisdom"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    # Unter qemu wären die Messungen sinnlos
    [[ $(uname -m) == aarch64 ]] || fehler "Nur auf einem arm64-Rechner: über „Software bauen“ bei GitHub starten"
    [[ -n ${GITHUB_ACTIONS:-} ]] || mountpoint -q "$BUILD_DIR" \
        || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    mkdir -p "$OUT"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    image="kali-uconsole-sdrangel-wisdom:$(date -u +%Y%m%d)"     # täglich neu, damit FFTW aktuell ist
    podman image exists "$image" \
        || podman build -q --pull -t "$image" -f "$dir/Containerfile.sdrangel-wisdom" "$dir" >/dev/null
    info "Berechne FFT-Pläne (vorwärts bis 2^$VOR_BIS, rückwärts bis 2^$RUECK_BIS) – dauert"
    podman run --rm -v "$dir/sdrangel-wisdom.sh:/bau.sh:ro" -v "$OUT:/out" \
        -e VOR_BIS="$VOR_BIS" -e RUECK_BIS="$RUECK_BIS" -e PKG_REVISION="$PKG_REVISION" \
        "$image" bash /bau.sh --im-container
    chown -R "$(stat -c %u:%g "$BUILD_DIR")" "$OUT" 2>/dev/null || true
    info "Fertig:"; ls -lh "$OUT"/*.deb
    exit 0
fi

# ---------------- im Container ----------------
T=$(mktemp -d)
cat > "$T/plan.py" <<'PY'
import ctypes as C, sys, time
f = C.CDLL("libfftw3f.so.3")
f.fftwf_malloc.restype = C.c_void_p; f.fftwf_malloc.argtypes = [C.c_size_t]
f.fftwf_plan_dft_1d.restype = C.c_void_p
f.fftwf_plan_dft_1d.argtypes = [C.c_int, C.c_void_p, C.c_void_p, C.c_int, C.c_uint]
PATIENT, NUR_WISDOM = 1 << 5, 1 << 21
def plan(n, vorz, art):      # wie SDRangel: getrennte Puffer aus fftwf_malloc
    return f.fftwf_plan_dft_1d(n, f.fftwf_malloc(8 * n), f.fftwf_malloc(8 * n), vorz, art)
def groessen(bis): return [1 << i for i in range(6, int(bis) + 1)]
was = sys.argv[1]
if was == "version":
    print(C.string_at(C.addressof(C.c_char.in_dll(f, "fftwf_version"))).decode())
elif was == "rechnen":       # rechnen -1|1 BIS DATEI
    for n in groessen(sys.argv[3]):
        t = time.time(); ok = plan(n, int(sys.argv[2]), PATIENT)
        print(f"  {'vorwärts' if sys.argv[2] == '-1' else 'rückwärts'} {n}: {time.time() - t:.0f} s", flush=True)
        if not ok: sys.exit("Plan fehlgeschlagen")
    if not f.fftwf_export_wisdom_to_filename(sys.argv[4].encode()): sys.exit("Speichern fehlgeschlagen")
elif was == "vereinen":      # vereinen ZIEL DATEI …
    for d in sys.argv[3:]:
        if not f.fftwf_import_wisdom_from_filename(d.encode()): sys.exit("Unlesbar: " + d)
    if not f.fftwf_export_wisdom_to_filename(sys.argv[2].encode()): sys.exit("Speichern fehlgeschlagen")
elif was == "pruefen":       # pruefen DATEI VOR_BIS RUECK_BIS – jeder Plan muss allein aus der Datei kommen
    if not f.fftwf_import_wisdom_from_filename(sys.argv[2].encode()): sys.exit("Unlesbar")
    for vorz, bis in ((-1, sys.argv[3]), (1, sys.argv[4])):
        for n in groessen(bis):
            if not plan(n, vorz, PATIENT | NUR_WISDOM): sys.exit(f"Fehlt in der Datei: {n} ({vorz})")
PY
fftw=$(python3 "$T/plan.py" version)                      # fftw-3.3.11-neon
info "Bibliothek: $fftw"
version=$(sed -E 's/^fftw-([0-9.]+).*/\1/' <<< "$fftw")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "FFTW-Version nicht erkannt: $fftw"

python3 "$T/plan.py" rechnen -1 "$VOR_BIS"   "$T/vor"   & p1=$!
python3 "$T/plan.py" rechnen  1 "$RUECK_BIS" "$T/rueck" & p2=$!
wait "$p1" || fehler "Berechnung vorwärts fehlgeschlagen"
wait "$p2" || fehler "Berechnung rückwärts fehlgeschlagen"
P="$T/paket"; ziel="$P/usr/share/sdrangel-wisdom/fftw-wisdom"
mkdir -p "$P/DEBIAN" "${ziel%/*}"
python3 "$T/plan.py" vereinen "$ziel" "$T/vor" "$T/rueck"
python3 "$T/plan.py" pruefen "$ziel" "$VOR_BIS" "$RUECK_BIS" || fehler "Datei unvollständig"
info "Kennung: $(head -1 "$ziel")"

cat > "$P/DEBIAN/control" <<EOF
Package: sdrangel-wisdom
Version: $version-$PKG_REVISION
Architecture: $(dpkg --print-architecture)
Maintainer: soocc-crypto <soocc-crypto@users.noreply.github.com>
Section: hamradio
Priority: optional
Description: vorberechnete FFT-Pläne für SDRangel (ClockworkPi uConsole)
 SDRangel sucht sonst bei jedem Start minutenlang nach dem schnellsten
 Rechenweg. Die Datei gilt für FFTW $version und wird vom Starter aus
 uconsole-sdrangel benutzt.
EOF
chmod -R u=rwX,go=rX "$P"
rm -f /out/sdrangel-wisdom_*.deb
dpkg-deb --root-owner-group --build "$P" "/out/sdrangel-wisdom_$version-${PKG_REVISION}_$(dpkg --print-architecture).deb" >/dev/null
