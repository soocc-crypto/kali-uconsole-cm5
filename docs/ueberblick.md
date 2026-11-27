# Überblick

Kali Linux für den ClockworkPi uConsole mit Raspberry Pi CM5.

## Unterstützte Hardware

- ClockworkPi uConsole mit **Raspberry Pi CM5**
- HackerGadgets **AIO V2** (SDR, LoRa, GPS, RTC, USB-Hub)
- HackerGadgets **Upgrade-Kit** (NVMe)
- HackerGadgets **AC1200** USB-C WiFi

## Dateisystem

- System auf **Btrfs**
- Automatische Snapshots vor jeder Paketänderung – fehlerhafte Updates lassen sich zurückrollen

## Pakete und Updates

- Das System kommt direkt von **Kali**.
- Eigene Pakete dieses Projekts kommen aus einem signierten apt-Repository.
- Updates wie gewohnt mit `apt full-upgrade`.

## Erster Start

- Sprache und Zeitzone werden beim ersten Start gewählt.
- Die Partition wird automatisch auf die volle Größe von SD-Karte bzw. NVMe vergrößert.
- Weitere Software über ein Auswahl-Menü.
