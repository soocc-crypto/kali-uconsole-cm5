# Bauen und freigeben

Was zu tun ist, wenn es eine neue Version gibt – und was die Knöpfe auf der Bau-Seite
bedeuten. Technische Einzelheiten zu den Skripten stehen in [`build/README.md`](../build/README.md).

## Die Rollenverteilung

**GitHub baut, der Laptop veröffentlicht.** Das ist die wichtigste Regel. Actions kann alles
bauen, aber nicht signieren – der private GPG-Schlüssel liegt auf dem Laptop und bleibt dort.
Fertige Pakete hängen deshalb erst einmal am Vorab-Release `ci-bau` und warten.

```
Bau-Seite  →  GitHub Actions  →  ci-bau  →  holen.sh  →  repo.sh  →  Paketquelle
   (Knopf)        (baut)        (wartet)      (Laptop)    (signiert)     (Gerät)
```

## Die Bau-Seite

Erreichbar auf dem Heimserver. Oben die Versionstabelle, darunter die Knopfleiste. Jedes
Auswahlfeld gehört zu dem Knopf **rechts daneben**.

| Knopf | Felder davor | Was er tut |
|---|---|---|
| **Alles Neue bauen** | – | prüft selbst und baut alles, was veraltet ist, bis zu drei gleichzeitig. Trägt die neue Version danach ins Build-Skript ein. Der Normalfall. |
| **Kernel bauen** | Zweig | baut den Kernel aus `rpi-6.18.y` oder `rpi-7.0.y`. Der Sammelknopf fasst den Kernel nicht an. |
| **Software bauen** | Programm, Version, Kanal | baut ein einzelnes Programm. Version leer = die eingetragene. Kanal entscheidet, ob Pakete über 95 MB gleich in die große Paketquelle gehen. |
| **Image bauen** | Kanal, Katalog, Grundsystem | baut das fertige Image für `stable` (6.18er) oder `testing` (7er) und hängt es als Vorabversion an. Katalog `ja` trägt es zusätzlich in den Raspberry-Pi-Imager ein. |
| **Versionen prüfen** | – | fragt nur die Hersteller ab und schreibt das Issue neu. Baut nichts. |
| **Pakete** | – | baut die eigenen `uconsole-*`-Pakete als Probe. Läuft sonst automatisch bei jeder Änderung an `packages/`. |
| **Neu laden** | – | holt nur die Anzeige frisch, startet nichts. |

## Die Tabelle lesen

Links steht, was ausgeliefert wird, rechts, was es beim Hersteller gibt.

- **Programme mit fester Version** (Hermes, SatDump, URH, AIS-catcher, ZephCore, OnAir):
  links die Version aus dem Build-Skript. Sie wird nach einem erfolgreichen Bau automatisch
  hochgesetzt – `NEU` verschwindet also von selbst.
- **Programme mit festem Commit** (SDR++Brown, Tempest-SDR): dasselbe mit Commits.
- **Programme ohne feste Version** (tar1090, PyGPSClient, OpenWebRX): die bauen immer den
  neuesten Stand. Verglichen wird deshalb die veröffentlichte Version mit der Versionsdatei
  beim Hersteller.
- **Kernel**: eine Zeile je Zweig. Links die Version, die im Kanal `dev` liegt, rechts der
  Kopf des Zweigs. Hier verschwindet `NEU` erst nach `repo.sh dev`, nicht nach dem Bauen.

Die Tabelle stammt aus dem Issue „Neue Versionen bei den Herstellern" und ändert sich nur,
wenn eine Prüfung läuft: montags von selbst, sonst auf Knopfdruck.

## Der übliche Ablauf

**Software ist veraltet:**

1. Auf der Seite **Alles Neue bauen** drücken
2. Auf dem Laptop:

   ```
   ./build/holen.sh
   ./build/repo.sh dev
   ```
3. Auf der uConsole testen: `sudo apt update && sudo apt full-upgrade`
4. Wenn es läuft: `./build/repo.sh stable`

**Neuer Kernel:**

1. **Kernel bauen** mit dem gewünschten Zweig
2. `./build/holen.sh` – sortiert die Pakete selbst nach `out/kernel` bzw. `out/kernel-7`
3. `./build/repo.sh dev`
4. Auf der uConsole `sudo apt update && sudo apt full-upgrade`. Am Ende fragt apt, ob der
   neue Kernel jetzt auf Probe starten soll. Mit `j` startet die uConsole neu; kommt sie
   hoch, wird der Kernel übernommen, sonst ist nach dem nächsten Start der alte wieder aktiv.
5. `./build/repo.sh stable` (LTS) bzw. `./build/repo.sh testing` (7er)

**Neues Image:**

1. **Image bauen**, Kanal wählen, Katalog zunächst auf `nein`
2. Das Image hängt danach als Vorabversion `image-DATUM` bzw. `image-testing-DATUM` an GitHub
3. Passt es, denselben Lauf mit Katalog `ja` wiederholen – oder auf dem Laptop
   `./build/imager.sh DATEI.img.xz`. Erst dann steht es im Raspberry Pi Imager.

## Die drei Kanäle

| Kanal | Kernel | wofür |
|---|---|---|
| `dev` | beide | alles frisch Gebaute, nur zum Testen. Im Menü nicht auswählbar. |
| `stable` | 6.18er LTS | der Normalfall |
| `testing` | 7er | zum Ausprobieren |

Eine Freigabe ist immer eine Momentaufnahme von `dev`: `repo.sh stable` nimmt alles mit, nur
nicht den 7er-Kernel, `repo.sh testing` alles außer dem LTS-Kernel. Die Software ist in beiden
Kanälen dieselbe – es muss also nichts doppelt gebaut werden, aber `repo.sh testing` muss
laufen, damit dort überhaupt der aktuelle Stand ankommt.

Auf dem Gerät wird der Kanal im Menü unter **Kernel → Zweig** umgestellt. Das schreibt die
Paketquelle um, stellt die große Paketquelle mit um und installiert das passende Metapaket.

## Wenn etwas schiefgeht

| Meldung | Grund |
|---|---|
| `Kein Kernel im Kanal testing` | der 7er-Kernel ist noch nicht freigegeben – erst bauen, `repo.sh dev`, `repo.sh testing` |
| `Build-Platte nicht eingehängt` | nur auf dem Laptop: die Platte unter `/srv/uconsole-build` fehlt |
| `… ist größer als 2 GiB` | GitHub Releases nimmt die Datei nicht an |
| Lauf bricht beim Holen der Quellen ab | meist ein Netz-Zeitlimit, einfach neu starten |
| Tabelle ändert sich nicht | es lief keine Prüfung – **Versionen prüfen** drücken |
