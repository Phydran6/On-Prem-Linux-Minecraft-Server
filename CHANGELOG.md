# Changelog

Alle wichtigen Änderungen an diesem Projekt werden in dieser Datei dokumentiert.

Das Format basiert auf [Keep a Changelog](https://keepachangelog.com/de/1.0.0/),
und dieses Projekt folgt [Semantic Versioning](https://semver.org/lang/de/).

## [2.0.0] - 2026-12-21

Komplett neu geschrieben. Das Projekt heißt jetzt **On-Prem Minecraft Server** und läuft auf Debian und Ubuntu.

### Hinzugefügt
- Installation per Einzeiler: `curl -fsSL …/install.sh | sudo bash`
- Assistent mit Dialogfenstern im Terminal (whiptail), mit automatischem Textmodus als Fallback
- Schnellstart mit drei Modi (Klein, Standard, Groß) und dem Modus „Benutzerdefiniert“ für eigene Werte
- Versionsliste live von Mojang (Releases, Snapshots, manuelle Eingabe) statt fest eingetragener URLs
- Automatische Installation der passenden Java-Version (OpenJDK aus der Distribution oder Eclipse Temurin)
- SHA1-Prüfung der Server-JAR
- Verwaltungsbefehl `mcserver` mit Menü sowie `status`, `console`, `cmd`, `logs`, `update`, `backup`, `restore`, `ram`, `edit` und `uninstall`
- Updates und Versionswechsel mit automatischem Backup und Warnung bei Downgrades
- Konsistente Backups über einen systemd-Timer (`save-off` / `save-all flush`) und Wiederherstellung
- Neue Optionen: Hardcore, Whitelist, Admin/OP, Sichtweite, Simulationsdistanz, Port, Seed, Verzeichnis
- Installation ohne Rückfragen über `--preset … --yes --accept-eula`, außerdem `--dry-run`
- Unterstützung für UFW und firewalld
- Übernahme bestehender Installationen der Version 1.x

### Geändert
- Die Konsole läuft über einen systemd-Socket (`/run/minecraft.stdin`) statt über `screen`
- Backups laufen über einen systemd-Timer statt über cron
- `apt upgrade` ist jetzt optional
- Die EULA muss ausdrücklich akzeptiert werden

### Entfernt
- `minecraft-server-install.sh`, ersetzt durch `install.sh`

## [1.0.0] - 2024-09-28

### Hinzugefügt
- Vollautomatisches Installations-Script für Minecraft Server
- Interaktive Konfiguration für alle wichtigen Server-Einstellungen
- Dynamische Versionserkennung basierend auf Client-Version
- Unterstützung für Minecraft 1.21.x Versionen (1.21, 1.21.1, 1.21.2, 1.21.3, 1.21.4, 1.21.5, 1.21.6, 1.21.7, 1.21.8)
- Systemd Service für automatischen Start beim Booten
- UFW Firewall-Konfiguration
- Optionales automatisches Backup-System (alle 6 Stunden)
- Farbige Terminal-Ausgabe mit Statusmeldungen
- Versions-Verifizierung nach Installation
- Umfassende README-Dokumentation

### Sicherheit
- Dedicated Minecraft-User für Server-Prozess
- Systemd Service mit Sicherheits-Flags (ProtectHome, ProtectSystem, NoNewPrivileges)
- Screen-Session für sichere Konsolen-Verwaltung

## [Unreleased]

### Geplant
- Unterstützung für Paper/Fabric
- Plugin-/Mod-Installation
- Web-Interface für Verwaltung
