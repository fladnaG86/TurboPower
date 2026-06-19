#!/bin/bash
# setup-autostart.sh — abilita l'avvio automatico di TurboPower.app al login.
# User-level: niente sudo. Crea un LaunchAgent per-utente in ~/Library/LaunchAgents
# che apre l'app al login. Il root daemon parte gia' al boot via launchd; questo
# fa partire la GUI all'login dell'utente.
#
# Usa:  bash setup-autostart.sh           (abilita)
#       bash setup-autostart.sh --off     (disabilita/rimuove)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# L'app e' accanto a questo script in build/ (TurboPower.app) o alla radice (build/).
if   [ -d "$HERE/TurboPower.app" ];                    then APP="$HERE/TurboPower.app"
elif [ -d "$HERE/build/TurboPower.app" ];             then APP="$HERE/build/TurboPower.app"
else echo "!! TurboPower.app non trovato vicino a $HERE. Esegui prima 'make'."; exit 1; fi

LABEL="local.turbopower.app"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST="$PLIST_DIR/$LABEL.plist"
UID_="$(id -u)"
DOMAIN="gui/$UID_"

mkdir -p "$PLIST_DIR"

if [ "${1:-}" = "--off" ]; then
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  echo "Autostart rimosso. L'app non partira' piu' al login."
  exit 0
fi

# Resolve path assoluto dell'eseguibile dentro il bundle.
EXEC="$APP/Contents/MacOS/TurboPower"
if [ ! -x "$EXEC" ]; then echo "!! Eseguibile mancante: $EXEC"; exit 1; fi

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$EXEC</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
EOF

# (re)carica il LaunchAgent: bootout se gia' presente, poi bootstrap + enable.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
launchctl bootstrap "$DOMAIN" "$PLIST"
launchctl enable "$DOMAIN/$LABEL"

echo "Autostart abilitato."
echo "  App:   $APP"
echo "  Plist: $PLIST"
echo "  Al prossimo login TurboPower partira' in automatico (icona ⚡ nella barra)."
echo "Per disabilitare:  bash setup-autostart.sh --off"