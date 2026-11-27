# Build

Build-Skripte für Kernel, Pakete und Image. Sie laufen auf einem x86-64-Debian-Rechner (getestet: Debian 13), nicht auf dem uConsole.

| Skript | Zweck | Stand |
|---|---|---|
| `kernel.sh` | Kernel- und Header-Paket bauen (im Kali-Container, podman) | fertig, noch nicht auf echter Hardware getestet |

Das Build-Laufwerk ist standardmäßig `/srv/uconsole-build`. Liegt dort nichts eingehängt, aber `/mnt/extern/uconsole-build.img` existiert, wird diese Datei automatisch eingehängt (Pfade per `BUILD_DIR` / `BUILD_IMG` änderbar).

Geplanter Gesamtablauf (Aufbau siehe `docs/ueberblick.md`):

1. Kernel cross-kompilieren → `.deb` (Image + Header)
2. Leeres Image anlegen: Boot FAT32 1 GB, Root Btrfs mit Subvolumes
3. Kali Rolling arm64 hineininstallieren (kali-arm-Skripte im Container, qemu)
4. Eigene Pakete und gewähltes Profil installieren
5. Ausgabe als `.img.xz`
