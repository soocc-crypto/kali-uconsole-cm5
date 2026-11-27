# kali-uconsole-cm5

Eigenes Kali-Linux-Image für den **ClockworkPi uConsole** mit **Raspberry Pi CM5** und dem **HackerGadgets AIO V2**-Board – gebaut aus offiziellen Quellen, ohne Abhängigkeit von fremden Fertig-Images oder Paketquellen.

> **Status:** frühe Planungs- und Aufbauphase. Noch kein fertiges Image.

*English summary below.*

## Ziele

- **Eigener Kernel:** aktueller Raspberry-Pi-Kernel + uConsole-Treiberpatches + Kali-Patches für WLAN-Injection
- **Kali Rolling** als Unterbau, KDE Plasma; Sprache und Zeitzone wählt man beim ersten Start
- **Btrfs** mit Snapshots (Snapper) – Updates lassen sich zurückrollen
- **Alles als apt-Pakete:** eigene Software und Anpassungen kommen aus einem eigenen, signierten Repository und lassen sich normal aktualisieren
- **Auswahl-Menü** zum Nachinstallieren (Kali-Tools, SDR, Meshtastic, ADS-B …)
- Unterstützung für das **AIO V2** (SDR, LoRa, GPS, RTC, USB) inkl. Steuerprogramm `uconsole-ctl`

## Hardware

- ClockworkPi uConsole mit Raspberry Pi **CM5**
- HackerGadgets Upgrade-Kit (NVMe), AIO V2, AC1200 USB-C WiFi

## Danksagung

Ohne die Vorarbeit der uConsole-Community wäre dieses Projekt nicht möglich:

- Die uConsole-Kernel-Treiber stammen von **ClockworkPi**, **Rex (ak-rex)** und **OuinOuin74** – Details und Lizenz in [`kernel/README.md`](kernel/README.md).
- **HackerGadgets** für die Erweiterungs-Hardware.

## Lizenz

Eigener Code: **GPL-3.0-or-later** (siehe `LICENSE`).
Kernel-Patches unterliegen der GPL-2.0 des Linux-Kernels. Fremdsoftware behält ihre jeweilige Lizenz.

---

## English summary

Custom **Kali Linux image for the ClockworkPi uConsole with Raspberry Pi CM5** and the **HackerGadgets AIO V2** board. Built from upstream sources: Raspberry Pi kernel + uConsole driver patches + Kali wireless-injection patches, Kali Rolling userland (language and timezone chosen at first boot), Btrfs with Snapper snapshots, and all customizations shipped as apt packages from a signed repository. Includes `uconsole-ctl`, a control tool for the uConsole and the AIO V2 modules (SDR, LoRa, GPS, USB).

**Status:** early planning stage – no image yet. Documentation is in German for now.

License: GPL-3.0-or-later.
