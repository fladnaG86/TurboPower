#!/bin/bash
# install.sh — one-time install of the TurboPower root helper + VoltageShift.
# Run with:  sudo bash install.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# Lo script puo' essere lanciato da dentro build/ (layout consegnato dal Makefile,
# con turbopower-daemon/staging/TurboPower.app accanto a questo script) oppure
# dalla radice del repo (con build/ come sottodirectory). Risolvo di conseguenza.
if   [ -x "$HERE/turbopower-daemon" ];        then BUILD="$HERE"          # dentro build/
elif [ -x "$HERE/build/turbopower-daemon" ]; then BUILD="$HERE/build"     # radice repo
else                                                BUILD="$HERE"; fi
if   [ -d "$BUILD/staging" ]; then STAGING="$BUILD/staging"                # build/staging
elif [ -d "$HERE/staging" ];  then STAGING="$HERE/staging"                 # repo/staging
else                                STAGING="$HERE/staging"; fi

DAEMON_SRC="$BUILD/turbopower-daemon"
DAEMON_DST="/usr/local/sbin/turbopower-daemon"
PLIST="/Library/LaunchDaemons/local.turbopower.plist"
STATE_DIR="/usr/local/etc/turbopower"
SOCKET_PATH="/var/run/turbopower.sock"

VS_CLI_SRC="$STAGING/usr/local/bin/voltageshift"
VS_CLI_DST="/usr/local/bin/voltageshift"
VS_KEXT_SRC="$STAGING/Library/Extensions/VoltageShift.kext"
VS_KEXT_DST="/Library/Extensions/VoltageShift.kext"

echo "==> TurboPower installer (richiede root)"

if [ "$(id -u)" -ne 0 ]; then echo "Esegui con: sudo bash install.sh"; exit 1; fi

# --- 1. VoltageShift CLI ---
if [ -x "$VS_CLI_SRC" ]; then
  echo "==> Installo voltageshift CLI -> $VS_CLI_DST"
  install -m 0755 "$VS_CLI_SRC" "$VS_CLI_DST"
else
  echo "!! voltageshift CLI non trovato in staging ($VS_CLI_SRC)."
  echo "   Buildalo prima (vedi README). Procedo comunque con il daemon."
fi

# --- 2. VoltageShift kext ---
if [ -d "$VS_KEXT_SRC" ]; then
  echo "==> Installo kext -> $VS_KEXT_DST"
  rm -rf "$VS_KEXT_DST"
  cp -R "$VS_KEXT_SRC" "$VS_KEXT_DST"
  chown -R root:wheel "$VS_KEXT_DST"
else
  echo "!! kext non trovato in staging ($VS_KEXT_SRC)."
fi

# --- 3. state dir ---
mkdir -p "$STATE_DIR"
chown root:wheel "$STATE_DIR"
chmod 0755 "$STATE_DIR"

# --- 4. daemon binary ---
if [ ! -x "$DAEMON_SRC" ]; then
  echo "!! Daemon non buildato: $DAEMON_SRC mancante. Esegui prima 'make'."; exit 1; fi
# /usr/local/sbin non esiste di default su macOS: lo creo prima di installarci il daemon.
mkdir -p "$(dirname "$DAEMON_DST")"
chown root:wheel "$(dirname "$DAEMON_DST")"
chmod 0755 "$(dirname "$DAEMON_DST")"
echo "==> Installo daemon -> $DAEMON_DST"
install -m 0755 -o root -g wheel "$DAEMON_SRC" "$DAEMON_DST"

# --- 5. launchd plist ---
echo "==> Scrivo $PLIST"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.turbopower</string>
  <key>ProgramArguments</key>
  <array>
    <string>$DAEMON_DST</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>/var/log/turbopower-daemon.log</string>
</dict>
</plist>
EOF
chmod 0644 "$PLIST"
chown root:wheel "$PLIST"

# --- 6. bootstrap launchd ---
echo "==> Avvio il daemon (launchd)"
launchctl bootout system "$PLIST" 2>/dev/null || true
launchctl bootstrap system "$PLIST"

sleep 1
if [ -S "$SOCKET_PATH" ]; then
  echo "==> Socket OK: $SOCKET_PATH"
else
  echo "!! Socket non creato. Controlla: sudo launchctl print system/local.turbopower"
fi

# --- 7. carica kext ---
if [ -d "$VS_KEXT_DST" ]; then
  echo "==> Carico il kext"
  kextload -b com.sicreative.VoltageShift 2>&1 || true
  echo
  echo "  IMPORTANTE: se il caricamento richiede approvazione,"
  echo "  vai in Impostazioni di Sistema > Privacy e sicurezza > consenti il kext, poi riavvia."
fi

# --- 8. SIP reminder ---
echo
echo "=========================================================="
echo " PREREQUISITO: l'eccezione kext di SIP deve essere attiva."
echo " Recovery (Cmd+R all'avvio) -> Terminale:"
echo "     csrutil enable --without kext"
echo " poi riavvia. Senza questo il kext NON si carica."
echo "=========================================================="
echo

# --- 9. autostart della GUI al login (per-utente, no privilegi) ---
# Lancia setup-autostart.sh come utente reale: il LaunchAgent deve finire
# in ~/Library/LaunchAgents dell'utente vero, non in /var/root.
if [ -x "$BUILD/setup-autostart.sh" ]; then
  REAL_USER="${SUDO_USER:-$USER}"
  REAL_HOME="$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
  [ -z "$REAL_HOME" ] && REAL_HOME="$(eval echo "~$REAL_USER" 2>/dev/null)"
  echo "==> Abilito avvio automatico dell'app al login (utente: $REAL_USER)"
  sudo -u "$REAL_USER" env HOME="$REAL_HOME" bash "$BUILD/setup-autostart.sh" || \
    echo "   (autostart non configurato — puoi abilitarlo dopo con: bash $BUILD/setup-autostart.sh)"
fi

echo
echo "Fatto. Avvia l'app:  open $BUILD/TurboPower.app"
echo "Log daemon:          tail -f /var/log/turbopower-daemon.log"