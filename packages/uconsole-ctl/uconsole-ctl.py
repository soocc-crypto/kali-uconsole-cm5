#!/usr/bin/env python3
# uconsole-ctl – Modulsteuerung für den ClockworkPi uConsole und das HackerGadgets AIO V2
# Copyright (C) 2026 soocc-crypto
# SPDX-License-Identifier: GPL-3.0-or-later
# Läuft auf Raspberry Pi OS (Bookworm/Trixie), Debian, Kali und Parrot.

import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

# ---------------------------------------------------------------------------
# Sprache: Deutsch bei deutscher Systemsprache, sonst Englisch
# ---------------------------------------------------------------------------

DEUTSCH = (os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES")
           or os.environ.get("LANG") or "").startswith("de")


def tr(de, en):
    return de if DEUTSCH else en


def an_text(wert):
    return tr("an", "on") if wert else tr("aus", "off")


def ja_text(wert):
    return tr("ja", "yes") if wert else tr("nein", "no")


# ---------------------------------------------------------------------------
# Einstellungen
# ---------------------------------------------------------------------------

MODULE = {            # Modulname -> GPIO-Nummer
    "gps": 27,
    "lora": 16,
    "sdr": 7,
    "usb": 23,
}

# Module, deren Strom ein Systemdienst verwaltet (uconsole-gps, uconsole-aprs, uconsole-meshtastic).
# Solange der Dienst läuft, fasst der Startpuls sie nicht an – sonst wäre z. B. das
# GPS aus, während gpsd läuft.
DIENSTE = {
    "gps": "uconsole-gps-power.service",
    "sdr": "uconsole-sdr-power.service",
    "lora": "uconsole-lora-power.service",
}

# Monitor-Mode (kali-uconsole-cm5): AC1200 für Audit-Werkzeuge freigeben – systemd-Dienst aus
# uconsole-base. Auf anderen Systemen fehlt er; dann gibt es den Schalter nicht.
MONITOR_DIENST = "uconsole-monitormode.service"
MONITOR_DATEI = Path("/run/uconsole-monitormode")

LORA_RESET = 25       # SX1262 NRESET: low = Reset. Erst nach dem Strom loslassen, vor dem Abschalten setzen.

PULS_DAUER = 0.5      # Sekunden: alle Module beim GUI-Start kurz an
REINIT_PAUSE = 1.0    # Sekunden: Aus-Zeit beim Neustart eines Moduls
GUI_STARTVERZUG = 5   # Sekunden: Wartezeit beim Autostart nach dem Login

# Als Paket in /usr, von Hand installiert ('uconsole-ctl install') in /usr/local
_PAKET = Path("/usr/bin/uconsole-ctl").exists()
ZIEL_BIN = Path("/usr/bin/uconsole-ctl" if _PAKET else "/usr/local/bin/uconsole-ctl")
DATEN_DIR = Path("/usr/share/uconsole-ctl" if _PAKET else "/usr/local/share/uconsole-ctl")
ICON = DATEN_DIR / "pcb-board.png"
SUDOERS = Path("/etc/sudoers.d/uconsole-ctl")

_KONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
KONFIG = _KONFIG_DIR / "uconsole-ctl.json"
AUTOSTART = _KONFIG_DIR / "autostart" / "uconsole-ctl.desktop"

AKKU_STATUS = {
    "Charging": tr("lädt", "charging"),
    "Discharging": tr("entlädt", "discharging"),
    "Full": tr("voll", "full"),
    "Not charging": tr("lädt nicht", "not charging"),
}


class Fehler(Exception):
    """Fehler, der dem Nutzer als Klartext angezeigt wird."""


# ---------------------------------------------------------------------------
# Systembefehle ausführen (erst direkt, bei fehlenden Rechten mit 'sudo -n')
# ---------------------------------------------------------------------------

class Systemaufruf:
    """'sudo -n' fragt nie nach einem Passwort – die GUI kann also nicht hängen."""

    def __init__(self):
        self._praefix = None   # wird beim ersten erfolgreichen Aufruf gemerkt

    def __call__(self, *befehl):
        if self._praefix is not None:
            versuche = [self._praefix]
        elif os.geteuid() == 0:
            versuche = [[]]
        else:
            versuche = [[], ["sudo", "-n"]]

        name = Path(befehl[0]).name
        meldung = ""
        for praefix in versuche:
            try:
                r = subprocess.run(praefix + list(befehl),
                                   capture_output=True, text=True, timeout=5)
            except FileNotFoundError:
                raise Fehler(tr(f"{name} wurde nicht gefunden.", f"{name} not found."))
            except subprocess.TimeoutExpired:
                meldung = tr("Zeitüberschreitung", "timed out")
                continue
            if r.returncode == 0:
                self._praefix = praefix
                return r.stdout
            meldung = (r.stderr or r.stdout).strip()

        raise Fehler(tr(f"{name} fehlgeschlagen ({meldung or 'ohne Meldung'}).\n"
                        "Abhilfe: 'sudo uconsole-ctl install' richtet den Zugriff "
                        "ohne Passwort ein.",
                        f"{name} failed ({meldung or 'no message'}).\n"
                        "Fix: 'sudo uconsole-ctl install' sets up access "
                        "without a password."))


aufruf = Systemaufruf()


# ---------------------------------------------------------------------------
# GPIO-Treiber
#   pinctrl  – Raspberry Pi OS (Bookworm/Trixie)
#   gpiod 2  – Debian Trixie, Kali, Parrot 7 und neuer
#   gpiod 1  – Debian Bookworm, Parrot 6
# Auswahl automatisch; erzwingen mit UCONSOLE_CTL_BACKEND=pinctrl oder =gpiod
# ---------------------------------------------------------------------------

PI_CHIP_LABELS = ("pinctrl-rp1", "pinctrl-bcm2711", "pinctrl-bcm2835")
ZUSTAND_CACHE = Path("/tmp/uconsole-ctl-zustand.json")   # nur für gpiod 1


class PinctrlTreiber:
    def __init__(self, pfad):
        self.pfad = pfad
        self.name = "pinctrl"

    def lesen(self, pins):
        ausgabe = aufruf(self.pfad, "get", ",".join(str(p) for p in pins))
        stand = {}
        for zeile in ausgabe.splitlines():
            treffer = re.match(r"\s*(\d+):.*\|\s*(hi|lo)\b", zeile)
            if treffer:
                stand[int(treffer.group(1))] = treffer.group(2) == "hi"
        return stand

    def setzen(self, pin, an):
        aufruf(self.pfad, "set", str(pin), "op", "dh" if an else "dl")


class GpiodTreiber:
    def __init__(self, gpioset, gpioget, gpiodetect):
        self.gpioset, self.gpioget, self.gpiodetect = gpioset, gpioget, gpiodetect
        self.version = self._version()
        self.name = f"gpiod {self.version}"
        self._chip = None

    def _version(self):
        try:
            text = subprocess.run([self.gpioset, "--version"], capture_output=True,
                                  text=True, timeout=5).stdout
        except (OSError, subprocess.TimeoutExpired):
            text = ""
        treffer = re.search(r"v(\d+)\.", text)
        return int(treffer.group(1)) if treffer else 2

    def chip(self):
        if self._chip is None:
            for zeile in aufruf(self.gpiodetect).splitlines():
                treffer = re.match(r"(gpiochip\d+)\s+\[([^\]]*)\]", zeile)
                if treffer and treffer.group(2).startswith(PI_CHIP_LABELS):
                    self._chip = treffer.group(1)
                    break
            else:
                raise Fehler(tr("GPIO-Chip des Raspberry Pi nicht gefunden "
                                "(gpiodetect zeigt keinen pinctrl-rp1/bcm2711-Chip).",
                                "Raspberry Pi GPIO chip not found "
                                "(gpiodetect shows no pinctrl-rp1/bcm2711 chip)."))
        return self._chip

    def setzen(self, pin, an):
        wert = f"{pin}={1 if an else 0}"
        if self.version >= 2:
            aufruf(self.gpioset, "-t0", "-c", self.chip(), wert)   # setzen und beenden
        else:
            aufruf(self.gpioset, self.chip(), wert)                # Modus 'exit' ist Standard
            self._cache_schreiben(pin, an)

    def lesen(self, pins):
        pins = list(pins)
        if self.version >= 2:
            ausgabe = aufruf(self.gpioget, "--as-is", "--numeric", "-c", self.chip(),
                             *map(str, pins))
            werte = ausgabe.split()
            return {p: w == "1" for p, w in zip(pins, werte)}
        # gpiod 1 kann Ausgänge nicht lesen, ohne sie auf Eingang umzuschalten –
        # deshalb wird der zuletzt gesetzte Zustand gemerkt.
        cache = self._cache_lesen()
        return {p: cache.get(str(p), False) for p in pins}

    @staticmethod
    def _cache_lesen():
        try:
            return json.loads(ZUSTAND_CACHE.read_text())
        except (OSError, ValueError):
            return {}

    def _cache_schreiben(self, pin, an):
        cache = self._cache_lesen()
        cache[str(pin)] = an
        try:
            ZUSTAND_CACHE.write_text(json.dumps(cache))
            ZUSTAND_CACHE.chmod(0o666)
        except OSError:
            pass


_treiber = None


def treiber():
    global _treiber
    if _treiber is None:
        wunsch = os.environ.get("UCONSOLE_CTL_BACKEND", "").lower()
        pinctrl = shutil.which("pinctrl")
        gpiod = [shutil.which(n) for n in ("gpioset", "gpioget", "gpiodetect")]
        # Automatisch: pinctrl nur, wenn es ohne sudo läuft (Gruppe gpio + /dev/gpiomem*)
        # oder kein gpiod da ist – sonst gpiod (Gruppe gpio + /dev/gpiochip*).
        if wunsch == "pinctrl" and pinctrl:
            _treiber = PinctrlTreiber(pinctrl)
        elif wunsch == "" and pinctrl and (_pinctrl_ohne_sudo(pinctrl) or not all(gpiod)):
            _treiber = PinctrlTreiber(pinctrl)
        elif wunsch in ("", "gpiod") and all(gpiod):
            _treiber = GpiodTreiber(*gpiod)
        else:
            raise Fehler(tr("Kein GPIO-Werkzeug gefunden.\n"
                            "Installieren mit: sudo apt install gpiod",
                            "No GPIO tool found.\n"
                            "Install with: sudo apt install gpiod"))
    return _treiber


def _pinctrl_ohne_sudo(pfad):
    if os.geteuid() == 0:
        return True
    try:
        r = subprocess.run([pfad, "get", str(MODULE["sdr"])], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0 and "|" in r.stdout


def gpio_werkzeuge():
    """Alle vorhandenen GPIO-Programme (für die sudo-Freigabe)."""
    return [p for p in (shutil.which(n) for n in
                        ("pinctrl", "gpioset", "gpioget", "gpiodetect")) if p]


def schalten(modul, an):
    # Internes USB aus = AC1200 weg → Monitor-Mode sauber beenden (gibt die Karte zurück).
    # Nicht, wenn das Hilfsprogramm des Monitor-Mode selbst schaltet.
    if (modul == "usb" and not an and monitor_aktiv()
            and not os.environ.get("UCONSOLE_AC1200_INTERN")):
        monitor_setzen(False)
    t = treiber()
    if modul == "lora":
        if an:
            t.setzen(MODULE["lora"], True)
            time.sleep(0.05)                 # Spannung stabil, dann Reset loslassen
            t.setzen(LORA_RESET, True)
        else:
            t.setzen(LORA_RESET, False)      # erst Reset, dann Strom aus
            t.setzen(MODULE["lora"], False)
        return
    t.setzen(MODULE[modul], an)


def monitor_verfuegbar():
    if not shutil.which("systemctl"):
        return False
    try:
        r = subprocess.run(["systemctl", "cat", MONITOR_DIENST], capture_output=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return False
    return r.returncode == 0


def monitor_aktiv():
    return MONITOR_DATEI.exists()


def monitor_setzen(an):
    """Monitor-Mode an/aus (polkit erlaubt angemeldeten Nutzern start/stop ohne Passwort)."""
    if not monitor_verfuegbar():
        raise Fehler(tr("Monitor-Mode gibt es nur mit uconsole-base (kali-uconsole-cm5).",
                        "Monitor mode needs uconsole-base (kali-uconsole-cm5)."))
    befehl = ["systemctl", "start" if an else "stop", MONITOR_DIENST]
    try:
        r = subprocess.run(befehl, capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        raise Fehler(tr("Monitor-Mode: Zeitüberschreitung", "Monitor mode: timed out"))
    if r.returncode != 0:
        raise Fehler("Monitor-Mode: " + ((r.stderr or r.stdout).strip() or tr("fehlgeschlagen", "failed")))


def zustand():
    stand = treiber().lesen(MODULE.values())
    return {m: stand.get(pin, False) for m, pin in MODULE.items()}


def von_dienst_belegt(modul):
    """True, wenn ein Systemdienst das Modul gerade eingeschaltet hält."""
    dienst = DIENSTE.get(modul)
    if not dienst or not shutil.which("systemctl"):
        return False
    try:
        return subprocess.run(["systemctl", "is-active", "-q", dienst], timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def startpuls():
    """Alle freien Module kurz ein- und wieder ausschalten (definierter Ausgangszustand).
    Module, die gerade ein Dienst braucht (GPS für gpsd, SDR für APRS), bleiben unberührt."""
    module = [m for m in MODULE if not von_dienst_belegt(m)]
    for m in module:
        schalten(m, True)
    time.sleep(PULS_DAUER)
    for m in module:
        schalten(m, False)


def reinit(module):
    for m in module:
        schalten(m, False)
    time.sleep(REINIT_PAUSE)
    for m in module:
        schalten(m, True)


# ---------------------------------------------------------------------------
# Auto-Einstellungen und GUI-Autostart
# ---------------------------------------------------------------------------

def auto_laden():
    try:
        daten = json.loads(KONFIG.read_text())
    except (OSError, ValueError):
        daten = {}
    return {m: bool(daten.get(m, False)) for m in MODULE}


def auto_speichern(einstellungen):
    KONFIG.parent.mkdir(parents=True, exist_ok=True)
    tmp = KONFIG.with_suffix(".tmp")
    tmp.write_text(json.dumps(einstellungen, indent=2) + "\n")
    tmp.replace(KONFIG)


def auto_setzen(module, an):
    einstellungen = auto_laden()
    for m in module:
        einstellungen[m] = an
    auto_speichern(einstellungen)


def auto_anwenden():
    eingeschaltet = []
    for m, an in auto_laden().items():
        if an:
            schalten(m, True)
            eingeschaltet.append(m)
    return eingeschaltet


def gui_autostart_aktiv():
    return AUTOSTART.exists()


def gui_autostart_setzen(an):
    if not an:
        AUTOSTART.unlink(missing_ok=True)
        return
    programm = ZIEL_BIN if ZIEL_BIN.exists() else Path(__file__).resolve()
    AUTOSTART.parent.mkdir(parents=True, exist_ok=True)
    AUTOSTART.write_text(
        "[Desktop Entry]\n"
        "Type=Application\n"
        "Name=uConsole Control\n"
        "Name[de]=uConsole Steuerung\n"
        f"Exec=sh -c \"sleep {GUI_STARTVERZUG}; exec {programm} gui\"\n"
        f"Icon={ICON}\n"
        "X-GNOME-Autostart-enabled=true\n"
    )


# ---------------------------------------------------------------------------
# Akku
# ---------------------------------------------------------------------------

def akku_ordner():
    """axp20x-battery bevorzugt, sonst die erste Batterie, die der Kernel meldet."""
    basis = Path("/sys/class/power_supply")
    if (basis / "axp20x-battery").exists():
        return basis / "axp20x-battery"
    for ordner in sorted(basis.glob("*")):
        try:
            if (ordner / "type").read_text().strip() == "Battery":
                return ordner
        except OSError:
            pass
    return None


def _akku_wert(name):
    ordner = akku_ordner()
    if ordner is None:
        return None
    try:
        return (ordner / name).read_text().strip()
    except OSError:
        return None


def akku_text():
    teile = []
    prozent = _akku_wert("capacity")
    status = _akku_wert("status")
    spannung = _akku_wert("voltage_now")   # Mikrovolt
    strom = _akku_wert("current_now")      # Mikroampere

    if prozent:
        teile.append(f"{prozent} %")
    if status:
        teile.append(AKKU_STATUS.get(status, status))
    if spannung and strom:
        try:
            watt = abs(int(spannung) * int(strom)) / 1e12
            teile.append(f"{watt:.2f} W")
        except ValueError:
            pass
    return " · ".join(teile) if teile else tr("keine Daten", "no data")


# ---------------------------------------------------------------------------
# Installation
# ---------------------------------------------------------------------------

def installieren():
    if os.geteuid() != 0:
        raise Fehler(tr("Bitte mit sudo ausführen: sudo uconsole-ctl install",
                        "Please run with sudo: sudo uconsole-ctl install"))

    quelle = Path(__file__).resolve()
    if quelle != ZIEL_BIN:
        shutil.copy2(quelle, ZIEL_BIN)
    ZIEL_BIN.chmod(0o755)
    print(tr("Programm:  ", "Program:   ") + str(ZIEL_BIN))

    DATEN_DIR.mkdir(parents=True, exist_ok=True)
    icon_quelle = quelle.parent / "pcb-board.png"
    if icon_quelle.exists() and icon_quelle.resolve() != ICON.resolve():
        shutil.copy2(icon_quelle, ICON)
    print("Icon:      " + (str(ICON) if ICON.exists() else
                           tr("nicht gefunden (Standard-Icon wird benutzt)", "not found (using default icon)")))

    nutzer = os.environ.get("SUDO_USER")
    werkzeuge = gpio_werkzeuge()
    if not nutzer or nutzer == "root":
        print(tr("Freigabe:  übersprungen (bitte als normaler Nutzer mit sudo aufrufen)",
                 "Access:    skipped (please run as a normal user with sudo)"))
    elif not werkzeuge:
        print(tr("Freigabe:  übersprungen – kein GPIO-Werkzeug gefunden.\n"
                 "           Erst 'sudo apt install gpiod', dann erneut installieren.",
                 "Access:    skipped – no GPIO tool found.\n"
                 "           Run 'sudo apt install gpiod' first, then install again."))
    else:
        # Dateien mit Punkt im Namen ignoriert sudo – die .tmp-Datei ist also harmlos.
        tmp = SUDOERS.with_suffix(".tmp")
        tmp.write_text(f"{nutzer} ALL=(root) NOPASSWD: {', '.join(werkzeuge)}\n")
        tmp.chmod(0o440)
        if subprocess.run(["visudo", "-cf", str(tmp)],
                          capture_output=True).returncode == 0:
            tmp.replace(SUDOERS)
            namen = ", ".join(Path(w).name for w in werkzeuge)
            print(tr(f"Freigabe:  {nutzer} darf {namen} ohne Passwort nutzen",
                     f"Access:    {nutzer} may use {namen} without a password"))
        else:
            tmp.unlink(missing_ok=True)
            print(tr("Freigabe:  FEHLER – sudoers-Regel ungültig, nicht eingerichtet",
                     "Access:    ERROR – invalid sudoers rule, not set up"))

    print(tr("Fertig.", "Done."))


def deinstallieren():
    if os.geteuid() != 0:
        raise Fehler(tr("Bitte mit sudo ausführen: sudo uconsole-ctl uninstall",
                        "Please run with sudo: sudo uconsole-ctl uninstall"))
    for pfad in (ZIEL_BIN, SUDOERS):
        pfad.unlink(missing_ok=True)
    shutil.rmtree(DATEN_DIR, ignore_errors=True)
    print(tr("Entfernt. Ein eventueller GUI-Autostart liegt pro Nutzer in\n",
             "Removed. A GUI autostart entry, if any, is per user in\n") +
          "  ~/.config/autostart/uconsole-ctl.desktop")


# ---------------------------------------------------------------------------
# GUI
# ---------------------------------------------------------------------------

_LAUFZEIT = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp")
# Zweiter Start (z. B. über den Starter im Menü) legt diese Datei an → die laufende GUI
# öffnet ihr Statusfenster
ZEIGEN = _LAUFZEIT / f"uconsole-ctl-{os.getuid()}.zeigen"


class SchonOffen(Exception):
    """GUI läuft bereits – sie wurde gebeten, ihr Fenster zu zeigen."""


def _einzelinstanz():
    sperre = open(_LAUFZEIT / f"uconsole-ctl-{os.getuid()}.lock", "w")
    try:
        fcntl.flock(sperre, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        ZEIGEN.touch()
        raise SchonOffen()
    ZEIGEN.unlink(missing_ok=True)
    return sperre


def gui():
    if os.geteuid() == 0:
        raise Fehler(tr("Die GUI bitte nicht als root starten.", "Please do not start the GUI as root."))
    sperre = _einzelinstanz()  # noqa: F841 – Sperre muss bis zum Ende offen bleiben

    try:
        from PyQt6.QtCore import QTimer
        from PyQt6.QtGui import QAction, QCursor, QIcon
        from PyQt6.QtWidgets import (QApplication, QCheckBox, QGridLayout,
                                     QLabel, QMenu, QPushButton, QStyle,
                                     QSystemTrayIcon, QVBoxLayout, QWidget)
    except ImportError:
        raise Fehler(tr("PyQt6 fehlt: ", "PyQt6 is missing: ") + "sudo apt install python3-pyqt6")

    app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(False)   # Fenster schließen ≠ Programm beenden

    if ICON.exists():
        icon = QIcon(str(ICON))
    else:
        icon = app.style().standardIcon(QStyle.StandardPixmap.SP_ComputerIcon)

    tray = QSystemTrayIcon(icon)
    tray.setToolTip(tr("uConsole Steuerung", "uConsole Control"))

    def melden(text):
        tray.showMessage("uConsole", text, QSystemTrayIcon.MessageIcon.Warning, 5000)

    def still(widget, wert):
        widget.blockSignals(True)
        widget.setChecked(wert)
        widget.blockSignals(False)

    # --- Statusfenster -----------------------------------------------------
    fenster = QWidget()
    fenster.setWindowTitle("uConsole")
    fenster.setWindowIcon(icon)
    layout = QVBoxLayout(fenster)

    akku_label = QLabel()
    layout.addWidget(akku_label)

    fehler_label = QLabel()
    fehler_label.setWordWrap(True)
    fehler_label.setStyleSheet("color: #c0392b;")
    fehler_label.hide()
    layout.addWidget(fehler_label)

    raster = QGridLayout()
    layout.addLayout(raster)
    for spalte, titel in enumerate((tr("Modul", "Module"), tr("An", "On"), "Auto", "")):
        raster.addWidget(QLabel(f"<b>{titel}</b>"), 0, spalte)

    schalter, autos, menue_eintraege = {}, {}, {}

    # --- Aktionen ----------------------------------------------------------
    def ausfuehren(funktion):
        try:
            funktion()
        except Fehler as e:
            melden(str(e))
        aktualisieren()

    def neustart(module):
        def aus():
            for m in module:
                schalten(m, False)
        ausfuehren(aus)
        # Wieder einschalten, ohne die Oberfläche zu blockieren
        QTimer.singleShot(int(REINIT_PAUSE * 1000),
                          lambda: ausfuehren(lambda: [schalten(m, True) for m in module]))

    def fenster_umschalten():
        if fenster.isVisible():
            fenster.hide()
            return
        aktualisieren()
        fenster.adjustSize()
        pos = QCursor.pos()
        bildschirm = app.screenAt(pos)
        if bildschirm:
            r = bildschirm.availableGeometry()
            x = min(max(pos.x() - fenster.width() // 2, r.left()), r.right() - fenster.width())
            y = min(max(pos.y() - fenster.height(), r.top()), r.bottom() - fenster.height())
            fenster.move(x, y)
        fenster.show()
        fenster.raise_()
        fenster.activateWindow()

    # --- Zeilen pro Modul --------------------------------------------------
    for zeile, m in enumerate(MODULE, start=1):
        raster.addWidget(QLabel(m.upper()), zeile, 0)

        an = QCheckBox()
        an.toggled.connect(lambda wert, m=m: ausfuehren(lambda: schalten(m, wert)))
        raster.addWidget(an, zeile, 1)
        schalter[m] = an

        auto = QCheckBox()
        auto.toggled.connect(lambda wert, m=m: auto_setzen([m], wert))
        raster.addWidget(auto, zeile, 2)
        autos[m] = auto

        knopf = QPushButton(tr("Neustart", "Restart"))
        knopf.clicked.connect(lambda _=False, m=m: neustart([m]))
        raster.addWidget(knopf, zeile, 3)

    monitor_box = None
    if monitor_verfuegbar():
        monitor_box = QCheckBox(tr("Monitor Mode (WLAN/BLE)", "Monitor mode (Wi-Fi/BLE)"))
        monitor_box.toggled.connect(lambda wert: ausfuehren(lambda: monitor_setzen(wert)))
        layout.addWidget(monitor_box)

    gui_auto = QCheckBox(tr("Programm beim Login starten", "Start program at login"))
    gui_auto.toggled.connect(gui_autostart_setzen)
    layout.addWidget(gui_auto)

    # --- Tray-Menü ---------------------------------------------------------
    menue = QMenu()
    for m in MODULE:
        eintrag = QAction(m.upper(), menue)
        eintrag.setCheckable(True)
        eintrag.triggered.connect(lambda wert, m=m: ausfuehren(lambda: schalten(m, wert)))
        menue.addAction(eintrag)
        menue_eintraege[m] = eintrag

    monitor_eintrag = None
    if monitor_verfuegbar():
        menue.addSeparator()
        monitor_eintrag = QAction(tr("Monitor Mode (WLAN/BLE)", "Monitor mode (Wi-Fi/BLE)"), menue)
        monitor_eintrag.setCheckable(True)
        monitor_eintrag.triggered.connect(lambda wert: ausfuehren(lambda: monitor_setzen(wert)))
        menue.addAction(monitor_eintrag)
        menue.addSeparator()

    neustart_menue = menue.addMenu(tr("Neustart", "Restart"))
    for m in MODULE:
        neustart_menue.addAction(m.upper()).triggered.connect(lambda _=False, m=m: neustart([m]))
    neustart_menue.addSeparator()
    neustart_menue.addAction(tr("Alle", "All")).triggered.connect(lambda: neustart(list(MODULE)))

    menue.addSeparator()
    menue.addAction(tr("Statusfenster", "Status window")).triggered.connect(fenster_umschalten)
    menue.addAction(tr("Beenden", "Quit")).triggered.connect(app.quit)
    tray.setContextMenu(menue)

    # --- Anzeige aktualisieren --------------------------------------------
    def aktualisieren():
        try:
            stand = zustand()
            fehler_label.hide()
        except Fehler as e:
            stand = None
            fehler_label.setText(str(e))
            fehler_label.show()

        einstellungen = auto_laden()
        for m in MODULE:
            if stand is not None:
                still(schalter[m], stand[m])
                menue_eintraege[m].setChecked(stand[m])   # löst 'triggered' nicht aus
            still(autos[m], einstellungen[m])
        still(gui_auto, gui_autostart_aktiv())
        if monitor_box is not None:
            still(monitor_box, monitor_aktiv())
            monitor_eintrag.setChecked(monitor_aktiv())
        akku_label.setText(tr("Akku: ", "Battery: ") + akku_text())

    menue.aboutToShow.connect(aktualisieren)
    tray.activated.connect(
        lambda grund: fenster_umschalten()
        if grund == QSystemTrayIcon.ActivationReason.Trigger else None)

    # Nur abfragen, solange das Fenster offen ist
    def takt_schritt():
        if ZEIGEN.exists():                      # Starter im Menü erneut aufgerufen
            ZEIGEN.unlink(missing_ok=True)
            if not fenster.isVisible():
                fenster_umschalten()
            else:
                fenster.raise_()
                fenster.activateWindow()
        if fenster.isVisible():
            aktualisieren()

    takt = QTimer()
    takt.timeout.connect(takt_schritt)
    takt.start(1000)

    tray.show()

    # --- Startablauf -------------------------------------------------------
    try:
        startpuls()
        auto_anwenden()
    except Fehler as e:
        melden(str(e))
    aktualisieren()

    return app.exec()


# ---------------------------------------------------------------------------
# Kommandozeile
# ---------------------------------------------------------------------------

def hilfe():
    module = ", ".join(MODULE)
    if not DEUTSCH:
        return f"""uconsole-ctl – control the modules of the uConsole / AIO V2

Usage:
  uconsole-ctl status                      show state, auto settings and battery
  uconsole-ctl <module> on|off|toggle      switch a module
  uconsole-ctl reinit <module|all>         switch a module off and on again
  uconsole-ctl auto                        show auto settings
  uconsole-ctl auto <module|all> on|off    switch a module on when the GUI starts
  uconsole-ctl auto apply                  switch the auto modules on now
  uconsole-ctl monitor on|off|status       monitor mode: free the AC1200 for audit tools
                                           (the CM5 takes over Wi-Fi and Bluetooth)
  uconsole-ctl gui                         start the tray program
  uconsole-ctl gui-auto on|off             start the tray program at login
  uconsole-ctl check                       check system, GPIO tool and permissions
  sudo uconsole-ctl install                set up program, icon and pinctrl access
  sudo uconsole-ctl uninstall              remove everything again
  uconsole-ctl help                        this help

Modules: {module}  (upper/lower case does not matter)
Runs on Raspberry Pi OS, Debian, Kali and Parrot (pinctrl or gpiod).
More: man uconsole
Examples:
  uconsole-ctl gps on
  uconsole-ctl reinit lora
  uconsole-ctl auto sdr on"""
    return f"""uconsole-ctl – Steuerung der Module auf dem uConsole / AIO V2

Benutzung:
  uconsole-ctl status                      Zustand, Auto-Einstellungen und Akku anzeigen
  uconsole-ctl <modul> on|off|toggle       Modul schalten
  uconsole-ctl reinit <modul|all>          Modul aus- und wieder einschalten
  uconsole-ctl auto                        Auto-Einstellungen anzeigen
  uconsole-ctl auto <modul|all> on|off     Modul beim GUI-Start automatisch einschalten
  uconsole-ctl auto apply                  Auto-Module jetzt einschalten
  uconsole-ctl monitor on|off|status          Monitor-Mode: AC1200 für Audit-Werkzeuge freigeben
                                           (CM5 übernimmt WLAN und Bluetooth)
  uconsole-ctl gui                         Tray-Programm starten
  uconsole-ctl gui-auto on|off             Tray-Programm beim Login starten
  uconsole-ctl check                       System, GPIO-Werkzeug und Rechte prüfen
  sudo uconsole-ctl install                Programm, Icon und pinctrl-Freigabe einrichten
  sudo uconsole-ctl uninstall              alles wieder entfernen
  uconsole-ctl help                        diese Hilfe

Module: {module}  (Groß-/Kleinschreibung egal)
Läuft auf Raspberry Pi OS, Debian, Kali und Parrot (pinctrl oder gpiod).
Mehr: man uconsole
Beispiele:
  uconsole-ctl gps on
  uconsole-ctl reinit lora
  uconsole-ctl auto sdr on"""


def _module_aus(wort):
    if wort in ("all", "alle"):
        return list(MODULE)
    if wort in MODULE:
        return [wort]
    raise Fehler(tr(f"Unbekanntes Modul '{wort}'. Möglich: ", f"Unknown module '{wort}'. Possible: ")
                 + ", ".join(MODULE) + ", all")


def _an_aus(wort, benutzung):
    if wort == "on":
        return True
    if wort == "off":
        return False
    raise Fehler(tr("Benutzung: ", "Usage: ") + benutzung)


def status_ausgeben():
    stand = zustand()
    einstellungen = auto_laden()
    print(f"{tr('Modul', 'Module'):<7}{'GPIO':<6}{tr('Zustand', 'State'):<9}Auto")
    for m, pin in MODULE.items():
        print(f"{m.upper():<7}{pin:<6}{an_text(stand[m]):<9}"
              f"{ja_text(einstellungen[m])}")
    print("\n" + tr("Akku:          ", "Battery:       ") + akku_text())
    if monitor_verfuegbar():
        print(f"Monitor-Mode:  {an_text(monitor_aktiv())}")
    print(f"GUI-Autostart: {an_text(gui_autostart_aktiv())}")


def system_name():
    try:
        for zeile in Path("/etc/os-release").read_text().splitlines():
            if zeile.startswith("PRETTY_NAME="):
                return zeile.split("=", 1)[1].strip('"')
    except OSError:
        pass
    return tr("unbekannt", "unknown")


def pruefen():
    def zeile(titel, text):
        print(f"{titel:<15}{text}")

    zeile("System:", system_name())
    try:
        t = treiber()
        extra = f" (Chip {t.chip()})" if isinstance(t, GpiodTreiber) else ""
        zeile("GPIO:", t.name + extra)
        if isinstance(t, GpiodTreiber) and t.version < 2:
            zeile("", tr("Hinweis: gpiod 1 – Zustand wird gemerkt, nicht gelesen",
                         "Note: gpiod 1 – state is remembered, not read"))
        zustand()
        zeile(tr("GPIO-Zugriff:", "GPIO access:"), "ok")
    except Fehler as e:
        zeile("GPIO:", str(e).replace("\n", "\n" + " " * 15))
    ordner = akku_ordner()
    zeile(tr("Akku:", "Battery:"),
          f"{ordner.name} – {akku_text()}" if ordner else tr("keiner gefunden", "none found"))
    try:
        import PyQt6.QtWidgets  # noqa: F401
        zeile("PyQt6:", tr("vorhanden", "present"))
    except ImportError:
        zeile("PyQt6:", tr("fehlt", "missing") + " – sudo apt install python3-pyqt6")
    zeile(tr("Freigabe:", "Access:"), tr("eingerichtet", "set up") if SUDOERS.exists()
          else tr("fehlt", "missing") + " – sudo uconsole-ctl install")
    zeile(tr("Installiert:", "Installed:"), ja_text(ZIEL_BIN.exists()))


def cli(argumente):
    if not argumente:
        print(hilfe())
        return 0

    befehl = argumente[0].lower().lstrip("-")
    rest = [a.lower() for a in argumente[1:]]

    if befehl in ("help", "hilfe", "h"):
        print(hilfe())

    elif befehl in MODULE:
        benutzung = f"uconsole-ctl {befehl} on|off|toggle"
        if len(rest) != 1:
            raise Fehler(tr("Benutzung: ", "Usage: ") + benutzung)
        if rest[0] == "toggle":
            neu = not zustand()[befehl]
        else:
            neu = _an_aus(rest[0], benutzung)
        schalten(befehl, neu)
        print(f"{befehl.upper()}: {an_text(neu)}")

    elif befehl == "status":
        status_ausgeben()

    elif befehl == "monitor":
        benutzung = "uconsole-ctl monitor on|off|status"
        if rest in ([], ["status"]):
            print(f"Monitor-Mode: {an_text(monitor_aktiv())}")
        elif len(rest) == 1:
            neu = (not monitor_aktiv()) if rest[0] == "toggle" else _an_aus(rest[0], benutzung)
            monitor_setzen(neu)
            print(f"Monitor-Mode: {an_text(neu)}")
        else:
            raise Fehler(tr("Benutzung: ", "Usage: ") + benutzung)

    elif befehl in ("check", "pruefen"):
        pruefen()

    elif befehl == "reinit":
        if len(rest) != 1:
            raise Fehler(tr("Benutzung: ", "Usage: ") + "uconsole-ctl reinit <modul|all>")
        module = _module_aus(rest[0])
        reinit(module)
        print(tr("Neu gestartet: ", "Restarted: ") + ", ".join(m.upper() for m in module))

    elif befehl == "auto":
        if not rest:
            for m, an in auto_laden().items():
                print(f"{m.upper():<6}{ja_text(an)}")
        elif rest == ["apply"]:
            an = auto_anwenden()
            print(tr("Eingeschaltet: ", "Switched on: ") + (", ".join(m.upper() for m in an) or tr("nichts", "nothing")))
        elif len(rest) == 2:
            module = _module_aus(rest[0])
            wert = _an_aus(rest[1], "uconsole-ctl auto <modul|all> on|off")
            auto_setzen(module, wert)
            print(f"Auto {an_text(wert)}: {', '.join(m.upper() for m in module)}")
        else:
            raise Fehler(tr("Benutzung: ", "Usage: ") + "uconsole-ctl auto [<modul|all> on|off | apply]")

    elif befehl == "gui":
        return gui()

    elif befehl in ("gui-auto", "autostart"):
        if len(rest) != 1:
            raise Fehler(tr("Benutzung: ", "Usage: ") + "uconsole-ctl gui-auto on|off")
        wert = _an_aus(rest[0], "uconsole-ctl gui-auto on|off")
        gui_autostart_setzen(wert)
        print(f"GUI-Autostart: {an_text(wert)}")

    elif befehl == "install":
        installieren()

    elif befehl == "uninstall":
        deinstallieren()

    else:
        raise Fehler(tr(f"Unbekannter Befehl '{argumente[0]}'. Hilfe: ",
                        f"Unknown command '{argumente[0]}'. Help: ") + "uconsole-ctl help")

    return 0


def main():
    try:
        return cli(sys.argv[1:])
    except SchonOffen:
        print(tr("Die GUI läuft bereits – ihr Statusfenster wird geöffnet.",
                 "The GUI is already running – opening its status window."))
        return 0
    except Fehler as e:
        print(tr("Fehler: ", "Error: ") + str(e), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    except BrokenPipeError:      # z. B. bei "uconsole-ctl status | head"
        return 0


if __name__ == "__main__":
    sys.exit(main())
