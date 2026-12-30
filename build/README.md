# Build

Läuft auf x86-64-Debian. Einmalig: `sudo apt install podman qemu-user-binfmt`

Gebaut wird auf einem eigenen Datenträger (ext4, ab ca. 60 GB), eingehängt unter `/srv/uconsole-build`, z. B. per fstab:
`LABEL=uconsole-build /srv/uconsole-build ext4 defaults,noatime,nofail 0 2`

1. `./build/kernel.sh` – Kernel und Header als `.deb` (LTS → `out/kernel/`);
   `./build/kernel.sh testing` → `out/kernel-7/`, `./build/kernel.sh experimental` → `out/kernel-experimental/`.
   Welcher Raspberry-Pi-Zweig zu welchem Kanal gehört, steht oben in `kernel.sh`.
2. `./build/image.sh` – Image (`out/image/*.img.xz`), fragt nach dem sudo-Passwort.
   Kernel und eigene Pakete kommen aus dem freigegebenen Kanal, also vorher `repo.sh dev` und `repo.sh stable`.

Zwischenspeicher unter `cache/`: heruntergeladene Pakete und das fertige Grundsystem.
Der nächste Build packt es aus und aktualisiert nur (`apt full-upgrade`).
`./build/image.sh --neu` installiert das Grundsystem komplett neu.
Im Image steht die Version in `/etc/uconsole-release`.

Eigene Pakete: `./build/packages.sh` baut alle Pakete unter `packages/uconsole-*` und die Kernel-Metapakete
`linux-image-uconsole-lts` / `-7` / `-experimental` (+ headers) nach `out/packages/` (`repo.sh dev` startet das selbst, ein eigener Aufruf ist nicht nötig).

Pakete des Herstellers: `./build/thirdparty.sh` holt `rpi-eeprom` und `raspi-utils-core` (vcgencmd) samt
nur bei Raspberry Pi vorhandener Abhängigkeiten unverändert aus Raspberry Pi OS (trixie, signaturgeprüft)
nach `out/thirdparty/`, dazu `meshtasticd` vom Meshtastic-Projekt. `repo.sh dev` nimmt sie mit. Neue Versionen
meldet `versionen.sh`, geholt werden sie über „Software bauen“ (`thirdparty`) oder „Alles Neue bauen“.

MeshCore: `./build/zephcore.sh` baut ZephCore (MeshCore als Linux-Programm, MIT) unverändert aus einem festen
Release-Tag für arm64, mit unserer Funkchip-Voreinstellung `config/zephcore/uconsole-aio-v2.{conf,overlay}`
(SX1262 der AIO V2) → `out/zephcore/zephcore_*_arm64.deb`. Der erste Lauf lädt Zephyr (einige GB) nach
`cache/zephcore/`. `repo.sh dev` nimmt das Paket mit.

Reticulum: `./build/reticulum.sh` packt Reticulum und LXMF unverändert aus Git-Tags (reines Python),
`./build/rnode-nomu.sh` übernimmt das arm64-Paket von rnode-nomu (SX1262 als RNode) aus dem festen Release,
`./build/meshchatx.sh` packt MeshChatX (Programm mit Fenster) mit eigenem Python nach /opt/meshchatx.
Alle ohne Container, `repo.sh dev` nimmt sie mit.

SDR++Brown: `./build/sdrpp-brown.sh` baut den SDR++-Fork mit DAB+/FT8/Pager-Decodern unverändert aus einem festen
Commit in einem arm64-Kali-Container (über qemu, erster Build 1–2 h) → `out/sdrpp-brown/sdrpp-brown_*_arm64.deb`
(ersetzt Kalis `sdrpp`). Discord-Anzeige, TETRA und SDRplay sind abgeschaltet. `repo.sh dev` nimmt das Paket mit.

Flugradar-Karte: `./build/tar1090.sh` übernimmt die Webseite tar1090 unverändert aus einem festen Commit (nur
Version + Cachebust wie ihr install.sh, ohne Container) → `out/tar1090/tar1090_*_all.deb`. Die Flugzeug-Datenbank
lädt uconsole-adsb auf dem Gerät nach.

Paketquelle (GitHub Pages, Zweig `gh-pages`), vier Kanäle:
- `./build/repo.sh dev` – baut die Pakete und lädt alles (alle Kernel + Software) nach `dev` (nur zum Testen)
- `./build/repo.sh stable` – gibt den Stand von `dev` frei, mit LTS-Kernel
- `./build/repo.sh testing` – gibt den Stand von `dev` frei, mit dem Kernel für `testing`
- `./build/repo.sh experimental` – gibt den Stand von `dev` frei, mit dem neuesten Kernel
Braucht `apt-utils` und den privaten GPG-Schlüssel (bleibt auf dem Build-Rechner).

OnAir: `./build/onair.sh` übernimmt das fertige arm64-Paket von OnAir (on-air.dev, GPL-3.0-or-later)
in einer festen Version unverändert (Prüfung gegen SHA256SUMS des Releases) → `out/onair/onair_*_arm64.deb`.
Mit ca. 180 MB zu groß für GitHub Pages: `repo.sh` legt Pakete über 95 MB in die Paketquelle für große
Pakete (GitHub Releases `large-<kanal>`, braucht `gh auth login`); uconsole-base trägt sie auf dem Gerät ein.

URH (Universal Radio Hacker): `./build/urh.sh` baut URH aus einem festen Git-Tag im Kali-arm64-Container
(qemu), nur mit RTL-SDR-Treiber → `out/urh/urh_<version>_arm64.deb`. uconsole-sdr-analysis bringt `urh` mit
und legt über dpkg-divert den SDR-Verriegelungs-Starter davor. Nach Python-Versionssprung in Kali neu bauen.

Hermes Agent: `./build/hermes-agent.sh` führt den offiziellen Installer von Hermes Agent (Nous Research, MIT)
auf einem festen Release-Tag (`HERMES_TAG`) unverändert im Kali-arm64-Container (qemu) aus und packt das
Ergebnis als `out/hermes-agent/hermes-agent_<version>_arm64.deb` (Benutzer `hermes`, `/var/lib/hermes`; ohne
Browser/Computer-Use/Gateway). Mehrere hundert MB → große Paketquelle. Bedienung und Root-Freigabe macht
`uconsole-hermes`. Protokoll des Installers: `out/hermes-agent/hermes-install.log`.

Weitere Programme, alle nach demselben Muster (`out/<name>/`, `repo.sh dev` nimmt sie mit):
`ais-catcher.sh` (Schiffe), `openwebrx.sh` (Web-SDR samt Decodern, darunter acarsdec und dumpvdl2),
`pygpsclient.sh` (GNSS-Anzeige), `satdump.sh` (Wettersatelliten), `tempest-sdr.sh`
(Bildschirm-Abstrahlung), `artex.sh` (Pentest-System, Go-Cross-Compile ohne qemu).
`image-customize.sh` ruft nur `image.sh` auf, `pin.sh` nutzen die Workflows (siehe unten).

`sdrangel-wisdom.sh` rechnet die FFT-Pläne für SDRangel vor (nur auf arm64, bei GitHub etwa 1 Stunde).
Ohne sie steht SDRangel bei jedem Start rund 5 Minuten am Startbild. Nach einem FFTW-Update in Kali neu
bauen, `versionen.sh` meldet das.

Wird ein Programm aufgegeben: Paketname in `repo.sh` bei `AUFGEGEBEN` eintragen, sonst bleibt es in
der Paketquelle.

Raspberry Pi Imager: `./build/imager.sh` lädt das neueste `out/image/*.img.xz` als GitHub Release `image-DATUM`
(Vorabversion, mit `.sha256`) hoch und trägt es in `rpi-imager.json` auf GitHub Pages ein (die letzten 3 Images,
neuestes zuerst). Im Imager ab 2.0: App-Optionen → Content Repository → eigene URL
`https://soocc-crypto.github.io/kali-uconsole-cm5/rpi-imager.json` (oder `rpi-imager --repo <URL>`).
`init_format` ist `none`: Der Imager bietet keine eigenen Voreinstellungen an, das macht die Ersteinrichtung.
Braucht `gh` (angemeldet) und `python3`; nutzt dieselbe gh-pages-Arbeitskopie wie `repo.sh`.

## GitHub Actions

Actions **baut**, veröffentlicht aber nicht – der GPG-Schlüssel bleibt auf dem Freigabe-Rechner.
Die fertigen .debs hängen am Vorab-Release `ci-bau`.

| Workflow | Wann | Läuft auf | Was |
|---|---|---|---|
| Pakete | bei Änderungen an `packages/` | x86-64 | baut die eigenen Pakete als Prüfung, Ergebnis als Artefakt |
| Alles Neue bauen | von Hand, ein Knopf | **arm64 nativ** | prüft erst, baut dann alles Veraltete parallel mit der neuen Version und trägt sie danach ein |
| Software bauen | von Hand | **arm64 nativ** | ein Programm (Name des Build-Skripts), wahlweise mit anderer Version als der eingetragenen; .debs nach `ci-bau`, Pakete über 95 MB zusätzlich nach `large-dev` |
| Kernel bauen | von Hand, Kanal wählbar | x86-64 (Cross-Compile) | Kernel-.debs nach `ci-bau` |
| Image bauen | von Hand | **arm64 nativ** | baut das Image für `stable` (6.18er) oder `testing` (7er), hängt es als Vorabversion `image[-testing]-DATUM` an; Imager-Katalog nur auf Wunsch |
| Versionen prüfen | zweimal täglich | x86-64 | meldet neue Hersteller-Versionen als Issue |

Ablauf auf dem Freigabe-Rechner:

```
./build/holen.sh        # lädt aus ci-bau in die out/-Ordner
./build/repo.sh dev     # signiert und veröffentlicht
```

`./build/versionen.sh` zeigt dasselbe wie der regelmäßige Lauf auch lokal an. In der Tabelle steht
jedes Programm: die mit festgenagelter Version im Vergleich zum Hersteller-Tag, die ohne (OpenWebRX,
Meshtastic, Raspberry-Pi-Werkzeuge) im Vergleich der veröffentlichten Version mit der beim Hersteller,
dazu je eine Zeile pro Kernel-Kanal.

Nach einem erfolgreichen Build trägt Actions die gebaute Version selbst ins Build-Skript ein
(`./build/pin.sh <programm> <version> --eintragen`) und schiebt die Änderung nach main. Damit
meldet `versionen.sh` das Programm nicht weiter als neu. Von Hand geht es genauso; ohne
`--eintragen` wird nur die Datei geändert.
Die arm64-Runner sind für öffentliche Repos kostenlos und bauen nativ – kein qemu, also
deutlich schneller als auf dem Laptop. Die Build-Skripte erkennen das selbst: Die Prüfung auf
arm64-Emulation entfällt auf einem arm64-Rechner, und ohne Build-Platte (`GITHUB_ACTIONS`)
wird im Arbeitsverzeichnis gebaut.
