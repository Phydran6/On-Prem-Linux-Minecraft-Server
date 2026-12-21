# 🎮 On-Prem Minecraft Server

Ein Befehl richtet einen fertigen Minecraft-Server auf **Debian** oder **Ubuntu** ein. Danach verwaltest du ihn mit `mcserver`: über ein Menü im Terminal oder über einzelne Befehle.

![Bash](https://img.shields.io/badge/Bash-5-green?logo=gnu-bash)
![Debian](https://img.shields.io/badge/Debian-12%20%7C%2013-red?logo=debian)
![Ubuntu](https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04-orange?logo=ubuntu)
![License](https://img.shields.io/badge/License-MIT-blue)

## 🚀 Installation per Einzeiler

```bash
curl -fsSL https://raw.githubusercontent.com/Phydran6/On-Prem-Minecraft-Server-Debain/main/install.sh | sudo bash
```

Der Befehl startet einen Assistenten mit Dialogfenstern (whiptail). Du wählst einen **Schnellstart-Modus** oder **Benutzerdefiniert**, bestätigst die Minecraft-EULA, und der Server läuft.

<details>
<summary>Andere Varianten</summary>

```bash
# mit wget
wget -qO- https://raw.githubusercontent.com/Phydran6/On-Prem-Minecraft-Server-Debain/main/install.sh | sudo bash

# erst herunterladen, dann ansehen und ausführen
curl -fsSLO https://raw.githubusercontent.com/Phydran6/On-Prem-Minecraft-Server-Debain/main/install.sh
sudo bash install.sh

# ganz ohne Rückfragen (z. B. für Automatisierung)
curl -fsSL https://raw.githubusercontent.com/Phydran6/On-Prem-Minecraft-Server-Debain/main/install.sh \
  | sudo bash -s -- --preset standard --yes --accept-eula
```
</details>

## ✨ Features

- **Einzeiler-Installation:** Ein Befehl auf einem frischen Debian- oder Ubuntu-System genügt.
- **Assistent mit Dialogfenstern im Terminal:** Bedienung mit Pfeiltasten und Enter. Ohne whiptail fällt das Skript automatisch auf einen Textmodus zurück.
- **Schnellstart mit drei Modi:** Klein, Standard und Groß. Du stellst nichts ein, die neueste Minecraft-Version wird automatisch gewählt.
- **Benutzerdefiniert:** Du legst alle Werte selbst fest: RAM, Spieler, Spielmodus, Hardcore, Whitelist, Admin, Port, Seed, Backups und mehr.
- **Versionsliste live von Mojang:** Alle Releases und Snapshots werden direkt online abgefragt und aufgelistet. Es gibt keine fest eingetragenen URLs mehr.
- **Passendes Java automatisch:** Das Skript installiert die Java-Version, die die gewählte Minecraft-Version braucht (8, 17, 21, 25 …). Es nutzt OpenJDK aus der Distribution und sonst Eclipse Temurin.
- **SHA1-Prüfung:** Jede heruntergeladene Server-JAR wird gegen die Prüfsumme von Mojang geprüft.
- **systemd-Dienst:** Der Server startet beim Booten, fährt sauber herunter und ist gehärtet. Die Konsole läuft über systemd, `screen` wird nicht mehr gebraucht.
- **Backups:** Ein systemd-Timer sichert die Welt konsistent (`save-off` / `save-all`) und löscht alte Backups automatisch. Wiederherstellen geht mit einem Befehl.
- **Updates:** Du wechselst die Minecraft-Version über das Menü. Vorher wird automatisch ein Backup erstellt, und vor Downgrades kommt eine Warnung.
- **Firewall:** UFW oder firewalld werden erkannt und der Port wird freigegeben.

## 📋 Voraussetzungen

| | |
|---|---|
| **System** | Debian 12 / 13 oder Ubuntu 22.04 / 24.04 (auch Derivate wie Raspberry Pi OS oder Mint) |
| **Rechte** | root bzw. `sudo` |
| **RAM** | mindestens 2 GB, empfohlen 4 GB+ |
| **Speicher** | ca. 5 GB frei |
| **Netz** | Internetzugang (Mojang, Paketquellen) |

## ⚡ Schnellstart-Modi

| Modus | RAM | Spieler | Sichtweite | Backups |
|---|---|---|---|---|
| **Klein** | 2 GB | 5 | 8 Chunks | alle 12 h, 5 Tage |
| **Standard** | 4 GB | 10 | 10 Chunks | alle 6 h, 7 Tage |
| **Groß** | 8 GB | 30 | 12 Chunks | alle 4 h, 10 Tage |
| **Benutzerdefiniert** | frei | frei | frei | frei |

Alle Modi nutzen Survival, Schwierigkeit Normal und Online-Mode. Das Skript empfiehlt den Modus, der zum RAM des Systems passt. Ist zu wenig RAM vorhanden, wird der Wert automatisch reduziert. In der Zusammenfassung kannst du vor der Installation noch die **Version ändern** oder **alle Einstellungen anpassen**.

## 🎯 Minecraft-Version wählen

Der Assistent fragt die Versionsliste live bei Mojang ab und zeigt sie an:

```
» Snapshots & Pre-Releases anzeigen
» Version manuell eingeben
26.4.1           Release   2026-12-17  ★ neueste
26.4             Release   2026-12-08
26.3             Release   2026-09-15
…
1.21.11          Release   2025-12-09
…
```

Server und Client müssen **exakt dieselbe Version** haben. Welche Version dein Client hat, siehst du im Minecraft-Launcher.

Die Liste bekommst du auch ohne Installation:

```bash
mcserver versions             # die neuesten 25 Releases
mcserver versions --full      # alle Releases
mcserver versions --snapshots # Snapshots
```

## 🛠️ Verwaltung mit `mcserver`

```bash
sudo mcserver                  # Verwaltungsmenü (Dialogfenster)
```

| Befehl | Funktion |
|---|---|
| `sudo mcserver status` | Status, Version, Spieler online, Backups |
| `sudo mcserver start` / `stop` / `restart` | Server steuern |
| `sudo mcserver console` | Live-Konsole, Befehle direkt eingeben (`exit` zum Verlassen) |
| `sudo mcserver cmd "op Steve"` | einzelnen Konsolenbefehl senden |
| `sudo mcserver logs` | Live-Log |
| `sudo mcserver versions` | verfügbare Versionen (live von Mojang) |
| `sudo mcserver update [VERSION]` | Version wechseln, mit Auswahlmenü und automatischem Backup |
| `sudo mcserver backup` / `backups` | Backup erstellen / auflisten |
| `sudo mcserver restore [DATEI]` | Backup wiederherstellen (die alte Welt wird nur umbenannt) |
| `sudo mcserver ram 6` | Arbeitsspeicher ändern |
| `sudo mcserver edit` | `server.properties` bearbeiten |
| `sudo mcserver uninstall` | entfernen (wahlweise mit oder ohne Daten) |
| `mcserver help` | alle Befehle und Optionen |

Den Einzeiler kannst du auch auf einem System mit bestehender Installation erneut ausführen. Dann kannst du **Version wechseln**, **neu konfigurieren** (die Welt bleibt erhalten) oder das **Menü öffnen**. Der Befehl `mcserver` wird dabei auf den neuesten Stand gebracht.

## 🤖 Automatische Installation (ohne Rückfragen)

```bash
curl -fsSL https://raw.githubusercontent.com/Phydran6/On-Prem-Minecraft-Server-Debain/main/install.sh | sudo bash -s -- \
  --preset standard --version latest --admin DeinName --yes --accept-eula
```

| Option | Bedeutung |
|---|---|
| `--preset klein\|standard\|gross` | Schnellstart-Modus |
| `--version VER` | z. B. `1.21.4`, `latest`, `snapshot` |
| `--ram GB`, `--players N`, `--port N` | Werte überschreiben |
| `--motd TEXT`, `--gamemode`, `--difficulty` | Spieleinstellungen |
| `--admin NAME` | Spieler bekommt OP-Rechte |
| `--whitelist`, `--offline-mode`, `--no-backup` | Schalter |
| `--dir PFAD` | Installationsverzeichnis (Standard `/opt/minecraft`) |
| `--upgrade` | vorher `apt upgrade` |
| `--yes --accept-eula` | ohne Rückfragen, EULA akzeptiert |
| `--dry-run` | nur Assistent durchlaufen, nichts installieren |
| `--text` | Textmodus statt Dialogfenster |

## 🗂️ Dateien

```
/usr/local/bin/mcserver          Verwaltungsbefehl (dieses Skript)
/etc/mcserver.conf               Konfiguration (RAM, Version, Java, Backups)
/etc/systemd/system/
├── minecraft.service            Server-Dienst
├── minecraft.socket             Konsole (/run/minecraft.stdin)
├── minecraft-backup.service     Backup-Job
└── minecraft-backup.timer       Backup-Zeitplan
/opt/minecraft/
├── server.jar                   Minecraft-Server
├── server.properties            Server-Einstellungen
├── world/                       Welt
└── backups/                     Backups (world-JJJJ-MM-TT_hh-mm-ss.tar.gz)
/var/log/mcserver.log            Installations- und Backup-Log
```

## 🌐 Netzwerk

- **Lokal:** Im Client unter Multiplayer → Server hinzufügen die IP des Servers eintragen. Bei einem anderen Port als 25565 gibst du `IP:PORT` ein.
- **Internet:** Im Router den Port **25565/TCP** an den Server weiterleiten. Für eine feste Adresse eignet sich ein DynDNS-Dienst wie DuckDNS.
- Normale HTTP-Reverse-Proxies wie Nginx funktionieren mit dem Minecraft-Protokoll nicht. Verwende direkte Portweiterleitung.

## 🔧 Fehlersuche

```bash
sudo mcserver status
sudo mcserver logs
sudo journalctl -u minecraft -n 100
cat /var/log/mcserver.log
```

- **„Outdated client/server“:** Die Versionen von Client und Server unterscheiden sich. Wechsle mit `sudo mcserver update` auf die Version deines Clients.
- **Server stürzt wegen Speicher ab:** Gib dem Server mehr RAM, z. B. mit `sudo mcserver ram 6`.
- **Verbindung schlägt fehl:** Prüfe Firewall und Portweiterleitung, z. B. mit `nc -zv SERVER-IP 25565`.

## 🔄 Upgrade von Version 1.x

Das alte `minecraft-server-install.sh` (mit `screen` und cron) wird erkannt. Führe einfach den Einzeiler aus und wähle **Neu konfigurieren**. Die Welt bleibt erhalten, und der alte Dienst und der cron-Job werden ersetzt.

## 📝 Lizenz

MIT, siehe [LICENSE](LICENSE).

## ⚠️ Hinweis

Dieses Projekt ist nicht mit Mojang oder Microsoft verbunden. Minecraft ist eine Marke von Mojang Studios. Für den Betrieb des Servers musst du der [Minecraft-EULA](https://aka.ms/MinecraftEULA) zustimmen.
