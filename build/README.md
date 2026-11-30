# Build

Läuft auf x86-64-Debian. Einmalig: `sudo apt install podman qemu-user-binfmt`

Gebaut wird auf einem eigenen Datenträger (ext4, ab ca. 60 GB), eingehängt unter `/srv/uconsole-build`, z. B. per fstab:
`LABEL=uconsole-build /srv/uconsole-build ext4 defaults,noatime,nofail 0 2`

1. `./build/kernel.sh` – Kernel und Header als `.deb`
2. `./build/image.sh` – Image (`out/image/*.img.xz`), fragt nach dem sudo-Passwort

Zwischenspeicher unter `cache/`: heruntergeladene Pakete und das fertige Grundsystem.
Der nächste Build packt es aus und aktualisiert nur (`apt full-upgrade`).
`./build/image.sh --neu` installiert das Grundsystem komplett neu.
Im Image steht die Version in `/etc/uconsole-release`.

Eigene Pakete: `./build/packages.sh` baut `uconsole-base`, `uconsole-ctl`, `uconsole-tools` und die Kernel-Metapakete
nach `out/packages/` (ruft `image.sh` automatisch auf).

Paketquelle: `./build/repo.sh testing` baut die Pakete und veröffentlicht sie mit dem Kernel signiert auf
GitHub Pages (Zweig `gh-pages`), `./build/repo.sh stable` übernimmt den getesteten Stand.
Braucht `apt-utils` und den privaten GPG-Schlüssel (bleibt auf dem Build-Rechner).
