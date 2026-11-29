# Build

Läuft auf x86-64-Debian. Einmalig: `sudo apt install podman qemu-user-binfmt`

1. `./build/kernel.sh` – Kernel und Header als `.deb`
2. `./build/image.sh` – Image (`out/image/*.img.xz`), fragt nach dem sudo-Passwort
