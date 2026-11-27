# Kernel

Eigener Kernel für den uConsole (CM5): **Raspberry-Pi-Kernel** + **uConsole-Treiber** + **Kali-Patches** (WLAN-Injection).

| Ordner | Inhalt |
|---|---|
| `uconsole/patches/` | Änderungen an vorhandenen Kernel-Dateien (Kconfig/Makefiles, AXP20x-Akku/Netzteil) |
| `uconsole/files/` | neue Dateien: Display-Treiber `panel-cwu50`, Hintergrundbeleuchtung `ocp8178_bl`, Kopfhörer/Lautsprecher-Umschaltung `simple-amplifier-switch`, Overlay `clockworkpi-uconsole-cm5` |
| `config/uconsole-cm5.config` | Kernel-Optionen, die über `bcm2712_defconfig` gelegt werden |
| `hooks/zz-uconsole-firmware` | kopiert einen installierten Kernel auf die Boot-Partition |

Die Kali-Patches werden beim Build automatisch aus dem aktuellen Kali-Quellpaket `linux` geholt (alle Einträge mit „kali“ in `debian/patches/series`).

## Herkunft und Lizenz

Die uConsole-Treiber und -Patches stammen aus
[OuinOuin74/linux-clockwork-arch](https://github.com/OuinOuin74/linux-clockwork-arch) (Stand `eef4936`),
das wiederum auf [ak-rex/ClockworkPi-linux](https://github.com/ak-rex/ClockworkPi-linux) und den Kernel-Patches von ClockworkPi aufbaut.
Angepasst: nur CM5, Overlay-Makefile ohne CM4.
Kernel-Code steht – wie der Linux-Kernel – unter der **GPL-2.0**.

Geprüft: Die Patches lassen sich auf `rpi-6.18.y` (6.18.65) und `rpi-7.0.y` (7.0.9) anwenden.

## Bauen

Voraussetzung auf dem Build-Rechner (Debian 13, x86-64): `sudo apt install podman git`

```bash
./build/kernel.sh                          # Standard: rpi-6.18.y (Langzeitversion von Raspberry Pi)
KERNEL_BRANCH=rpi-7.0.y ./build/kernel.sh  # anderer Zweig
```

Ergebnis in `/srv/uconsole-build/out/kernel/`: `linux-image-…-uconsole_….deb` und `linux-headers-…-uconsole_….deb`.

## Auf einem vorhandenen Kali testen (ohne den alten Kernel zu verlieren)

Der neue Kernel landet in einem **eigenen Unterordner** der Boot-Partition (`uconsole/`). Der alte Kernel bleibt unverändert.

1. Hook installieren und Pakete installieren:
   ```bash
   sudo install -m755 kernel/hooks/zz-uconsole-firmware /etc/kernel/postinst.d/
   sudo install -m755 kernel/hooks/zz-uconsole-firmware /etc/kernel/postrm.d/
   sudo apt install ./linux-image-*-uconsole_*.deb ./linux-headers-*-uconsole_*.deb
   ```
2. In der `config.txt` der Boot-Partition **ganz am Anfang** (vor allen `dtoverlay=`-Zeilen) ergänzen:
   ```ini
   [all]
   os_prefix=uconsole/
   overlay_prefix=uconsole/overlays/
   kernel=kernel_2712.img
   ```
   Wichtig:
   - Die Firmware liest die `config.txt` von oben nach unten – der Block muss vor allen `dtoverlay=`-Zeilen stehen.
   - `os_prefix` wirkt auf Kernel und `cmdline.txt`, **nicht auf Overlays**. Ohne `overlay_prefix` lädt die Firmware die Overlays weiter aus dem alten Ordner `overlays/` (getestet auf CM5).
3. Neu starten und prüfen: `uname -r` muss auf `-uconsole` enden.

**Zurück zum alten Kernel:** die Zeilen `os_prefix=…`, `overlay_prefix=…` und `kernel=…` löschen (notfalls die SD-Karte/NVMe an einem anderen Rechner einhängen) und neu starten.
