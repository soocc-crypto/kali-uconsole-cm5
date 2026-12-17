# hermes_guard.py – Root-Freigabe für Hermes Agent auf der uConsole (läuft als root über sudo)
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Der Agent läuft als Benutzer „hermes“ ohne freies sudo. Root gibt es nur über zwei Befehle,
# die sudo ihm erlaubt und die beide hier landen:
#
#   hermes-mission start|status|stop   Auftrag anmelden: Ziele, Werkzeuge, Dauer, Zweck.
#                                      Der Nutzer bestätigt EINMAL per Fenster auf dem Bildschirm.
#   hermes-root BEFEHL …               Befehl als root. Passt er zum laufenden Auftrag (Werkzeug
#                                      im Auftrag, alle IP-Ziele im Auftrag, Zeit nicht um), läuft
#                                      er ohne Rückfrage – in einer eigenen Prozessgruppe
#                                      (hermesroot.slice), die per nftables nur die freigegebenen
#                                      Netze erreicht. Sonst fragt ein Fenster nach diesem einen
#                                      Befehl; ohne Antwort (150 s) wird abgelehnt.
#
# Die Kontrolle liegt bewusst außerhalb des Agenten: Fenster zeichnet root in die Sitzung des
# Nutzers, der Agent hat keinen Zugriff auf Bildschirm oder Eingaben. Auftrag, Protokoll und
# Firewall gehören root. Es gibt keine Verbotsliste – erlaubt ist, was der Nutzer freigibt.

import datetime
import fcntl
import ipaddress
import json
import os
import pwd
import re
import shlex
import shutil
import socket
import subprocess
import sys
import time
import uuid

STATE_DIR = "/var/lib/uconsole-hermes"
MISSION = os.path.join(STATE_DIR, "mission.json")
LOCK = "/run/uconsole-hermes.lock"
LOG_DIR = "/var/log/uconsole-hermes"
LOG = os.path.join(LOG_DIR, "commands.log")
SLICE_MISSION = "hermesroot.slice"    # im Auftrag, mit Netzsperre (kein „-“ im Namen: sonst verschachtelt)
SLICE_SINGLE = "hermesfree.slice"     # einzeln freigegeben, ohne Netzsperre
NFT_TABLE = "uconsole_hermes"
SAFE_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
SAFE_DIRS = SAFE_PATH.split(":")
DIALOG_TIMEOUT = 150                  # Hermes bricht Terminalbefehle nach 180 s ab
MAX_DURATION = 24 * 3600
AGENT_USER = "hermes"
# Werkzeuge, mit denen jeder beliebige Befehl möglich wird – im Fenster deutlich markiert
INTERPRETERS = {"sh", "bash", "dash", "zsh", "fish", "python", "python3", "perl", "ruby", "lua",
                "node", "php", "env", "sudo", "su", "xargs", "busybox", "nice", "nohup",
                "timeout", "setsid", "script", "expect", "tclsh", "awk", "gawk", "find"}


# --- Sprache ---------------------------------------------------------------------------------
def deutsch(lang=None):
    lang = lang or os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES") or os.environ.get("LANG") or ""
    return lang.startswith("de")


def t(de, en, lang=None):
    return de if deutsch(lang) else en


def meldung(de, en):
    print(t(de, en), file=sys.stderr)


# --- Protokoll -------------------------------------------------------------------------------
def protokoll(art, auftrag, text):
    os.makedirs(LOG_DIR, mode=0o750, exist_ok=True)
    zeit = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    text = str(text).replace("\r", "\\r").replace("\n", "\\n")    # eine Zeile je Eintrag
    zeile = f"{zeit} | {art} | {auftrag or '-'} | {text}\n"
    fd = os.open(LOG, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o640)
    with os.fdopen(fd, "a") as f:
        f.write(zeile)
    try:
        subprocess.run(["logger", "-t", "uconsole-hermes", f"{art} {auftrag or '-'} {text}"[:900]],
                       check=False, timeout=5)
    except (OSError, subprocess.SubprocessError):
        pass


# --- Auftrag ---------------------------------------------------------------------------------
def auftrag_laden():
    try:
        with open(MISSION) as f:
            m = json.load(f)
    except (OSError, ValueError):
        return None
    if m.get("end", 0) <= time.time():
        return None
    return m


def auftrag_speichern(m):
    os.makedirs(STATE_DIR, mode=0o700, exist_ok=True)
    tmp = MISSION + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(m, f, indent=1)
    os.replace(tmp, MISSION)


def dauer_lesen(text):
    """30m, 2h, 1h30m, 90 (Minuten) → Sekunden"""
    text = text.strip().lower()
    if re.fullmatch(r"\d+", text):
        return int(text) * 60
    m = re.fullmatch(r"(?:(\d+)\s*h)?\s*(?:(\d+)\s*m(?:in)?)?", text)
    if not m or not any(m.groups()):
        raise ValueError(text)
    return int(m.group(1) or 0) * 3600 + int(m.group(2) or 0) * 60


def ziele_lesen(liste):
    """Netze/IPs/Hostnamen → (Anzeige, Netze). Hostnamen werden jetzt aufgelöst."""
    anzeige, netze = [], []
    for roh in liste:
        z = roh.strip()
        if not z:
            continue
        if z.lower() in ("any", "alle", "all", "*"):
            netze += ["0.0.0.0/0", "::/0"]
            anzeige.append(t("ALLE Adressen (ganzes Internet)", "ALL addresses (entire internet)"))
            continue
        try:
            n = ipaddress.ip_network(z, strict=False)
            netze.append(str(n))
            anzeige.append(str(n))
            continue
        except ValueError:
            pass
        if not re.fullmatch(r"[A-Za-z0-9.-]{1,253}", z):
            raise ValueError(z)
        try:
            ips = sorted({ai[4][0] for ai in socket.getaddrinfo(z, None)})
        except socket.gaierror:
            raise ValueError(z) from None
        for ip in ips:
            netze.append(str(ipaddress.ip_network(ip)))
        anzeige.append(f"{z} ({', '.join(ips)})")
    return anzeige, netze


def werkzeuge_lesen(liste):
    ws = []
    for roh in liste:
        w = roh.strip()
        if not w:
            continue
        if w in ("*", "any", "alle", "all"):
            ws.append("*")
            continue
        if not re.fullmatch(r"[A-Za-z0-9._+-]{1,64}", w):
            raise ValueError(w)
        ws.append(w)
    return sorted(set(ws))


# --- Desktop-Sitzung und Fenster --------------------------------------------------------------
def sitzung_finden():
    """Grafische Sitzung des Nutzers am Gerät → (Benutzer, Umgebung) oder None"""
    try:
        out = subprocess.run(["loginctl", "list-sessions", "--no-legend"], capture_output=True,
                             text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    kandidaten = []
    for zeile in out.splitlines():
        teile = zeile.split()
        if not teile:
            continue
        sid = teile[0]
        try:
            info = subprocess.run(["loginctl", "show-session", sid, "-p", "Type", "-p", "Active",
                                   "-p", "Name", "-p", "Uid", "-p", "State"], capture_output=True,
                                  text=True, timeout=10).stdout
        except (OSError, subprocess.SubprocessError):
            continue
        p = dict(z.split("=", 1) for z in info.splitlines() if "=" in z)
        if p.get("Type") in ("wayland", "x11") and p.get("Active") == "yes" and p.get("Name") not in ("root", AGENT_USER):
            kandidaten.append((p["Name"], int(p["Uid"])))
    if not kandidaten:
        return None
    name, uid = kandidaten[0]
    # Anzeige-Variablen aus einem Prozess dieser Sitzung übernehmen
    umgebung = None
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            if os.stat(f"/proc/{pid}").st_uid != uid:
                continue
            with open(f"/proc/{pid}/environ", "rb") as f:
                env = dict(e.split(b"=", 1) for e in f.read().split(b"\0") if b"=" in e)
        except OSError:
            continue
        if b"WAYLAND_DISPLAY" in env or b"DISPLAY" in env:
            umgebung = {k.decode(errors="replace"): v.decode(errors="replace") for k, v in env.items()
                        if k in (b"DISPLAY", b"WAYLAND_DISPLAY", b"XAUTHORITY", b"XDG_RUNTIME_DIR",
                                 b"DBUS_SESSION_BUS_ADDRESS", b"LANG", b"LANGUAGE", b"LC_ALL",
                                 b"LC_MESSAGES", b"XDG_CURRENT_DESKTOP")}
            break
    if umgebung is None:
        return None
    umgebung.setdefault("XDG_RUNTIME_DIR", f"/run/user/{uid}")
    umgebung.setdefault("DBUS_SESSION_BUS_ADDRESS", f"unix:path=/run/user/{uid}/bus")
    return name, umgebung


def fenster(titel_de, titel_en, text_de, text_en, ja_de, ja_en):
    """Frage auf dem Bildschirm des Nutzers. True = erlaubt; False = abgelehnt/keine Antwort."""
    s = sitzung_finden()
    if s is None:
        meldung("Keine grafische Sitzung am Gerät – niemand kann freigeben, abgelehnt.",
                "No graphical session on the device – nobody can approve, refused.")
        return False
    name, env = s
    lang = env.get("LC_ALL") or env.get("LC_MESSAGES") or env.get("LANG") or ""
    titel, text = (titel_de, text_de) if deutsch(lang) else (titel_en, text_en)
    ja, nein = (ja_de, "Ablehnen") if deutsch(lang) else (ja_en, "Deny")
    befehl = ["runuser", "-u", name, "--", "env", "-i", f"PATH={SAFE_PATH}"]
    befehl += [f"{k}={v}" for k, v in env.items()]
    befehl += ["zenity", "--question", "--no-markup", "--no-wrap", "--width=560",
               f"--title={titel}", f"--text={text}", f"--ok-label={ja}", f"--cancel-label={nein}",
               f"--timeout={DIALOG_TIMEOUT}", "--icon=dialog-warning"]
    # Nur ein Fenster gleichzeitig (Freigaben nicht durcheinanderbringen)
    with open(LOCK, "a") as sperre:
        fcntl.flock(sperre, fcntl.LOCK_EX)
        try:
            r = subprocess.run(befehl, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=DIALOG_TIMEOUT + 15)
        except (OSError, subprocess.SubprocessError):
            return False
    return r.returncode == 0


def kurz(text, n=400):
    text = " ".join(str(text).split())
    return text if len(text) <= n else text[: n - 1] + "…"


# --- hermes-mission ---------------------------------------------------------------------------
def mission_main(argv):
    import argparse
    ap = argparse.ArgumentParser(prog="hermes-mission", description=t(
        "Auftrag für Root-Befehle anmelden (eine Freigabe auf dem Bildschirm).",
        "Register a mission for root commands (one approval on screen)."))
    sub = ap.add_subparsers(dest="aktion", required=True)
    st = sub.add_parser("start", help=t("Auftrag anmelden", "register a mission"))
    st.add_argument("--targets", default="", help=t(
        "Ziele, Komma-getrennt: Netze (192.168.1.0/24), IPs, Hostnamen; „any“ = alle",
        "targets, comma separated: networks (192.168.1.0/24), IPs, host names; 'any' = all"))
    st.add_argument("--tools", required=True, help=t(
        "Werkzeuge, Komma-getrennt (nmap,nikto,…); „*“ = alle",
        "tools, comma separated (nmap,nikto,…); '*' = all"))
    st.add_argument("--duration", required=True, help=t("Dauer, z. B. 30m, 2h, 1h30m",
                                                        "duration, e.g. 30m, 2h, 1h30m"))
    st.add_argument("--goal", required=True, help=t("Zweck in einem Satz", "purpose in one sentence"))
    sub.add_parser("status", help=t("laufenden Auftrag zeigen", "show the running mission"))
    sp = sub.add_parser("stop", help=t("Auftrag beenden", "end the mission"))
    sp.add_argument("--quiet", action="store_true")
    a = ap.parse_args(argv)

    if a.aktion == "status":
        m = auftrag_laden()
        if not m:
            print(t("Kein Auftrag aktiv.", "No active mission."))
            return 1
        rest = int(m["end"] - time.time())
        print(json.dumps({"id": m["id"], "targets": m["targets_display"], "tools": m["tools"],
                          "remaining_minutes": rest // 60, "goal": m["goal"]}, ensure_ascii=False, indent=1))
        return 0

    if a.aktion == "stop":
        m = auftrag_laden()
        try:
            os.unlink(MISSION)
        except FileNotFoundError:
            pass
        prozesse_beenden()
        if m:
            protokoll("auftrag-ende", m["id"], "beendet")
        if not a.quiet:
            print(t("Auftrag beendet, laufende Root-Befehle gestoppt.",
                    "Mission ended, running root commands stopped."))
        return 0

    # start
    if auftrag_laden():
        meldung("Es läuft schon ein Auftrag – erst „hermes-mission stop“.",
                "A mission is already running – run 'hermes-mission stop' first.")
        return 2
    try:
        ziele_anzeige, netze = ziele_lesen(a.targets.split(","))
        werkzeuge = werkzeuge_lesen(a.tools.split(","))
        dauer = dauer_lesen(a.duration)
    except ValueError as e:
        meldung(f"Ungültige Angabe: {e}", f"Invalid value: {e}")
        return 2
    if not werkzeuge:
        meldung("Keine Werkzeuge angegeben.", "No tools given.")
        return 2
    if not 60 <= dauer <= MAX_DURATION:
        meldung("Dauer muss zwischen 1 Minute und 24 Stunden liegen.",
                "Duration must be between 1 minute and 24 hours.")
        return 2
    ende = time.time() + dauer
    ende_text = datetime.datetime.fromtimestamp(ende).strftime("%H:%M")
    if dauer >= 86400 or datetime.date.fromtimestamp(ende) != datetime.date.today():
        ende_text = datetime.datetime.fromtimestamp(ende).strftime("%d.%m. %H:%M")
    gefaehrlich = sorted(w for w in werkzeuge if w == "*" or w in INTERPRETERS)
    zweck = kurz(a.goal, 300)

    def text(de):
        z = []
        z.append("Hermes Agent möchte einen Auftrag mit Root-Rechten:" if de
                 else "Hermes Agent requests a mission with root rights:")
        z.append("")
        z.append(("Ziele:" if de else "Targets:"))
        z += [f"   • {x}" for x in ziele_anzeige] or ["   " + ("(keine Netzwerkziele – Netz gesperrt)" if de
                                                           else "(no network targets – network blocked)")]
        z.append(("Werkzeuge:" if de else "Tools:"))
        z.append("   " + ", ".join(("ALLE" if de else "ALL") if w == "*" else w for w in werkzeuge))
        if gefaehrlich:
            z.append("   ⚠ " + (", ".join(gefaehrlich) + (": damit ist JEDER Befehl als root möglich" if de
                                                            else ": this allows ANY command as root")))
        z.append((f"Dauer: {a.duration} (bis {ende_text})" if de else f"Duration: {a.duration} (until {ende_text})"))
        z.append("")
        z.append(("Zweck (Text vom Agenten):" if de else "Purpose (text from the agent):"))
        z.append("   " + zweck)
        z.append("")
        z.append(("Im Auftrag laufen diese Werkzeuge ohne weitere Rückfrage und erreichen nur die Ziele oben."
                  if de else "Within the mission these tools run without further prompts and reach only the targets above."))
        return "\n".join(z)

    if not fenster("Hermes: Auftrag freigeben?", "Hermes: approve mission?", text(True), text(False),
                   "Auftrag erlauben", "Approve mission"):
        protokoll("auftrag-abgelehnt", "-", f"ziele={netze} werkzeuge={werkzeuge} dauer={dauer}s zweck={zweck!r}")
        meldung("Auftrag abgelehnt (oder keine Antwort).", "Mission denied (or no answer).")
        return 3
    m = {"id": uuid.uuid4().hex[:8], "start": time.time(), "end": ende, "targets": netze,
         "targets_display": ziele_anzeige, "tools": werkzeuge, "goal": zweck}
    auftrag_speichern(m)
    protokoll("auftrag-start", m["id"], f"ziele={netze} werkzeuge={werkzeuge} bis={ende_text} zweck={zweck!r}")
    print(t(f"Auftrag {m['id']} freigegeben bis {ende_text}. Root-Befehle mit: hermes-root BEFEHL …",
            f"Mission {m['id']} approved until {ende_text}. Run root commands with: hermes-root COMMAND …"))
    return 0


def prozesse_beenden():
    for s in (SLICE_MISSION, SLICE_SINGLE):
        try:
            subprocess.run(["systemctl", "stop", s], check=False, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=30)
        except (OSError, subprocess.SubprocessError):
            pass


# --- hermes-root ------------------------------------------------------------------------------
IPV4 = re.compile(r"(?<![\w.])(\d{1,3}(?:\.\d{1,3}){3})(?:/(\d{1,2}))?(?![\w.])")
IPV4_BEREICH = re.compile(r"(?<![\w.])(\d{1,3}(?:\.\d{1,3}){2})\.(\d{1,3})-(\d{1,3})(?![\w.])")
IPV6 = re.compile(r"(?<![\w:])([0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7})(?:/(\d{1,3}))?(?![\w:])")


def ip_ziele(args):
    """Alle IP-Adressen/Netze/Bereiche, die in den Argumenten vorkommen (auch in URLs, host:port)."""
    gefunden = []
    for a in args:
        for m in IPV4_BEREICH.finditer(a):         # nmap-Schreibweise 192.168.1.10-20
            try:
                gefunden.append(ipaddress.ip_network(f"{m.group(1)}.{m.group(2)}"))
                gefunden.append(ipaddress.ip_network(f"{m.group(1)}.{m.group(3)}"))
            except ValueError:
                pass
        for m in IPV4.finditer(a):
            try:
                gefunden.append(ipaddress.ip_network(m.group(0), strict=False))
            except ValueError:
                pass
        for m in IPV6.finditer(a):
            if m.group(1).count(":") < 2:
                continue
            try:
                gefunden.append(ipaddress.ip_network(m.group(0), strict=False))
            except ValueError:
                pass
    return gefunden


def im_auftrag(netz, netze):
    for n in netze:
        n = ipaddress.ip_network(n)
        if netz.version == n.version and netz.subnet_of(n):
            return True
    return False


def programm_finden(name):
    """Werkzeug nur aus Systemordnern (root gehört der Ordner) – nie aus dem Bereich des Agenten."""
    if "/" in name:
        pfad = os.path.realpath(name)
        if os.path.dirname(pfad) not in SAFE_DIRS or not os.path.isfile(pfad):
            return None
    else:
        pfad = shutil.which(name, path=SAFE_PATH)
        if pfad is None:
            return None
    st = os.stat(pfad)
    if st.st_uid != 0 or st.st_mode & 0o022:
        return None
    return pfad


def netzsperre_laden(netze):
    """nftables: Prozesse in hermesroot.slice dürfen nur DNS, lo und die Auftragsziele erreichen."""
    v4 = [n for n in netze if ipaddress.ip_network(n).version == 4]
    v6 = [n for n in netze if ipaddress.ip_network(n).version == 6]
    regeln = [
        f"table inet {NFT_TABLE} {{}}",
        f"delete table inet {NFT_TABLE}",
        f"table inet {NFT_TABLE} {{",
        "  set ziel4 { type ipv4_addr; flags interval; auto-merge; }",
        "  set ziel6 { type ipv6_addr; flags interval; auto-merge; }",
        "  chain out {",
        "    type filter hook output priority filter; policy accept;",
        f"    socket cgroupv2 level 1 \"{SLICE_MISSION}\" jump auftrag",
        "  }",
        "  chain auftrag {",
        "    oifname \"lo\" accept",
        "    meta l4proto { udp, tcp } th dport 53 accept",
        "    ip daddr @ziel4 accept",
        "    ip6 daddr @ziel6 accept",
        "    limit rate 5/second log prefix \"uconsole-hermes gesperrt: \"",
        "    reject with icmpx admin-prohibited",
        "  }",
        "}",
    ]
    if v4:
        regeln.append(f"add element inet {NFT_TABLE} ziel4 {{ {', '.join(v4)} }}")
    if v6:
        regeln.append(f"add element inet {NFT_TABLE} ziel6 {{ {', '.join(v6)} }}")
    r = subprocess.run(["nft", "-f", "-"], input="\n".join(regeln) + "\n", text=True,
                       capture_output=True, timeout=20)
    return r.returncode == 0, r.stderr.strip()


def netzsperre_moeglich():
    """Kann nftables Prozessgruppen unterscheiden (nft_socket mit cgroupv2)? Probe mit einer
    Gruppe, die immer existiert, in einer Wegwerf-Tabelle. Ohne das → nie ohne Rückfrage."""
    probe = (f"table inet {NFT_TABLE}_probe {{\n"
             f"  chain c {{\n    socket cgroupv2 level 1 \"system.slice\" accept\n  }}\n}}\n"
             f"delete table inet {NFT_TABLE}_probe\n")
    try:
        r = subprocess.run(["nft", "-f", "-"], input=probe, text=True, capture_output=True, timeout=20)
    except (OSError, subprocess.SubprocessError) as e:
        return False, str(e)
    return r.returncode == 0, r.stderr.strip()


def root_main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(t("Aufruf: hermes-root BEFEHL [ARGUMENTE …]\n"
                "Führt den Befehl als root aus – ohne Rückfrage, wenn er zum laufenden Auftrag passt\n"
                "(hermes-mission), sonst nach Freigabe auf dem Bildschirm.",
                "Usage: hermes-root COMMAND [ARGS …]\n"
                "Runs the command as root – without a prompt if it fits the running mission\n"
                "(hermes-mission), otherwise after approval on screen."))
        return 0 if argv else 2
    werkzeug = os.path.basename(argv[0])
    pfad = programm_finden(argv[0])
    befehl_text = shlex.join(argv)
    if pfad is None:
        meldung(f"„{argv[0]}“ nicht gefunden – erlaubt sind nur Programme aus den Systemordnern ({SAFE_PATH}).",
                f"'{argv[0]}' not found – only programs from the system folders are allowed ({SAFE_PATH}).")
        protokoll("abgelehnt", "-", f"nicht im System: {befehl_text}")
        return 127

    m = auftrag_laden()
    grund_de = grund_en = ""
    passt = False
    if m:
        werkzeug_ok = "*" in m["tools"] or werkzeug in m["tools"]
        fremd = [str(n) for n in ip_ziele(argv[1:]) if not im_auftrag(n, m["targets"])]
        if not werkzeug_ok:
            grund_de, grund_en = f"Werkzeug „{werkzeug}“ nicht im Auftrag", f"tool '{werkzeug}' not in the mission"
        elif fremd:
            grund_de = "Ziel außerhalb des Auftrags: " + ", ".join(fremd)
            grund_en = "target outside the mission: " + ", ".join(fremd)
        else:
            passt = True
    else:
        grund_de, grund_en = "kein Auftrag aktiv", "no active mission"

    if passt:
        ok, fehler = netzsperre_moeglich()
        if ok:
            protokoll("auftrag", m["id"], befehl_text)
            return ausfuehren(pfad, argv, SLICE_MISSION)
        grund_de = f"Netzsperre ließ sich nicht laden ({kurz(fehler, 120)})"
        grund_en = f"network lock could not be loaded ({kurz(fehler, 120)})"

    def text(de):
        z = ["Hermes Agent möchte diesen Befehl als root ausführen:" if de
             else "Hermes Agent wants to run this command as root:", "",
             "   " + kurz(befehl_text, 900), "",
             ("Grund der Rückfrage: " + grund_de) if de else ("Reason for asking: " + grund_en), "",
             "Einmalig erlauben? Der Befehl läuft dann ohne Netzsperre." if de
             else "Allow once? The command then runs without the network lock."]
        return "\n".join(z)

    if fenster("Hermes: Root-Befehl erlauben?", "Hermes: allow root command?", text(True), text(False),
               "Einmal erlauben", "Allow once"):
        protokoll("einzeln", m["id"] if m else "-", befehl_text)
        return ausfuehren(pfad, argv, SLICE_SINGLE)
    protokoll("abgelehnt", m["id"] if m else "-", f"{grund_de}: {befehl_text}")
    meldung(f"Abgelehnt ({grund_de}). Für mehrere Befehle: erst einen Auftrag mit hermes-mission anmelden.",
            f"Denied ({grund_en}). For several commands: register a mission with hermes-mission first.")
    return 126


def ausfuehren(pfad, argv, slice_name):
    """Befehl als root in eigener Prozessgruppe starten; Ein-/Ausgabe bleiben beim Agenten."""
    env = {"PATH": SAFE_PATH, "HOME": "/root", "TERM": os.environ.get("TERM", "dumb"),
           "LANG": os.environ.get("LANG", "C.UTF-8")}
    try:
        cwd = os.getcwd()
    except OSError:
        cwd = "/"
    befehl = ["systemd-run", "--scope", "--quiet", "--collect", f"--slice={slice_name}",
              f"--unit=hermes-root-{uuid.uuid4().hex[:10]}", "--",
              "/usr/lib/uconsole-hermes/inside", slice_name, pfad, *argv[1:]]
    r = subprocess.run(befehl, env=env, cwd=cwd)
    return r.returncode


def inside_main(argv):
    """Läuft schon in der Prozessgruppe: Netzsperre für genau diese Gruppe laden, dann starten."""
    if os.geteuid() != 0 or len(argv) < 2:
        return 2
    slice_name, pfad = argv[0], argv[1]
    if slice_name == SLICE_MISSION:
        m = auftrag_laden()
        if not m:
            meldung("Auftrag inzwischen abgelaufen.", "Mission has expired meanwhile.")
            return 126
        # Regel bezieht sich auf die Gruppe, die jetzt existiert (nft löst den Pfad beim Laden auf)
        with open(LOCK + ".nft", "a") as sperre:
            fcntl.flock(sperre, fcntl.LOCK_EX)
            ok, fehler = netzsperre_laden(m["targets"])
        if not ok:
            meldung(f"Netzsperre fehlgeschlagen, Befehl nicht gestartet: {fehler}",
                    f"Network lock failed, command not started: {fehler}")
            return 126
    os.execv(pfad, [pfad, *argv[2:]])
    return 127
