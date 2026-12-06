# Installer l’access point local sur un Minus (Raspberry Pi)

Add-on par-dessus un **client Vigibot classique**.  
Tu gardes Vigibot.com ; tu gagnes un hotspot + portail web (vidéo + pilotage hors ligne).

## Prérequis

- Raspberry Pi déjà installée en robot Vigibot (`/usr/local/vigiclient`, service `vigiclient`)
- Accès SSH root (ou `sudo`)
- Idéalement **2 Wi‑Fi** :
  - `wlan0` → SoftAP
  - `wlan1` (dongle USB) → Wi‑Fi / internet RobotMaker
- Une seule radio (`wlan0` seul) fonctionne aussi, mais sans internet pendant que l’AP est actif

## Fichiers à copier sur la Pi

Depuis ton PC (exemple avec `pscp` / `scp`), envoie dans `/tmp` :

| Source (repo) | Destination sur la Pi |
|---|---|
| `local-ap/` (tout le dossier) | `/tmp/local-ap/` |
| `local-ap/pi-pigpio-yield.js` | `/tmp/pi-pigpio-yield.js` |
| `systemd/vigi-ap.service` | `/tmp/vigi-ap.service` |
| `systemd/vigi-portal-pi.service` | `/tmp/vigi-portal-pi.service` |
| `local-ap/install-pi-ap.sh` | `/tmp/install-pi-ap.sh` |

Exemple :

```bash
# sur le PC
scp -r local-ap pi@IP_DU_ROBOT:/tmp/local-ap
scp local-ap/pi-pigpio-yield.js pi@IP_DU_ROBOT:/tmp/pi-pigpio-yield.js
scp local-ap/install-pi-ap.sh pi@IP_DU_ROBOT:/tmp/install-pi-ap.sh
scp systemd/vigi-ap.service systemd/vigi-portal-pi.service pi@IP_DU_ROBOT:/tmp/
```

## Installation

Sur la Pi :

```bash
sudo bash /tmp/install-pi-ap.sh /tmp/local-ap
```

Le script :

1. installe `hostapd`, `dnsmasq`, `ffmpeg`, `python3`
2. copie le portail dans `/usr/local/vigiclient/local-ap/`
3. crée `ap.env` (SSID / mot de passe) si besoin
4. branche le yield pigpio pour que le portail puisse piloter sans casser Vigibot
5. active `vigi-ap` + `vigi-portal`
6. redémarre `vigiclient`

## Connexion

Par défaut (modifiable dans `/usr/local/vigiclient/local-ap/ap.env`) :

- **SSID** : `Robot-X5`
- **Mot de passe** : `robotx5ap`
- **Portail** : [http://10.42.0.1/](http://10.42.0.1/)

Pages utiles :

- `/` — statut / Wi‑Fi
- `/control` — pilotage + vidéo AP

## Vérifier

```bash
systemctl is-active vigi-ap vigi-portal vigiclient
ip -br a
iw dev
curl -s http://127.0.0.1/api/status
```

## Ce que ça modifie (important)

- **Ajoute** des services : ne remplace pas le client Vigibot
- **Patch léger** de `clientrobotpi.js` : `pigpio` → `pi-pigpio-yield` (partage moteurs/servos avec le portail)
- **Réserve `wlan0`** à l’AP (`denyinterfaces wlan0` dans `dhcpcd.conf` si présent)

Vigibot.com continue de fonctionner via `wlan1` (ou la liaison internet dispo).

## Personnaliser l’AP

Édite puis redémarre :

```bash
sudo nano /usr/local/vigiclient/local-ap/ap.env
sudo systemctl restart vigi-ap vigi-portal
```

Variables courantes : `AP_SSID`, `AP_PASS`, `AP_ADDR`, `AP_IFACE`, `AP_WAN_IFACE`.

## Désinstaller (retour Minus stock)

```bash
sudo systemctl disable --now vigi-ap vigi-portal
# optionnel : remettre require("pigpio").Gpio dans clientrobotpi.js
sudo systemctl restart vigiclient
```

## Dépannage rapide

| Symptôme | Piste |
|---|---|
| Pas de SSID | `journalctl -u vigi-ap -e` ; dongle / driver SoftAP |
| Portail sans vidéo | `pgrep -af vigi-pi-cam` ; `ss -ltn \| grep 8043` |
| AP OK mais plus d’internet | brancher un 2ᵉ Wi‑Fi en `wlan1` (`AP_WAN_IFACE=wlan1`) |
| Conflit moteurs AP / cloud | lock `/run/vigi-local-drive` ; yield pigpio bien installé |
