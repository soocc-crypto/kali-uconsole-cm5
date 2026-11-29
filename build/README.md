# Build

Läuft auf x86-64-Debian. Einmalig: `sudo apt install podman qemu-user-binfmt`

Gebaut wird auf einem eigenen Datenträger (ext4, ab ca. 60 GB), eingehängt unter `/srv/uconsole-build`, z. B. per fstab:
`LABEL=uconsole-build /srv/uconsole-build ext4 defaults,noatime,nofail 0 2`

1. `./build/kernel.sh` – Kernel und Header als `.deb`
2. `./build/image.sh` – Image (`out/image/*.img.xz`), fragt nach dem sudo-Passwort
