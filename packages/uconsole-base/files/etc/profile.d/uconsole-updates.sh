# uconsole-base: beim Anmelden sagen, ob Aktualisierungen bereitstehen (wie bei Debian).
# Gezählt wird vom Dienst uconsole-update-check; hier wird nur der gemerkte Stand gezeigt.
if [ -n "${PS1-}" ] && [ -r /var/lib/uconsole/updates ]; then
    __uc_anzahl=$(sed -n 's/^ANZAHL=//p' /var/lib/uconsole/updates 2>/dev/null | head -1)
    __uc_stand=$(sed -n 's/^STAND=//p' /var/lib/uconsole/updates 2>/dev/null | head -1)
    case ${__uc_anzahl:-0} in ''|*[!0-9]*) __uc_anzahl=0 ;; esac
    case ${__uc_stand:-0} in ''|*[!0-9]*) __uc_stand=0 ;; esac
    # Stand älter als 7 Tage nicht mehr anzeigen (wäre nur noch geraten)
    if [ "$__uc_anzahl" -gt 0 ] && [ $(( $(date +%s) - __uc_stand )) -lt 604800 ]; then
        case ${LANG-} in
            de*) printf '\n%s Aktualisierungen stehen bereit. Einspielen mit: sudo apt update && sudo apt full-upgrade\n\n' "$__uc_anzahl" ;;
            *)   printf '\n%s updates are available. Install with: sudo apt update && sudo apt full-upgrade\n\n' "$__uc_anzahl" ;;
        esac
    fi
    unset __uc_anzahl __uc_stand
fi
