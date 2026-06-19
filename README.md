# TurboPower

App menu bar per **disabilitare/abilitare il Turbo Boost** e impostare i **Power Limit (PL1/PL2)** su un MacBook Pro Intel con **VoltageShift**. Niente undervolt (la CPU i9-9980HK è `OC_Locked` in hardware): l'unica leva software è turbo + power limit.

## Architettura

```
TurboPower.app (utente) ──socket unix──> turbopower-daemon (root, launchd) ──> voltageshift ──kext──> MSR
```

- Il daemon gira come root e applica i comandi `voltageshift`. Riapplica l'ultimo stato al boot.
- La GUI non ha privilegi; parla al daemon via socket `/var/run/turbopower.sock`.

## File

- `daemon/Daemon.swift` — server socket + exec voltageshift + persistenza stato in `/usr/local/etc/turbopower/state.json`
- `app/TurboPowerApp.swift` — menu bar SwiftUI
- `Makefile` — build con `swiftc` (no progetto Xcode)
- `install.sh` — installer one-time (richiede sudo): installa daemon + launchd plist + voltageshift CLI + kext + abilita autostart dell'app
- `setup-autostart.sh` — abilita/disabilita l'avvio automatico dell'app al login (user-level, no sudo)
- `staging/` — voltageshift CLI + kext (estratti dalla release 1.25) — **non incluso nel repo** (binari di terzi), vedi sotto

## Ottenere VoltageShift (binari di terzi)

`staging/` non è nel repo: contiene il kext `VoltageShift` e la CLI `voltageshift`, software di terzi (sicreative), redistribuibili solo rispettandone la licenza. Per ricostruire `staging/`:

1. Scarica la release 1.25 di VoltageShift (pacchetto originale di sicreative).
2. Estrai e posiziona i file così:
   ```
   staging/usr/local/bin/voltageshift
   staging/Library/Extensions/VoltageShift.kext/
   ```
3. Poi `make` (copia staging in build/) e `sudo bash build/install.sh`.

Senza `staging/` la build/install va ancora avanti ma il daemon non potrà applicare turbo/PL (voltageshift mancante); l'app mostrerà "voltageshift: ✗ mancante".

## Build

```
cd ~/TurboPower && make
```
Produce `build/TurboPower.app` e `build/turbopower-daemon` (copia anche staging + install.sh in `build/`).

## Installazione (one-time, richiede sudo)

1. **SIP — prerequisito indispensabile.** Avvia in Recovery (Cmd+R), Terminale:
   ```
   csrutil enable --without kext
   ```
   riavvia. Senza questo il kext non si carica.
2. Installa helper + voltageshift + kext:
   ```
   sudo bash ~/TurboPower/build/install.sh
   ```
   (una password; lancia il daemon via launchd).
3. Se macOS chiede di approvare il kext: Impostazioni di Sistema → Privacy e sicurezza → consenti → riavvia.
4. Avvia l'app: `open ~/TurboPower/build/TurboPower.app`

## Uso

- Icona ⚡ nella barra dei menu.
- Toggle **Turbo Boost** on/off.
- Stepper **PL1 / PL2** (5–140 W) + **Applica PL**.
- **Profili Low / Medium / High** (turbo + PL in un colpo): Low=turbo off PL1=20/PL2=25, Medium=turbo on PL1=45/PL2=80, High=turbo on PL1=100/PL2=125. Il profilo attivo ha il ✓ verde.
- **Revert default** → turbo on, PL1=45, PL2=80.
- Lo stato viene riapplicato automaticamente a ogni riavvio dal daemon.
- L'app parte in automatico al login (LaunchAgent `local.turbopower.app`). Per disabilitare: `bash ~/TurboPower/build/setup-autostart.sh --off`; per riabilitare: `bash ~/TurboPower/build/setup-autostart.sh`.

## Diagnosi

- Socket: `ls -l /var/run/turbopower.sock`
- Daemon: `sudo launchctl print system/local.turbopower`
- Log: `tail -f /var/log/turbopower-daemon.log`
- Manuale: `/usr/local/bin/voltageshift info`

## Compatibilità e kext

VoltageShift è un kext legacy non firmato (release 2020/2021); su macOS recenti potrebbe non caricarsi anche con l'eccezione kext di SIP attiva.

**Testato e funzionante** su:
- **MacBook Pro 16" 2019** (`MacBookPro16,1`, Intel Core i9-9980HK, 2,4 GHz)
- **macOS 26.5.1** (Darwin 25.5.0, build 25F80) — l'ultima macOS installabile su questo modello
- Il kext `com.sicreative.VoltageShift` **carica correttamente** con l'eccezione kext di SIP (`csrutil enable --without kext`); turbo, power limit e switch GPU sono operativi.

Su altre macchine o versioni di macOS il kext legacy **non è garantito**: dipende da VoltageShift/OS, non dall'app. Se il kext non si carica, l'app mostra "kext: ✗ non caricato" e i controlli falliscono con un messaggio chiaro.

## Disinstallazione

```
bash ~/TurboPower/build/setup-autostart.sh --off
sudo launchctl bootout system /Library/LaunchDaemons/local.turbopower.plist
sudo rm /Library/LaunchDaemons/local.turbopower.plist /usr/local/sbin/turbopower-daemon
sudo rm -rf /usr/local/etc/turbopower /var/run/turbopower.sock
sudo rm /usr/local/bin/voltageshift
sudo rm -rf /Library/Extensions/VoltageShift.kext
```
Per riattivare SIP pieno: Recovery → `csrutil enable` → riavvia.

## Licenza

Codice di TurboPower rilasciato sotto licenza **MIT** (vedi `LICENSE`).
La licenza MIT si applica ai sorgenti di TurboPower in questo repository; **non** si applica ai binari di terzi in `staging/` (VoltageShift kext + CLI), software separato con propria licenza e non incluso nel repo (vedi "Ottenere VoltageShift").