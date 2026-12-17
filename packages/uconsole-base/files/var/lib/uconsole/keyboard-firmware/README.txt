Tastatur-Firmware der uConsole / uConsole keyboard firmware
===========================================================

DEUTSCH
-------
In diesen Ordner legst du die Firmware-Datei für die uConsole-Tastatur (eine
*.bin). uConsole-Einstellungen (uconsole-config) → System → Tastatur-Firmware
erkennt sie dann und kann sie aufspielen oder die Tastatur damit zurücksetzen.

Die Datei ist bewusst NICHT mitgeliefert: Die Firmware stammt von ClockworkPi und
hat keine klare Lizenz, darf also nicht Teil dieses Pakets sein. Du lädst sie
selbst von der offiziellen Quelle:

  ClockworkPi uConsole (GitHub) → Ordner Bin/uconsole_keyboard_flash
  bzw. die dort beschriebene Art, die Firmware zu bauen.

Datei hierher kopieren (Beispiel):

  sudo cp ~/Downloads/uconsole_keyboard.ino.bin /var/lib/uconsole/keyboard-firmware/

Reserve (Rückfall): Lege eine bekannt gute Firmware hierher und wähle im Menü
„Reserve festlegen“. Nach dem Aufspielen einer neuen Firmware testest du die
Tastatur per Tastendruck – reagiert sie nicht, wird die Reserve automatisch
zurückgespielt. Kein Download nötig.

Hinweis: Nur die Original-Firmware behält die serielle Schnittstelle (ttyACM0).
Community-Firmware (z. B. QMK) ändert das Verhalten und kann die Beschriftung der
Tasten nicht mehr treffen – nur verwenden, wenn du weißt, was du tust.


ENGLISH
-------
Put the uConsole keyboard firmware file (a *.bin) into this folder. uConsole
settings (uconsole-config) → System → Keyboard firmware will detect it and can
flash it or reset the keyboard with it.

The file is intentionally NOT shipped: the firmware is ClockworkPi's and has no
clear license, so it must not be part of this package. Download it yourself from
the official source:

  ClockworkPi uConsole (GitHub) → folder Bin/uconsole_keyboard_flash
  or build it the way described there.

Copy the file here (example):

  sudo cp ~/Downloads/uconsole_keyboard.ino.bin /var/lib/uconsole/keyboard-firmware/

Reserve (fallback): put a known-good firmware here and choose "Set reserve" in the
menu. After flashing a new firmware you test the keyboard by pressing keys – if it
does not respond, the reserve is restored automatically. No download needed.

Note: only the stock firmware keeps the serial interface (ttyACM0). Community
firmware (e.g. QMK) changes behaviour and can no longer match the printed key
legends – only use it if you know what you are doing.
