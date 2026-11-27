# uconsole-base

Grundpaket für den uConsole (noch nicht umgesetzt). Geplanter Inhalt:

- config.txt-Teile, cmdline.txt ohne serielle Konsole auf `serial0` (stört GPS)

- systemd-Overrides (meshtasticd, gpsd) statt geänderter Systemdateien
- GPS-Verteilung: gpsd liest `/dev/ttyAMA0`, weitere Programme bekommen die Daten über gpsd bzw. eine virtuelle Schnittstelle
- Kopplung von Diensten an AIO-Module (z. B. meshtasticd → LoRa an)
- Bluetooth-Dienst aktiv, Standard-Adapter festgelegt
