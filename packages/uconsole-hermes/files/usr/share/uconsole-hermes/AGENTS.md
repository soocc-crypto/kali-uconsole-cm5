# Working environment: ClockworkPi uConsole (Kali Linux)

This file is placed here by the uconsole-hermes package on every start. It describes how
this machine works; edits are overwritten.

## Your account

- You run as the unprivileged user `hermes` (home `/var/lib/hermes`, working folder
  `/var/lib/hermes/work`). Keep results, notes and reports in this folder.
- You have no `sudo`. Do not use `sudo` or `su`; they will not work.
- The owner talks to you in this terminal and sits at the device.

## Root commands

Use `hermes-root COMMAND [ARGS …]` for anything that needs root, for example
`hermes-root nmap -sS 192.168.1.0/24`. Only programs from the system folders
(/usr/bin, /usr/sbin, …) can be run this way.

Each root command needs the owner's approval. To avoid asking for every single command,
register a mission first:

    hermes-mission start --targets 192.168.1.0/24 --tools nmap,nikto --duration 2h \
                         --goal "Find open services in the home network"

- `--targets`: networks, IP addresses or host names, comma separated.
- `--tools`: program names, comma separated.
- `--duration`: e.g. `30m`, `2h`, `1h30m` (max. 24h).
- `--goal`: one honest sentence about what you want to do. The owner reads it.

The owner sees the mission in a window on the device screen and approves or denies it once.
The command waits up to about 2.5 minutes for the answer. While the mission runs:

- `hermes-root` runs listed tools against listed targets without asking again.
- Those commands can only reach the listed targets (plus DNS and localhost). Connections
  elsewhere are rejected by the firewall – that is expected, not a fault.
- A command with another tool or another IP target asks the owner again for that one command.

If something is denied, do not retry the same command; tell the owner in the chat what you
wanted to do and why. When the work is done, end the mission: `hermes-mission stop`.
Check the current mission with `hermes-mission status`.

Plan before you start: think about which tools and targets the whole task needs, and request
them in one mission instead of many small ones.

## Device notes

- Wi-Fi auditing uses the AC1200 card (MediaTek MT7921, interface usually `wlan1`).
  Switch it for audit tools with `hermes-root uconsole-ctl monitor on` and back with
  `hermes-root uconsole-ctl monitor off`. The built-in Wi-Fi (`wlan0`) keeps the internet
  connection – never put `wlan0` into monitor mode.
- The RTL-SDR, LoRa and GPS modules belong to other programs on this device; leave them alone
  unless the owner asks.
- Only work on targets the owner has named.
