# KDE Plasma (Wayland)

`kwinoutputconfig.json`: Displayeinstellung für KWin auf dem uConsole-Panel
(720×1280, gedreht, Skalierung 100 %). Ohne sie wählt KWin 200 %.

Die Ersteinrichtung ersetzt `@DSI@` durch den erkannten Anschluss
(DSI-1 oder DSI-2) und legt die Datei ab unter:

- `/var/lib/sddm/.config/` (Anmeldebildschirm, Besitzer sddm)
- `/etc/skel/.config/` und `~/.config/` des angelegten Benutzers
