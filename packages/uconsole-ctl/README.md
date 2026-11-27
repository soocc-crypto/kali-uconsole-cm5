# uconsole-ctl

Steuerprogramm für den uConsole und die Module des HackerGadgets AIO V2 (GPS, LoRa, SDR, internes USB) – Kommandozeile und Tray-GUI (PyQt6).
Eigenständig entwickelt.

```
uconsole-ctl status                      Zustand, Auto-Einstellungen und Akku
uconsole-ctl <modul> on|off|toggle       Modul schalten (gps, lora, sdr, usb)
uconsole-ctl reinit <modul|all>          Modul aus- und wieder einschalten
uconsole-ctl auto [<modul|all> on|off]   Modul beim Start automatisch einschalten
uconsole-ctl auto apply                  Auto-Module jetzt einschalten
uconsole-ctl gui                         Tray-Programm starten
uconsole-ctl gui-auto on|off             Tray-Programm beim Login starten
uconsole-ctl check                       System, GPIO-Werkzeug und Rechte prüfen
sudo uconsole-ctl install | uninstall    Installieren / entfernen
```

GPIO-Zugriff über `pinctrl` (Raspberry Pi OS) oder `gpiod` 1/2 (Debian, Kali, Parrot) – wird automatisch erkannt.

**Offen:** Kopplung an Dienste per systemd, Startroutine als Systemdienst beim Booten, Debian-Paketierung.

Icon `pcb-board.png`: selbst erstellt, ebenfalls GPL-3.0-or-later.
