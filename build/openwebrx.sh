#!/usr/bin/env bash
# openwebrx.sh – baut OpenWebRX+ (Web-SDR, luarvique-Fork) für die uConsole als .deb-Stapel
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later  (openwebrx selbst: AGPL-3.0; csdr/connector: GPL-3.0)
#
# OpenWebRX+ (https://github.com/luarvique/openwebrx) ist ein mehrbenutzerfähiger SDR-Empfänger
# mit Weboberfläche: aufrufen im Browser, auch vom Handy im selben Hotspot. Der „+"-Fork bringt
# viele Decoder gleich mit (DMR/YSF/D-STAR/NXDN, DAB, ACARS/VDL2/HFDL, ADS-B 978, RDS, FLEX/
# POCSAG, HD-Radio …). Das ist kein einzelnes Programm, sondern eine ganze Kette von Projekten,
# die aufeinander aufbauen. Jedes bringt sein eigenes debian/-Verzeichnis mit → wir bauen jedes
# mit dpkg-buildpackage im Kali-arm64-Container (qemu, wie SatDump) und sammeln die .debs ein.
#
# luarvique/… liefert nur fertige Pakete für Bullseye/Bookworm/Ubuntu, nicht für Kali rolling →
# wir bauen alles selbst in unsere eigene, signierte Paketquelle.
#
# Reihenfolge ist wichtig (jedes baut auf dem vorigen auf). Kern-Pakete sind Pflicht; schlägt eins
# fehl, bricht der Build ab. Die Decoder sind „best effort": schlägt einer fehl, geht es mit einer
# Warnung weiter – OpenWebRX läuft dann ohne genau diesen Decoder (es erkennt beim Start selbst,
# was da ist). So liefert ein Lauf immer ein benutzbares OpenWebRX, auch wenn ein Randdecoder zickt.
#
# Ergebnis: $BUILD_DIR/out/openwebrx/*.deb  (repo.sh dev nimmt sie mit; große automatisch in die
# große Paketquelle). Auf dem Gerät startet der Starter aus uconsole-openwebrx den Dienst und
# öffnet die Weboberfläche (SDR-Verriegelung wie bei den anderen SDR-Programmen).
#
# Aufruf:
#   ./build/openwebrx.sh
#   KEEP_BUILD=1 ./build/openwebrx.sh     # nach Abbruch weitermachen (fertige Komponenten überspringen)
#   NUR="csdr pycsdr" ./build/openwebrx.sh  # nur diese Komponenten bauen (zum gezielten Nacharbeiten)

set -euo pipefail

PKG_REVISION="${PKG_REVISION:-$(date -u +%Y%m%d%H%M)}"
JOBS="${JOBS:-$(nproc)}"

BUILD_DIR="${BUILD_DIR:-/srv/uconsole-build}"
if [ -d "$BUILD_DIR" ]; then
    ls "$BUILD_DIR/" >/dev/null 2>&1 || true
    for _ in $(seq 20); do [ -w "$BUILD_DIR" ] && break; sleep 0.5; done
fi
OUT="$BUILD_DIR/out/openwebrx"
CACHE="$BUILD_DIR/cache/openwebrx"
MIN_FREE_GB="${MIN_FREE_GB:-6}"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mHINWEIS:\033[0m %s\n' "$*" >&2; }
fehler(){ printf '\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

# Komponenten-Kette: Name|Repo|Branch|Pflicht(ja/nein)
# Reihenfolge = Baureihenfolge (jede baut auf den davor installierten auf).
# Branch leer = Vorgabe-Zweig des Repos. Pflicht=ja → Abbruch bei Fehler; nein → Warnung + weiter.
KETTE=(
    "csdr|https://github.com/luarvique/csdr|master|ja"
    "pycsdr|https://github.com/luarvique/pycsdr|master|ja"
    "owrx_connector|https://github.com/luarvique/owrx_connector|master|ja"
    "js8py|https://github.com/jketterl/js8py|master|ja"
    "codecserver|https://github.com/jketterl/codecserver|master|nein"
    "digiham|https://github.com/luarvique/digiham|master|nein"
    "pydigiham|https://github.com/luarvique/pydigiham|master|nein"
    "csdr-eti|https://github.com/luarvique/csdr-eti||nein"
    "pycsdr-eti|https://github.com/luarvique/pycsdr-eti||nein"
    "redsea|https://github.com/windytan/redsea|master|nein"
    "libacars|https://github.com/luarvique/libacars|master|nein"
    "acarsdec|https://github.com/luarvique/acarsdec|master|nein"
    "dumpvdl2|https://github.com/luarvique/dumpvdl2|master|nein"
    "dumphfdl|https://github.com/luarvique/dumphfdl|master|nein"
    "dump978|https://github.com/luarvique/dump978|master|nein"
    "nrsc5|https://github.com/luarvique/nrsc5|master|nein"
    "multimon-ng|https://github.com/luarvique/multimon-ng|master|nein"
    "csdr-skimmer|https://github.com/luarvique/csdr-skimmer||nein"
    "openwebrx|https://github.com/luarvique/openwebrx|master|ja"
)

# ---------------------------------------------------------------------------------------------
# Host-Teil: Container bauen und das Skript darin starten (wie satdump.sh).
if [[ ${1:-} != --im-container ]]; then
    command -v podman >/dev/null || fehler "podman fehlt: sudo apt install podman"
    # In GitHub Actions gibt es keine Build-Platte – dort wird im Arbeitsverzeichnis gebaut.
    [[ -n ${GITHUB_ACTIONS:-} ]] || mountpoint -q "$BUILD_DIR" \
        || fehler "Build-Platte nicht eingehängt: $BUILD_DIR"
    # Auf einem arm64-Rechner (GitHub-Actions-Runner) wird nativ gebaut, ohne Emulation.
    if [[ $(dpkg --print-architecture) != arm64 ]]; then
        bf=/proc/sys/fs/binfmt_misc/qemu-aarch64
        [[ -f $bf ]] || fehler "arm64-Emulation fehlt: sudo apt install qemu-user-binfmt"
        grep -q '^flags:.*F' "$bf" || fehler "arm64-Emulation ohne F-Flag – qemu-user-binfmt/qemu-user-static installieren"
    fi
    frei=$(df -BG --output=avail "$BUILD_DIR" | tail -1 | tr -dc 0-9)
    (( frei >= MIN_FREE_GB )) || fehler "Zu wenig Platz auf $BUILD_DIR: ${frei} GB frei, ${MIN_FREE_GB} GB nötig"
    mkdir -p "$OUT" "$CACHE"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    image="kali-uconsole-openwebrx-arm64:$(sha256sum "$dir/Containerfile.openwebrx" | cut -c1-12)"
    if ! podman image exists "$image"; then
        info "Baue arm64-Container (einmalig, über qemu – dauert)"
        podman build -q --platform linux/arm64 -t "$image" -f "$dir/Containerfile.openwebrx" "$dir" >/dev/null
    fi
    info "Baue OpenWebRX+ (arm64 über qemu, $JOBS Jobs) – das ist der größte Build, kann sehr lange dauern"
    info "Abbrechen: in einem zweiten Terminal 'podman kill -a' (Strg+C erreicht den Build über qemu nicht)"
    podman run --rm --platform linux/arm64 \
        -v "$dir/openwebrx.sh:/openwebrx.sh:ro" \
        -v "$OUT:/out" -v "$CACHE:/cache" \
        -e PKG_REVISION -e JOBS="$JOBS" -e KEEP_BUILD -e NUR \
        "$image" bash /openwebrx.sh --im-container
    info "Fertig:"; ls -1 "$OUT"/*.deb 2>/dev/null || warn "keine .deb erzeugt"
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Ab hier läuft alles im arm64-Container.
arch=$(dpkg --print-architecture); [[ $arch == arm64 ]] || fehler "Container ist nicht arm64 ($arch)"
export DEBIAN_FRONTEND=noninteractive
# http.kali.org ist nur ein Umleiter und zeigt manchmal auf einen toten Spiegel (Timeouts). Fest
# auf Kalis offizielles CDN kali.download umstellen – deutlich zuverlässiger.
sed -i 's#\(https\?://\)http\.kali\.org/kali#\1kali.download/kali#g' \
    /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true
# Der Hotspot hat oft kein brauchbares IPv6 → apt rennt in „Network is unreachable" (IPv6) und
# Timeouts. apt hart auf IPv4 zwingen + Wiederholungen; die update selbst mehrfach versuchen,
# damit ein flatternder Spiegel nicht gleich den ganzen Lauf kippt.
mkdir -p /etc/apt/apt.conf.d
printf 'Acquire::ForceIPv4 "true";\nAcquire::Retries "5";\n' > /etc/apt/apt.conf.d/99uconsole-build
for v in 1 2 3 4 5; do
    apt-get update -q && break
    warn "apt-get update Versuch $v fehlgeschlagen (Spiegel/Netz?) – neuer Versuch in 15 s"
    sleep 15
done
# python3-distutils-extra braucht die Kette weiter hinten. python3-pkg-resources falls vorhanden
# (hilft OpenWebRX später zur Laufzeit); je in eigener Zeile, sonst reißt ein fehlendes Paket das
# andere mit. pkg_resources ist bei neuen setuptools/Python 3.14 nicht mehr sicher da → betroffene
# Komponenten werden zusätzlich im Quellcode auf die Stdlib umgestellt (siehe Patch-Block).
apt-get install -y --no-install-recommends python3-distutils-extra >/dev/null 2>&1 || true
apt-get install -y --no-install-recommends python3-pkg-resources   >/dev/null 2>&1 || true
# Einige Decoder (dumpvdl2, dumphfdl …) suchen per cmake glib-2.0, deklarieren das -dev-Paket aber
# nicht in ihren Build-Abhängigkeiten → cmake bricht ab (GLIB2_FOUND leer). Zentral bereitstellen.
# Standard-Debian-Namen, alle in Kali vorhanden; schlägt eins fehl, bricht das die anderen nicht ab.
for p in libglib2.0-dev libsqlite3-dev libzmq3-dev libao-dev zlib1g-dev; do
    apt-get install -y --no-install-recommends "$p" >/dev/null 2>&1 || true
done

# GCC 15 in Kali rolling ist strenger (Template-Rümpfe, C23). Diese C/C++-Projekte sind dafür
# nicht gemacht → Warnungen nicht als Fehler werten (-Wno-error) und kaputte, nie benutzte
# Template-Rümpfe zu Warnungen herabstufen (-fpermissive, nur C++). dpkg-buildpackage reicht
# diese Variablen an den Compiler durch.
export DEB_BUILD_OPTIONS="nocheck parallel=$JOBS"
export DEB_CFLAGS_APPEND="-Wno-error"
export DEB_CXXFLAGS_APPEND="-Wno-error -fpermissive"

# pybuild baut Python-Bindungen (pycsdr, pydigiham, pycsdr-eti) sonst für JEDE unterstützte
# Python-Version. Kali rolling führt schon 3.15 als unterstützt – dagegen bauen die (auf 3.14
# ausgelegten) Bindungen nicht sauber, und OpenWebRX läuft ohnehin nur unter dem Standard-Python3.
# Darum die unterstützten Versionen auf die Standardversion beschränken → jede Bindung genau einmal.
defs=/usr/share/python3/debian_defaults
if [[ -f $defs ]]; then
    defver=$(awk -F'= *' '/^default-version/{print $2; exit}' "$defs")
    [[ -n $defver ]] && sed -i -E "s/^(supported-versions[[:space:]]*=).*/\1 $defver/" "$defs" \
        && info "Python-Bindungen nur für $defver bauen (3.15 & Co. übersprungen)"
fi

WORK=/cache/build
DONE="$WORK/done"
mkdir -p "$WORK" "$DONE"
# Ohne KEEP_BUILD frisch anfangen; mit KEEP_BUILD bereits fertige Komponenten behalten.
if [[ -z ${KEEP_BUILD:-} ]]; then
    rm -rf "$WORK"/*/ "$DONE"/*/ 2>/dev/null || true
fi

gebaut=(); fehlgeschlagen=(); uebersprungen=()

# Eine Komponente bauen: $1 Name, $2 Repo, $3 Branch, $4 Pflicht(ja/nein)
baue_komponente() {
    local name=$1 repo=$2 branch=$3 pflicht=$4
    local src="$WORK/$name" stage="$DONE/$name"

    # NUR=… → nur gewünschte Komponenten (die übrigen überspringen, aber ihre fertigen .debs
    # trotzdem installieren, damit spätere Komponenten sie finden).
    if [[ -n ${NUR:-} ]] && ! printf '%s\n' $NUR | grep -qxF "$name"; then
        if compgen -G "$stage/*.deb" >/dev/null; then
            info "[$name] nicht in NUR – installiere vorhandene .debs und überspringe"
            apt-get install -y --no-install-recommends --allow-downgrades "$stage"/*.deb >/dev/null 2>&1 || true
        fi
        uebersprungen+=("$name"); return 0
    fi

    # KEEP_BUILD: schon fertig? → .debs installieren und überspringen. Ausnahme: explizit in NUR
    # genannte Komponenten werden auch unter KEEP_BUILD neu gebaut (NUR = „diese neu bauen").
    nur_treffer=0; [[ -n ${NUR:-} ]] && printf '%s\n' $NUR | grep -qxF "$name" && nur_treffer=1
    if [[ -n ${KEEP_BUILD:-} ]] && (( ! nur_treffer )) && compgen -G "$stage/*.deb" >/dev/null; then
        info "[$name] bereits gebaut – installiere .debs und überspringe"
        [[ $name != openwebrx ]] && apt-get install -y --no-install-recommends --allow-downgrades "$stage"/*.deb >/dev/null 2>&1 || true
        gebaut+=("$name"); return 0
    fi

    info "[$name] holen ($repo${branch:+ @ $branch})"
    if [[ ! -d $src/.git ]]; then
        rm -rf "$src"
        # Internet läuft über den Handy-Hotspot → kann kurz aussetzen. Darum mehrere Versuche,
        # damit ein kurzer DNS-/Netz-Aussetzer nicht gleich die Komponente kippt.
        ok=0
        for versuch in 1 2 3 4 5; do
            if git clone -q --depth 1 ${branch:+-b "$branch"} "$repo" "$src"; then ok=1; break; fi
            warn "[$name] git clone Versuch $versuch fehlgeschlagen (Netz?) – neuer Versuch in 10 s"
            rm -rf "$src"; sleep 10
        done
        (( ok )) || { warn "[$name] git clone endgültig fehlgeschlagen"; return 1; }
    fi

    # -march=native zielt im qemu-Container auf die falsche CPU (→ SIGILL auf dem CM5). Durch die
    # konkrete CM5-CPU ersetzen. grep ohne Treffer liefert Exit 1 → mit set -e abfangen (|| true).
    { grep -rlZ -- '-march=native' "$src" --include=CMakeLists.txt --include='*.cmake' --include='*.mk' --include=Makefile 2>/dev/null || true; } \
        | xargs -0 -r sed -i 's/-march=native/-mcpu=cortex-a76/g'

    # Komponenten-spezifische Quell-Patches für Python 3.14 (distutils + pkg_resources aus der
    # Standardbibliothek/neuen setuptools entfernt). Jeweils grep-geschützt → idempotent.
    case $name in
        js8py)
            # version.py: distutils.version.StrictVersion gibt es ab Python 3.12 nicht mehr →
            # setup.py braucht nur einen Versions-String.
            vf="$src/js8py/version.py"
            if [[ -f $vf ]] && grep -q distutils "$vf"; then
                ver=$(sed -n 's/^_versionstring = "\(.*\)"/\1/p' "$vf" | head -1); ver=${ver:-0.1.1}
                printf '_versionstring = "%s"\nstrictversion = _versionstring\n' "$ver" > "$vf"
            fi
            # jsc.py: pkg_resources.resource_stream → importlib.resources (Stdlib ab Python 3.9).
            jf="$src/js8py/jsc.py"
            if [[ -f $jf ]] && grep -q pkg_resources "$jf"; then
                sed -i 's/^import pkg_resources$/import importlib.resources/' "$jf"
                sed -i 's#pkg_resources\.resource_stream("js8py", "jsc_map.pickle")#importlib.resources.files("js8py").joinpath("jsc_map.pickle").open("rb")#' "$jf"
            fi
            # python3-pkg-resources steht WÖRTLICH im Depends von debian/control und gibt es in
            # Kali rolling (Python 3.14) nicht mehr → direkt aus dem Depends-Feld streichen. Der
            # Code nutzt pkg_resources nach dem Stdlib-Patch oben ohnehin nicht mehr.
            cf="$src/debian/control"
            if [[ -f $cf ]] && grep -q 'python3-pkg-resources' "$cf"; then
                sed -i -E 's/python3-pkg-resources, ?//g; s/, ?python3-pkg-resources//g' "$cf"
            fi
            # dh_python3 rät bei Namespace-Paketen python3-pkg-resources als Abhängigkeit – die gibt
            # es in Kali rolling (Python 3.14) nicht mehr → das .deb wäre am Gerät nicht installierbar.
            # Raten abschalten; der Code nutzt pkg_resources nach dem Patch oben ohnehin nicht mehr.
            # Die Abhängigkeit kommt nicht vom Import-Raten (das schaltet --no-guessing-deps ab),
            # sondern aus dem .egg-info (Namespace-Paket) → direkt aus den substvars streichen,
            # bevor dh_gencontrol das Control schreibt. Das ist der zuverlässige Hebel.
            rf="$src/debian/rules"
            if [[ -f $rf ]] && ! grep -q 'override_dh_python3' "$rf"; then
                printf '\noverride_dh_python3:\n\tdh_python3 --no-guessing-deps\n' >> "$rf"
            fi
            if [[ -f $rf ]] && ! grep -q 'override_dh_gencontrol' "$rf"; then
                printf '\noverride_dh_gencontrol:\n\tsed -i -E %s debian/*.substvars || true\n\tdh_gencontrol\n' \
                    "'s/python3-pkg-resources, ?//g; s/, ?python3-pkg-resources//g'" >> "$rf"
            fi
            ;;
    esac

    # PyModuleDef-Initializer: GCC 15 (C++) verbietet, designierte (.m_name=) und nicht-designierte
    # Klauseln (PyModuleDef_HEAD_INIT) zu mischen – betrifft die Python-Bindungen (pydigiham,
    # pycsdr-eti). Den Kopf ebenfalls designieren (.m_base = …) → alle Klauseln designiert, in
    # Deklarationsreihenfolge. Idempotent: nach dem Patch beginnt die Zeile mit .m_base, matcht
    # also nicht erneut. -fpermissive fängt genau diesen Fehler nicht ab.
    #
    # Nur dort, wo überhaupt designierte Klauseln stehen. In pycsdr.cpp ist der ganze Initializer
    # unbenannt und damit gültig – der Patch hätte dort die Mischung erst erzeugt.
    while IFS= read -r -d '' f; do
        grep -qE '^[[:space:]]*\.m_[a-z_]+[[:space:]]*=' "$f" || continue
        sed -i 's/^\([[:space:]]*\)PyModuleDef_HEAD_INIT,$/\1.m_base = PyModuleDef_HEAD_INIT,/' "$f"
    done < <(grep -rlZ --include='*.cpp' --include='*.c' -- 'PyModuleDef_HEAD_INIT,' "$src" 2>/dev/null || true)

    # Diese vier Namen gibt es in unserer Paketquelle schon mit anderer Herkunft bzw. höherer
    # Version (szpajder/TLeconte ebenfalls hier gebaut; multimon-ng aus Kali). Damit die luarvique-
    # Variante – die OpenWebRX erwartet – in der Paketquelle immer gewinnt, eine Epoche „1:" an die
    # Version setzen (1:x schlägt jede epochenlose Version). grep-geschützt → idempotent.
    case $name in
        libacars|acarsdec|dumpvdl2|multimon-ng)
            cl="$src/debian/changelog"
            if [[ -f $cl ]] && ! head -1 "$cl" | grep -q '(1:'; then
                sed -i '1 s/(\([0-9]\)/(1:\1/' "$cl"
                info "[$name] Epoche 1: gesetzt (überstimmt die bisherige Variante in der Paketquelle)"
            fi
            ;;
    esac

    [[ -d $src/debian ]] || { warn "[$name] kein debian/-Verzeichnis – kann nicht als .deb gebaut werden"; return 1; }

    info "[$name] Build-Abhängigkeiten installieren (mk-build-deps)"
    if ! ( cd "$src" && mk-build-deps --install --remove \
             --tool='apt-get -y -o Debug::pkgProblemResolver=yes --no-install-recommends' debian/control >/dev/null 2>&1 ); then
        warn "[$name] Build-Abhängigkeiten nicht vollständig auflösbar"; return 1
    fi

    info "[$name] bauen (dpkg-buildpackage)"
    if ! ( cd "$src" && dpkg-buildpackage -us -uc -b -j"$JOBS" ); then
        warn "[$name] Bau fehlgeschlagen"; return 1
    fi

    # dpkg-buildpackage legt die .debs im übergeordneten Verzeichnis ab (hier $WORK). Einsammeln –
    # Debug-Symbol-Pakete (-dbgsym) lassen wir weg (nur groß, auf dem Gerät nicht nötig).
    rm -rf "$stage"; mkdir -p "$stage"
    local f got=0
    for f in "$WORK"/*.deb; do
        [[ -e $f ]] || continue
        case $(basename "$f") in *-dbgsym_*|*dbgsym*) rm -f "$f"; continue;; esac
        mv "$f" "$stage"/; got=1
    done
    rm -f "$WORK"/*.buildinfo "$WORK"/*.changes 2>/dev/null || true
    (( got )) || { warn "[$name] keine .deb erzeugt"; return 1; }

    # Frisch gebaute .debs im Container installieren, damit die folgenden Komponenten sie als
    # Build-Abhängigkeit finden (z. B. braucht pycsdr das soeben gebaute csdr). Die Web-App
    # openwebrx selbst wird nicht installiert – sie ist das Endprodukt.
    if [[ $name != openwebrx ]]; then
        apt-get install -y --no-install-recommends --allow-downgrades "$stage"/*.deb >/dev/null 2>&1 \
            || warn "[$name] .debs ließen sich nicht installieren (spätere Komponenten könnten sie vermissen)"
    fi
    info "[$name] fertig: $(ls -1 "$stage"/*.deb | wc -l) Paket(e)"
    gebaut+=("$name"); return 0
}

for zeile in "${KETTE[@]}"; do
    IFS='|' read -r name repo branch pflicht <<<"$zeile"
    if baue_komponente "$name" "$repo" "$branch" "$pflicht"; then
        continue
    fi
    if [[ $pflicht == ja ]]; then
        fehler "[$name] ist ein Pflicht-Paket und konnte nicht gebaut werden – Abbruch. (Mit KEEP_BUILD=1 nach einer Korrektur weitermachen.)"
    fi
    warn "[$name] übersprungen (optional) – OpenWebRX läuft ohne diesen Decoder weiter"
    fehlgeschlagen+=("$name")
done

# Alle gesammelten .debs nach /out legen.
mkdir -p /out
rm -f /out/*.deb
cp "$DONE"/*/*.deb /out/ 2>/dev/null || fehler "keine .deb zum Ausliefern gefunden"

info "===================== Zusammenfassung ====================="
info "gebaut:        ${gebaut[*]:-–}"
[[ ${#fehlgeschlagen[@]} -gt 0 ]] && warn "nicht gebaut:  ${fehlgeschlagen[*]} (optional, OpenWebRX läuft ohne sie)"
[[ ${#uebersprungen[@]}  -gt 0 ]] && info "übersprungen:  ${uebersprungen[*]} (NUR=…)"
info "Pakete in /out: $(ls -1 /out/*.deb | wc -l)"
ls -1 /out/*.deb
