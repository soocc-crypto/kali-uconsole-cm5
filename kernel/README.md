# Kernel

Raspberry-Pi-Kernel (`rpi-6.18.y`) + uConsole-Treiber + Kali-Patch für WLAN-Injection.

Bauen: `./build/kernel.sh` → Pakete in `/srv/uconsole-build/out/kernel/`

## Herkunft

uConsole-Treiber und Patches aus [OuinOuin74/linux-clockwork-arch](https://github.com/OuinOuin74/linux-clockwork-arch) (`eef4936`),
basierend auf [ak-rex/ClockworkPi-linux](https://github.com/ak-rex/ClockworkPi-linux) und ClockworkPi.
Geändert: nur CM5; AXP228 auf eigenem I2C-Bus; Ethernet nicht abgeschaltet (RJ45 am Upgrade-Kit). Lizenz: GPL-2.0.
