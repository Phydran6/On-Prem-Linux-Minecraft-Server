#!/usr/bin/env bash
# MCSERVER_SCRIPT_MARKER
# ==============================================================================
#  On-Prem Minecraft Server – Installer & Verwaltung für Debian und Ubuntu
#
#  Installation (Einzeiler):
#    curl -fsSL https://raw.githubusercontent.com/Phydran6/On-Prem-Minecraft-Server-Debain/main/install.sh | sudo bash
#
#  Nach der Installation steht der Befehl `mcserver` zur Verfügung:
#    sudo mcserver            → Verwaltungsmenü
#    sudo mcserver help       → alle Befehle
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
#  Konstanten
# ------------------------------------------------------------------------------
readonly APP_NAME="On-Prem Minecraft Server"
readonly APP_VERSION="2.0.0"
readonly REPO="Phydran6/On-Prem-Minecraft-Server-Debain"
readonly SELF_URL="${MCSERVER_SELF_URL:-https://raw.githubusercontent.com/${REPO}/main/install.sh}"
readonly MANIFEST_URL="${MCSERVER_MANIFEST_URL:-https://piston-meta.mojang.com/mc/game/version_manifest_v2.json}"
readonly ADOPTIUM_URL="https://packages.adoptium.net/artifactory"
readonly EULA_URL="https://aka.ms/MinecraftEULA"

readonly CONF_FILE="/etc/mcserver.conf"
readonly BIN_PATH="/usr/local/bin/mcserver"
readonly SERVICE="minecraft"
readonly FIFO="/run/minecraft.stdin"
readonly UNIT_DIR="/etc/systemd/system"
readonly LOG_FILE="/var/log/mcserver.log"

# Werte aus der Konfiguration (Standardwerte, werden durch load_config ersetzt)
MC_USER="minecraft"
MC_DIR="/opt/minecraft"
MC_PORT="25565"
MC_RAM="4"
MC_VERSION=""
MC_JAVA=""
MC_JAVA_MAJOR=""
BACKUP_ENABLED="true"
BACKUP_INTERVAL="6"
BACKUP_KEEP="7"
BACKUP_DIR="/opt/minecraft/backups"
JVM_EXTRA="-XX:+UseG1GC -XX:+ParallelRefProcEnabled -XX:MaxGCPauseMillis=200 -XX:+DisableExplicitGC -XX:+AlwaysPreTouch -XX:+PerfDisableSharedMem -Dlog4j2.formatMsgNoLookups=true"
INSTALLED_AT=""

# Laufzeit-Status
UI_MODE="auto"          # auto | gui | text
UI_RESULT=""
OPT_YES="false"
OPT_EULA="false"
OPT_DRY_RUN="false"
OPT_FORCE="false"
APT_UPDATED="false"
WORK_DIR=""
MANIFEST_FILE=""
# Metadaten der gewählten Version (resolve_version)
V_ID="" V_TYPE="" V_DATE="" V_SERVER_URL="" V_SERVER_SHA1="" V_SERVER_SIZE="" V_JAVA=""

# Wizard-Einstellungen
S_PRESET="" S_RAM="" S_PLAYERS="" S_MOTD="" S_GAMEMODE="" S_DIFFICULTY="" S_HARDCORE=""
S_PVP="" S_ONLINE="" S_WHITELIST="" S_VIEW="" S_SIM="" S_PORT="" S_SEED="" S_ADMIN=""
S_BACKUP="" S_BACKUP_INTERVAL="" S_BACKUP_KEEP="" S_VERSION="" S_DIR="" S_UPGRADE=""
S_RAM_NOTE=""

# ------------------------------------------------------------------------------
#  Ausgabe
# ------------------------------------------------------------------------------
colors_on() {
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[0;31m'; C_GREEN=$'\033[0;32m'; C_YELLOW=$'\033[1;33m'
    C_BLUE=$'\033[0;34m'; C_CYAN=$'\033[0;36m'
}
colors_off() {
    C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_CYAN=""
}
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then colors_on; else colors_off; fi

info()    { printf '%s\n' "${C_CYAN}▶${C_RESET} $*"; }
ok()      { printf '%s\n' "${C_GREEN}✓${C_RESET} $*"; }
warn()    { printf '%s\n' "${C_YELLOW}⚠${C_RESET} $*" >&2; }
err()     { printf '%s\n' "${C_RED}✗${C_RESET} $*" >&2; }
die()     { err "$*"; exit 1; }
headline() {
    printf '\n%s\n' "${C_BLUE}${C_BOLD}══════════════════════════════════════════════════════════════${C_RESET}"
    printf '%s\n'   "${C_BLUE}${C_BOLD}  $*${C_RESET}"
    printf '%s\n'   "${C_BLUE}${C_BOLD}══════════════════════════════════════════════════════════════${C_RESET}"
}
readonly SPIN=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >>"$LOG_FILE" 2>/dev/null || true; }

on_error() {
    local rc=$? line=$1
    err "Unerwarteter Fehler (Zeile ${line}, Code ${rc})."
    [[ -s "$LOG_FILE" && -r "$LOG_FILE" ]] && err "Details: ${LOG_FILE}"
    exit "$rc"
}
trap 'on_error $LINENO' ERR

cleanup() { [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]] && rm -rf "$WORK_DIR"; return 0; }
trap cleanup EXIT

work_dir() {
    if [[ -z "$WORK_DIR" ]]; then WORK_DIR=$(mktemp -d /tmp/mcserver.XXXXXX); fi
    printf '%s' "$WORK_DIR"
}

# Führt einen Befehl mit Spinner aus, Ausgaben landen im Log.
run_step() {
    local msg=$1; shift
    log "STEP: ${msg} :: $*"
    if [[ -t 1 ]]; then
        "$@" >>"$LOG_FILE" 2>&1 &
        local pid=$! i=0
        while kill -0 "$pid" 2>/dev/null; do
            printf '\r  %s %s' "${C_CYAN}${SPIN[i % ${#SPIN[@]}]}${C_RESET}" "$msg"
            i=$(( i + 1 ))
            sleep 0.1
        done
        if wait "$pid"; then
            printf '\r\033[K%s\n' "${C_GREEN}✓${C_RESET} ${msg}"
            return 0
        fi
        printf '\r\033[K%s\n' "${C_RED}✗${C_RESET} ${msg}"
    else
        if "$@" >>"$LOG_FILE" 2>&1; then ok "$msg"; return 0; fi
        err "$msg"
    fi
    err "Fehlgeschlagen. Letzte Zeilen aus ${LOG_FILE}:"
    tail -n 15 "$LOG_FILE" >&2 || true
    exit 1
}

# ------------------------------------------------------------------------------
#  UI-Schicht: whiptail (GUI-ähnlich) mit Text-Fallback
# ------------------------------------------------------------------------------
ui_init() {
    if [[ "$UI_MODE" == "auto" ]]; then
        if command -v whiptail >/dev/null 2>&1 && [[ -t 0 && -t 1 ]] && [[ "${TERM:-dumb}" != "dumb" ]]; then
            UI_MODE="gui"
        else
            UI_MODE="text"
        fi
    fi
    # whiptail benötigt eine UTF-8-Locale für Umlaute und Rahmen
    if [[ "$UI_MODE" == "gui" ]]; then
        case "$(locale charmap 2>/dev/null || true)" in
            UTF-8|utf8) ;;
            *) if locale -a 2>/dev/null | grep -ciE '^c\.utf-?8$' >/dev/null; then export LC_ALL=C.UTF-8; fi ;;
        esac
    fi
}

ui_dims() {
    local lines cols
    lines=$(tput lines 2>/dev/null || echo 24); cols=$(tput cols 2>/dev/null || echo 80)
    [[ "$lines" =~ ^[0-9]+$ ]] || lines=24
    [[ "$cols"  =~ ^[0-9]+$ ]] || cols=80
    UI_H=$(( lines - 2 )); (( UI_H > 30 )) && UI_H=30; (( UI_H < 12 )) && UI_H=12
    UI_W=$(( cols - 4 ));  (( UI_W > 78 )) && UI_W=78; (( UI_W < 50 )) && UI_W=50
    return 0
}

# Grobe Abschätzung der Zeilen, die ein Text im Dialog belegt
ui_text_lines() {
    local text=$1 width=$(( UI_W - 4 )) n=0 line
    while IFS= read -r line; do
        n=$(( n + 1 + ${#line} / width ))
    done <<<"$(printf '%b' "$text")"
    printf '%d' "$n"
}

ui_backtitle() { printf '%s v%s' "$APP_NAME" "$APP_VERSION"; }

# ui_menu TITEL TEXT DEFAULT TAG1 BESCHREIBUNG1 [TAG2 BESCHREIBUNG2 ...]
ui_menu() {
    local title=$1 text=$2 def=$3; shift 3
    UI_RESULT=""
    if [[ "$UI_MODE" == "gui" ]]; then
        ui_dims
        local items=$(( $# / 2 )) tl h lh
        tl=$(ui_text_lines "$text")
        h=$(( tl + items + 8 )); (( h > UI_H )) && h=$UI_H
        lh=$(( h - tl - 7 )); (( lh < 3 )) && lh=3; (( lh > items )) && lh=$items
        local args=(--backtitle "$(ui_backtitle)" --title " $title " --notags --ok-button "Auswählen" --cancel-button "Zurück")
        [[ -n "$def" ]] && args+=(--default-item "$def")
        UI_RESULT=$(whiptail "${args[@]}" --menu "$(printf '%b' "$text")" "$h" "$UI_W" "$lh" "$@" 3>&1 1>&2 2>&3) || return 1
        return 0
    fi
    local tags=() i=1 defnum="" answer
    printf '\n%s\n' "${C_BLUE}${C_BOLD}── ${title} ──${C_RESET}"
    [[ -n "$text" ]] && printf '%b\n\n' "$text"
    while (( $# >= 2 )); do
        tags+=("$1")
        printf '  %s%3d)%s %s\n' "$C_BOLD" "$i" "$C_RESET" "$2"
        [[ "$1" == "$def" ]] && defnum=$i
        shift 2; i=$(( i + 1 ))
    done
    printf '  %s  0)%s Zurück / Abbrechen\n' "$C_DIM" "$C_RESET"
    while true; do
        read -r -p "Auswahl${defnum:+ [${defnum}]}: " answer || die "Eingabe beendet."
        answer=${answer:-$defnum}
        if [[ "$answer" == "0" || "$answer" == "q" ]]; then return 1; fi
        if [[ "$answer" =~ ^[0-9]+$ ]] && (( answer >= 1 && answer <= ${#tags[@]} )); then
            UI_RESULT=${tags[answer-1]}; return 0
        fi
        local t
        for t in "${tags[@]}"; do
            if [[ "$t" == "$answer" ]]; then UI_RESULT=$t; return 0; fi
        done
        err "Ungültige Auswahl."
    done
}

# ui_input TITEL TEXT DEFAULT
ui_input() {
    local title=$1 text=$2 def=$3
    UI_RESULT=""
    if [[ "$UI_MODE" == "gui" ]]; then
        ui_dims
        local tl h; tl=$(ui_text_lines "$text"); h=$(( tl + 7 ))
        UI_RESULT=$(whiptail --backtitle "$(ui_backtitle)" --title " $title " --ok-button "Weiter" --cancel-button "Zurück" \
            --inputbox "$(printf '%b' "$text")" "$h" "$UI_W" "$def" 3>&1 1>&2 2>&3) || return 1
        return 0
    fi
    printf '\n%s\n' "${C_BLUE}${C_BOLD}── ${title} ──${C_RESET}"
    printf '%b\n' "$text"
    read -r -p "> ${def:+[${def}] }" UI_RESULT || die "Eingabe beendet."
    UI_RESULT=${UI_RESULT:-$def}
    return 0
}

# ui_yesno TITEL TEXT [DEFAULT=y|n]  → 0 = Ja, 1 = Nein
ui_yesno() {
    local title=$1 text=$2 def=${3:-y}
    if [[ "$UI_MODE" == "gui" ]]; then
        ui_dims
        local tl h args=(); tl=$(ui_text_lines "$text"); h=$(( tl + 7 ))
        [[ "$def" == "n" ]] && args+=(--defaultno)
        whiptail --backtitle "$(ui_backtitle)" --title " $title " --yes-button "Ja" --no-button "Nein" "${args[@]}" \
            --yesno "$(printf '%b' "$text")" "$h" "$UI_W" 3>&1 1>&2 2>&3
        return $?
    fi
    local answer hint="[J/n]"; [[ "$def" == "n" ]] && hint="[j/N]"
    printf '\n%s\n' "${C_BLUE}${C_BOLD}── ${title} ──${C_RESET}"
    printf '%b\n' "$text"
    read -r -p "${hint}: " answer || die "Eingabe beendet."
    answer=${answer:-$def}
    [[ "$answer" =~ ^[JjYy] ]]
}

# ui_msg TITEL TEXT
ui_msg() {
    local title=$1 text=$2
    if [[ "$UI_MODE" == "gui" ]]; then
        ui_dims
        local tl h args=(); tl=$(ui_text_lines "$text"); h=$(( tl + 7 ))
        if (( h > UI_H )); then h=$UI_H; args+=(--scrolltext); fi
        whiptail --backtitle "$(ui_backtitle)" --title " $title " --ok-button "OK" "${args[@]}" \
            --msgbox "$(printf '%b' "$text")" "$h" "$UI_W" 3>&1 1>&2 2>&3 || true
        return 0
    fi
    printf '\n%s\n' "${C_BLUE}${C_BOLD}── ${title} ──${C_RESET}"
    printf '%b\n' "$text"
    if [[ -t 0 ]]; then read -r -p "Weiter mit [Enter] " _ || true; fi
}

# Zahl abfragen, bis sie im Bereich liegt
ui_number() {
    local title=$1 text=$2 def=$3 min=$4 max=$5
    while true; do
        ui_input "$title" "$text\n\n(Erlaubt: ${min} – ${max})" "$def" || return 1
        if [[ "$UI_RESULT" =~ ^[0-9]+$ ]] && (( UI_RESULT >= min && UI_RESULT <= max )); then return 0; fi
        ui_msg "Ungültige Eingabe" "Bitte eine Zahl zwischen ${min} und ${max} eingeben."
    done
}

# ------------------------------------------------------------------------------
#  System
# ------------------------------------------------------------------------------
is_root() { [[ $EUID -eq 0 ]]; }

script_path() {
    local src=${BASH_SOURCE[0]:-}
    if [[ -n "$src" && -f "$src" ]] && grep -q 'MCSERVER_SCRIPT_MARKER' "$src" 2>/dev/null; then
        printf '%s' "$(readlink -f "$src")"
    fi
}

need_root() {
    is_root && return 0
    local self; self=$(script_path)
    if [[ -n "$self" ]] && command -v sudo >/dev/null 2>&1; then
        local pre=()
        [[ "$UI_MODE" == "text" ]] && pre+=(--text)
        [[ "$OPT_FORCE" == "true" ]] && pre+=(--force)
        exec sudo bash "$self" "${pre[@]+"${pre[@]}"}" "$@"
    fi
    die "Bitte mit Root-Rechten ausführen, z. B.:  curl -fsSL ${SELF_URL} | sudo bash"
}

OS_ID="" OS_NAME="" OS_CODENAME=""
check_system() {
    [[ -r /etc/os-release ]] || die "/etc/os-release nicht gefunden – unbekanntes System."
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID=${ID:-unknown}
    OS_NAME=${PRETTY_NAME:-$OS_ID}
    OS_CODENAME=${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}
    case "$OS_ID" in
        debian|ubuntu) ;;
        *)
            if [[ " ${ID_LIKE:-} " =~ [[:space:]](debian|ubuntu)[[:space:]] ]]; then
                warn "${OS_NAME} ist ein Debian/Ubuntu-Derivat – sollte funktionieren, ist aber nicht offiziell getestet."
            elif [[ "$OPT_FORCE" == "true" ]]; then
                warn "${OS_NAME} wird nicht unterstützt – fahre wegen --force trotzdem fort."
            else
                die "${OS_NAME} wird nicht unterstützt (nur Debian & Ubuntu). Mit --force trotzdem versuchen."
            fi
            ;;
    esac
    command -v apt-get >/dev/null 2>&1 || die "apt-get nicht gefunden."
    [[ -d /run/systemd/system ]] || die "systemd läuft nicht – wird für den Server-Dienst benötigt."
}

mem_total_mb() { awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo; }
cpu_count()    { nproc 2>/dev/null || echo 1; }
max_ram_gb()   { local m; m=$(( ( $(mem_total_mb) - 1024 ) / 1024 )); (( m >= 1 )) || m=1; printf '%d' "$m"; }

server_ip() {
    local ip=""
    ip=$(hostname -I 2>/dev/null | awk '{print $1}') || true
    if [[ -z "$ip" ]] && command -v ip >/dev/null 2>&1; then
        ip=$(ip -4 -o route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}') || true
    fi
    printf '%s' "${ip:-<Server-IP>}"
}

apt_update() {
    [[ "$APT_UPDATED" == "true" ]] && return 0
    run_step "Paketlisten werden aktualisiert" env DEBIAN_FRONTEND=noninteractive apt-get update -q
    APT_UPDATED="true"
}

apt_install() {
    run_step "Installiere: $*" env DEBIAN_FRONTEND=noninteractive \
        apt-get install -y -q --no-install-recommends -o Dpkg::Options::=--force-confold "$@"
}

apt_has() { apt-cache policy "$1" 2>/dev/null | grep -c 'Candidate: [^(]' >/dev/null; }

# Installiert fehlende Basis-Werkzeuge (curl, jq, whiptail, ...)
ensure_tools() {
    local want=(curl:curl jq:jq tar:tar gzip:gzip sha1sum:coreutils update-ca-certificates:ca-certificates)
    [[ "$UI_MODE" != "text" ]] && want+=(whiptail:whiptail)
    local missing=() pair
    for pair in "${want[@]}"; do
        command -v "${pair%%:*}" >/dev/null 2>&1 || missing+=("${pair#*:}")
    done
    (( ${#missing[@]} == 0 )) && return 0
    is_root || die "Fehlende Werkzeuge (${missing[*]}) – bitte mit sudo ausführen."
    info "Benötigte Werkzeuge werden installiert: ${missing[*]}"
    apt_update
    apt_install "${missing[@]}"
}

# ------------------------------------------------------------------------------
#  Konfiguration
# ------------------------------------------------------------------------------
is_installed() { [[ -f "$CONF_FILE" ]]; }

CONFIG_LOADED="false"
load_config() {
    if [[ -f "$CONF_FILE" ]]; then
        # shellcheck disable=SC1090
        . "$CONF_FILE"
        CONFIG_LOADED="true"
        return 0
    fi
    return 1
}

require_installed() {
    [[ "$CONFIG_LOADED" == "true" ]] && return 0
    load_config || die "Kein Server installiert. Installation starten mit: sudo mcserver install"
}

save_config() {
    local tmp; tmp=$(mktemp)
    {
        echo "# ${APP_NAME} – Konfiguration (wird von 'mcserver' verwaltet)"
        echo "# Nach manuellen Änderungen: sudo mcserver apply"
        local k
        for k in MC_USER MC_DIR MC_PORT MC_RAM MC_VERSION MC_JAVA MC_JAVA_MAJOR \
                 BACKUP_ENABLED BACKUP_INTERVAL BACKUP_KEEP BACKUP_DIR JVM_EXTRA INSTALLED_AT; do
            printf '%s=%q\n' "$k" "${!k}"
        done
    } >"$tmp"
    install -m 0644 "$tmp" "$CONF_FILE"
    rm -f "$tmp"
}

# Escaping für server.properties (Backslash und Nicht-ASCII → \uXXXX)
prop_escape() {
    jq -rn --arg s "$1" '
        def hx: "0123456789abcdef"[.:(.+1)];
        def u4: "\\u" + ([((./4096)|floor)%16, ((./256)|floor)%16, ((./16)|floor)%16, .%16] | map(hx) | add);
        [$s | explode[] |
            if . == 92 then "\\\\"
            elif . < 32 or . > 126 then
                (if . > 65535 then ((. - 65536) as $c | ((55296 + (($c/1024)|floor)) | u4) + ((56320 + ($c%1024)) | u4))
                 else u4 end)
            else [.] | implode end
        ] | add // ""'
}

# set_property DATEI SCHLÜSSEL WERT (Wert wird roh geschrieben)
set_property() {
    local file=$1 key=$2 val=$3 tmp
    tmp=$(mktemp)
    [[ -f "$file" ]] || : >"$file"
    K="$key" V="$val" awk '
        BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0 }
        index($0, k "=") == 1 { print k "=" v; done = 1; next }
        { print }
        END { if (!done) print k "=" v }
    ' "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
}

get_property() {
    local file=$1 key=$2
    [[ -f "$file" ]] || return 0
    K="$key" awk 'BEGIN{k=ENVIRON["K"]} index($0, k "=")==1 { print substr($0, length(k)+2); exit }' "$file"
}

# ------------------------------------------------------------------------------
#  Minecraft-Versionen (Online-Abfrage bei Mojang)
# ------------------------------------------------------------------------------
fetch_manifest() {
    [[ -n "$MANIFEST_FILE" && -s "$MANIFEST_FILE" ]] && return 0
    MANIFEST_FILE="$(work_dir)/version_manifest.json"
    if ! curl -fsSL --retry 3 --connect-timeout 10 -m 60 "$MANIFEST_URL" -o "$MANIFEST_FILE" \
        || ! jq -e '.versions | length > 0' "$MANIFEST_FILE" >/dev/null 2>&1; then
        MANIFEST_FILE=""
        die "Versionsliste konnte nicht von Mojang geladen werden (${MANIFEST_URL}). Internetverbindung prüfen."
    fi
}

latest_release()  { jq -r '.latest.release'  "$MANIFEST_FILE"; }
latest_snapshot() { jq -r '.latest.snapshot' "$MANIFEST_FILE"; }

# list_versions release|snapshot|all [LIMIT] → "id<TAB>typ<TAB>datum"
list_versions() {
    local type=$1 limit=${2:-0}
    jq -r --arg t "$type" --argjson n "$limit" '
        [.versions[] | select($t == "all" or .type == $t)]
        | (if $n > 0 then .[:$n] else . end)[]
        | [.id, .type, (.releaseTime[0:10])] | @tsv' "$MANIFEST_FILE"
}

version_exists() { jq -e --arg id "$1" 'any(.versions[]; .id == $id)' "$MANIFEST_FILE" >/dev/null; }

version_date() { jq -r --arg id "$1" '(.versions[] | select(.id == $id) | .releaseTime) // ""' "$MANIFEST_FILE"; }

# Normalisiert "latest"/"snapshot" auf echte Versions-IDs
normalize_version() {
    case "$1" in
        ""|latest|release|neueste) latest_release ;;
        snapshot)                  latest_snapshot ;;
        *)                         printf '%s' "$1" ;;
    esac
}

# Lädt die Metadaten (Server-Download, SHA1, benötigte Java-Version)
resolve_version() {
    local id; id=$(normalize_version "$1")
    version_exists "$id" || die "Minecraft-Version '${id}' existiert nicht. Liste: mcserver versions"
    local url meta
    url=$(jq -r --arg id "$id" '.versions[] | select(.id == $id) | .url' "$MANIFEST_FILE")
    meta="$(work_dir)/version-${id//[^A-Za-z0-9._-]/_}.json"
    curl -fsSL --retry 3 --connect-timeout 10 -m 60 "$url" -o "$meta" \
        || die "Metadaten für Version ${id} konnten nicht geladen werden."
    V_ID=$id
    V_TYPE=$(jq -r '.type // "release"' "$meta")
    V_DATE=$(jq -r '(.releaseTime // "")[0:10]' "$meta")
    V_SERVER_URL=$(jq -r '.downloads.server.url // empty' "$meta")
    V_SERVER_SHA1=$(jq -r '.downloads.server.sha1 // empty' "$meta")
    V_SERVER_SIZE=$(jq -r '.downloads.server.size // 0' "$meta")
    V_JAVA=$(jq -r '.javaVersion.majorVersion // 8' "$meta")
    [[ -n "$V_SERVER_URL" ]] || die "Für Version ${id} bietet Mojang keinen Server-Download an."
}

# Interaktive Versionsauswahl → setzt UI_RESULT
pick_version() {
    local current=${1:-} installed=${2:-} show="release" lr ls
    fetch_manifest
    lr=$(latest_release); ls=$(latest_snapshot)
    while true; do
        local items=() id type date label limit=0
        if [[ "$show" == "release" ]]; then
            [[ "$UI_MODE" == "text" ]] && limit=20
            items+=(":snapshots" "» Snapshots & Pre-Releases anzeigen")
            items+=(":manual"    "» Version manuell eingeben")
            [[ "$limit" -gt 0 ]] && items+=(":all" "» Alle Releases anzeigen")
            while IFS=$'\t' read -r id type date; do
                label=$(printf '%-16s Release   %s' "$id" "$date")
                [[ "$id" == "$lr" ]] && label+="  ★ neueste"
                [[ -n "$installed" && "$id" == "$installed" ]] && label+="  (installiert)"
                items+=("$id" "$label")
            done < <(list_versions release "$limit")
        else
            items+=(":releases" "« Zurück zu den Releases")
            while IFS=$'\t' read -r id type date; do
                label=$(printf '%-16s Snapshot  %s' "$id" "$date")
                [[ "$id" == "$ls" ]] && label+="  ★ neuester"
                items+=("$id" "$label")
            done < <(list_versions snapshot 40)
        fi
        local text="Live von Mojang abgefragt. Wähle die Version, die dein\nMinecraft-Launcher verwendet (Client und Server müssen gleich sein).\n\nNeueste Release: ${lr}   ·   Neuester Snapshot: ${ls}"
        ui_menu "Minecraft-Version" "$text" "${current:-$lr}" "${items[@]}" || return 1
        case "$UI_RESULT" in
            :snapshots) show="snapshot" ;;
            :releases)  show="release" ;;
            :all)       limit=0; show="release"
                        # Text-Modus: komplette Liste einmalig anzeigen
                        local all=()
                        while IFS=$'\t' read -r id type date; do all+=("$id" "$(printf '%-16s Release   %s' "$id" "$date")"); done < <(list_versions release 0)
                        ui_menu "Alle Releases" "$text" "${current:-$lr}" "${all[@]}" || continue
                        return 0 ;;
            :manual)
                ui_input "Version eingeben" "Exakte Versions-ID (z. B. ${lr}, 1.20.4 oder ${ls}):" "${current:-$lr}" || continue
                if version_exists "$UI_RESULT"; then return 0; fi
                ui_msg "Unbekannte Version" "Die Version '${UI_RESULT}' gibt es bei Mojang nicht."
                ;;
            *) return 0 ;;
        esac
    done
}

cmd_versions() {
    local type="release" limit=25
    while (( $# )); do
        case "$1" in
            -s|--snapshots) type="snapshot" ;;
            -a|--all)       type="all"; limit=0 ;;
            -n|--limit)     limit=${2:-25}; shift ;;
            --full)         limit=0 ;;
            *) die "Unbekannte Option für versions: $1" ;;
        esac
        shift
    done
    ensure_tools
    fetch_manifest
    local lr ls installed=""
    lr=$(latest_release); ls=$(latest_snapshot)
    if load_config 2>/dev/null; then installed=$MC_VERSION; fi
    printf '\n%s\n' "${C_BOLD}Minecraft-Versionen (live von Mojang)${C_RESET}"
    printf '  %-19s %s\n' "Neueste Release:" "${C_GREEN}${lr}${C_RESET}" "Neuester Snapshot:" "${C_YELLOW}${ls}${C_RESET}"
    [[ -n "$installed" ]] && printf '  %-19s %s\n' "Installiert:" "${C_CYAN}${installed}${C_RESET}"
    printf '\n  %-26s %-10s %s\n' "VERSION" "TYP" "DATUM"
    printf '  %-26s %-10s %s\n' "──────────────────────────" "──────────" "──────────"
    local id t d mark
    while IFS=$'\t' read -r id t d; do
        mark=""
        [[ "$id" == "$lr" || "$id" == "$ls" ]] && mark=" ★"
        [[ "$id" == "$installed" ]] && mark+=" ← installiert"
        printf '  %-26s %-10s %s%s\n' "$id" "$t" "$d" "$mark"
    done < <(list_versions "$type" "$limit")
    (( limit > 0 )) && (( $(list_versions "$type" 0 | wc -l) > limit )) && printf '\n  %s\n' "${C_DIM}… nur die neuesten ${limit}. Alle: mcserver versions --full | --snapshots | --all${C_RESET}"
    echo
}

# ------------------------------------------------------------------------------
#  Java
# ------------------------------------------------------------------------------
java_major_of() {
    "$1" -XshowSettings:properties -version 2>&1 \
        | awk -F'= ' '/java.specification.version/ {print $2; exit}' | sed 's/^1\.//'
}

find_java() {
    local major=$1 j
    for j in /usr/lib/jvm/*/bin/java; do
        [[ -x "$j" ]] || continue
        if [[ "$(java_major_of "$j")" == "$major" ]]; then readlink -f "$j"; return 0; fi
    done
    return 1
}

setup_adoptium() {
    [[ -f /etc/apt/sources.list.d/adoptium.list ]] && return 0
    [[ -n "$OS_CODENAME" ]] || die "Codename der Distribution unbekannt – Adoptium-Repository kann nicht eingerichtet werden."
    command -v gpg >/dev/null 2>&1 || apt_install gnupg
    install -d -m 0755 /etc/apt/keyrings
    run_step "Adoptium-Schlüssel wird importiert" bash -c \
        "curl -fsSL '${ADOPTIUM_URL}/api/gpg/key/public' | gpg --dearmor --yes -o /etc/apt/keyrings/adoptium.gpg"
    echo "deb [signed-by=/etc/apt/keyrings/adoptium.gpg] ${ADOPTIUM_URL}/deb ${OS_CODENAME} main" \
        >/etc/apt/sources.list.d/adoptium.list
    APT_UPDATED="false"
    apt_update
}

# Stellt die benötigte Java-Version bereit → setzt MC_JAVA und MC_JAVA_MAJOR
ensure_java() {
    local major=$1 j
    if j=$(find_java "$major"); then
        ok "Java ${major} bereits vorhanden (${j})"
    else
        apt_update
        if apt_has "openjdk-${major}-jre-headless"; then
            apt_install "openjdk-${major}-jre-headless"
        else
            info "openjdk-${major} nicht in den Paketquellen – verwende Eclipse Temurin (Adoptium)."
            setup_adoptium
            apt_has "temurin-${major}-jre" || die "Java ${major} ist für ${OS_NAME} nicht verfügbar."
            apt_install "temurin-${major}-jre"
        fi
        j=$(find_java "$major") || die "Java ${major} wurde installiert, aber nicht gefunden."
        ok "Java ${major} installiert (${j})"
    fi
    MC_JAVA=$j
    MC_JAVA_MAJOR=$major
}

# ------------------------------------------------------------------------------
#  Server-Dateien & systemd
# ------------------------------------------------------------------------------
download_server_jar() {
    local target=$1 tmp
    tmp="$(work_dir)/server-${V_ID}.jar"
    info "Lade Minecraft-Server ${V_ID} herunter ($(( V_SERVER_SIZE / 1024 / 1024 )) MB)…"
    if [[ -t 1 ]]; then
        curl -fL --retry 3 --connect-timeout 15 --progress-bar "$V_SERVER_URL" -o "$tmp" || die "Download fehlgeschlagen."
    else
        curl -fsSL --retry 3 --connect-timeout 15 "$V_SERVER_URL" -o "$tmp" || die "Download fehlgeschlagen."
    fi
    if [[ -n "$V_SERVER_SHA1" ]]; then
        local sum; sum=$(sha1sum "$tmp" | awk '{print $1}')
        [[ "$sum" == "$V_SERVER_SHA1" ]] || die "Prüfsumme stimmt nicht (erwartet ${V_SERVER_SHA1}, erhalten ${sum})."
        ok "Prüfsumme verifiziert (SHA1)"
    fi
    install -m 0644 -o "$MC_USER" -g "$MC_USER" "$tmp" "$target"
}

write_units() {
    local xms=$MC_RAM
    cat >"${UNIT_DIR}/${SERVICE}.socket" <<EOF
# Verwaltet von ${APP_NAME} – Konsole des Servers (Befehle über ${FIFO})
[Unit]
Description=Minecraft Server Konsole
PartOf=${SERVICE}.service

[Socket]
ListenFIFO=${FIFO}
SocketUser=${MC_USER}
SocketGroup=${MC_USER}
SocketMode=0660
RemoveOnStop=true
EOF

    cat >"${UNIT_DIR}/${SERVICE}.service" <<EOF
# Verwaltet von ${APP_NAME} – Änderungen bitte über 'mcserver' vornehmen
[Unit]
Description=Minecraft Server ${MC_VERSION}
Documentation=https://github.com/${REPO}
Wants=network-online.target
After=network-online.target ${SERVICE}.socket
Requires=${SERVICE}.socket

[Service]
Type=simple
User=${MC_USER}
Group=${MC_USER}
WorkingDirectory=${MC_DIR}
Sockets=${SERVICE}.socket
StandardInput=socket
StandardOutput=journal
StandardError=journal
SyslogIdentifier=minecraft
ExecStart=${MC_JAVA} -Xms${xms}G -Xmx${MC_RAM}G ${JVM_EXTRA} -jar server.jar nogui
ExecStop=/bin/sh -c 'echo stop > ${FIFO}; while kill -0 \${MAINPID} 2>/dev/null; do sleep 1; done'
TimeoutStartSec=300
TimeoutStopSec=120
SuccessExitStatus=0 1 130 143
Restart=on-failure
RestartSec=15

# Härtung
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectHome=true
ProtectSystem=full
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true

[Install]
WantedBy=multi-user.target
EOF

    if [[ "$BACKUP_ENABLED" == "true" ]]; then
        local cal="*-*-* 00/${BACKUP_INTERVAL}:00:00"
        [[ "$BACKUP_INTERVAL" == "24" ]] && cal="*-*-* 04:00:00"
        cat >"${UNIT_DIR}/${SERVICE}-backup.service" <<EOF
# Verwaltet von ${APP_NAME}
[Unit]
Description=Minecraft Server Backup

[Service]
Type=oneshot
ExecStart=${BIN_PATH} backup --auto
Nice=10
IOSchedulingClass=idle
EOF
        cat >"${UNIT_DIR}/${SERVICE}-backup.timer" <<EOF
# Verwaltet von ${APP_NAME}
[Unit]
Description=Minecraft Server Backup (alle ${BACKUP_INTERVAL} Stunden)

[Timer]
OnCalendar=${cal}
Persistent=true
RandomizedDelaySec=120

[Install]
WantedBy=timers.target
EOF
    else
        systemctl disable --now "${SERVICE}-backup.timer" >/dev/null 2>&1 || true
        rm -f "${UNIT_DIR}/${SERVICE}-backup.service" "${UNIT_DIR}/${SERVICE}-backup.timer"
    fi
    systemctl daemon-reload
    systemctl enable "${SERVICE}.service" >/dev/null 2>&1
    if [[ "$BACKUP_ENABLED" == "true" ]]; then
        systemctl enable --now "${SERVICE}-backup.timer" >/dev/null 2>&1
    fi
}

is_active() { systemctl is-active --quiet "${SERVICE}.service"; }

# Sendet einen Befehl an die Server-Konsole
send_cmd() {
    is_active || return 1
    [[ -p "$FIFO" ]] || return 1
    printf '%s\n' "$*" >"$FIFO"
}

# Wartet, bis eine Zeile im Journal erscheint (seit Zeitstempel)
wait_log() {
    local pattern=$1 since=$2 timeout=${3:-60} i=0
    while (( i < timeout )); do
        if journalctl -u "${SERVICE}.service" --since "@${since}" -o cat --no-pager 2>/dev/null | grep -cE "$pattern" >/dev/null; then
            return 0
        fi
        is_active || return 1
        sleep 1; i=$(( i + 1 ))
    done
    return 1
}

# Startet den Server und wartet auf "Done"
start_and_wait() {
    local since; since=$(date +%s)
    if ! systemctl start "${SERVICE}.service" 2>>"$LOG_FILE"; then
        err "systemctl start ${SERVICE}.service ist fehlgeschlagen. Letzte Logzeilen:"
        journalctl -u "${SERVICE}.service" -n 25 --no-pager -o cat >&2 2>/dev/null || true
        return 1
    fi
    local i=0 limit=300
    while (( i < limit * 10 )); do
        if (( i % 10 == 0 )); then
            if journalctl -u "${SERVICE}.service" --since "@${since}" -o cat --no-pager 2>/dev/null | grep -cE 'Done \([0-9.,]+s\)!' >/dev/null; then
                [[ -t 1 ]] && printf '\r\033[K'
                ok "Server läuft und ist bereit (nach $(( i / 10 )) s)"
                return 0
            fi
            if systemctl is-failed --quiet "${SERVICE}.service"; then break; fi
        fi
        [[ -t 1 ]] && printf '\r  %s Server startet, Welt wird vorbereitet… %ds' "${C_CYAN}${SPIN[i % ${#SPIN[@]}]}${C_RESET}" $(( i / 10 ))
        sleep 0.1; i=$(( i + 1 ))
    done
    [[ -t 1 ]] && printf '\r\033[K'
    if is_active; then
        warn "Server läuft, ist aber noch nicht fertig geladen. Fortschritt: sudo mcserver logs"
        return 0
    fi
    err "Server konnte nicht gestartet werden. Letzte Logzeilen:"
    journalctl -u "${SERVICE}.service" -n 25 --no-pager -o cat >&2 || true
    return 1
}

open_firewall() {
    local port=$1
    if command -v ufw >/dev/null 2>&1; then
        ufw allow "${port}/tcp" comment 'Minecraft' >>"$LOG_FILE" 2>&1 || ufw allow "${port}/tcp" >>"$LOG_FILE" 2>&1 || true
        if ufw status 2>/dev/null | grep -c 'Status: active' >/dev/null; then
            ok "Firewall (UFW): Port ${port}/tcp freigegeben"
        else
            ok "UFW-Regel für Port ${port}/tcp hinterlegt (UFW ist derzeit nicht aktiv)"
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${port}/tcp" >>"$LOG_FILE" 2>&1 && firewall-cmd --reload >>"$LOG_FILE" 2>&1 || true
        ok "Firewall (firewalld): Port ${port}/tcp freigegeben"
    else
        info "Keine aktive Firewall gefunden – Port ${port}/tcp ist erreichbar."
    fi
}

close_firewall() {
    local port=$1
    if command -v ufw >/dev/null 2>&1; then ufw delete allow "${port}/tcp" >>"$LOG_FILE" 2>&1 || true; fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${port}/tcp" >>"$LOG_FILE" 2>&1 && firewall-cmd --reload >>"$LOG_FILE" 2>&1 || true
    fi
}

install_self() {
    local self; self=$(script_path)
    if [[ -n "$self" ]]; then
        [[ "$self" == "$BIN_PATH" ]] && return 0
        install -m 0755 "$self" "$BIN_PATH"
    else
        local tmp; tmp="$(work_dir)/mcserver"
        curl -fsSL --retry 3 "$SELF_URL" -o "$tmp" || die "Konnte ${SELF_URL} nicht laden."
        grep -q 'MCSERVER_SCRIPT_MARKER' "$tmp" || die "Heruntergeladenes Skript ist ungültig."
        install -m 0755 "$tmp" "$BIN_PATH"
    fi
}

# ------------------------------------------------------------------------------
#  Presets & Wizard
# ------------------------------------------------------------------------------
apply_preset() {
    S_PRESET=$1
    S_MOTD="Minecraft Server"; S_GAMEMODE="survival"; S_DIFFICULTY="normal"; S_HARDCORE="false"
    S_PVP="true"; S_ONLINE="true"; S_WHITELIST="false"; S_PORT="25565"; S_SEED=""; S_ADMIN=""
    S_BACKUP="true"; S_BACKUP_INTERVAL="6"; S_BACKUP_KEEP="7"; S_DIR="/opt/minecraft"; S_UPGRADE="false"
    case "$1" in
        klein)    S_RAM=2; S_PLAYERS=5;  S_VIEW=8;  S_SIM=6;  S_BACKUP_INTERVAL=12; S_BACKUP_KEEP=5 ;;
        gross)    S_RAM=8; S_PLAYERS=30; S_VIEW=12; S_SIM=10; S_BACKUP_INTERVAL=4;  S_BACKUP_KEEP=10 ;;
        *)        S_PRESET="standard"; S_RAM=4; S_PLAYERS=10; S_VIEW=10; S_SIM=8 ;;
    esac
}

preset_label() {
    case "$1" in
        klein)    echo "Klein" ;;
        standard) echo "Standard" ;;
        gross)    echo "Groß" ;;
        custom)   echo "Benutzerdefiniert" ;;
        *)        echo "$1" ;;
    esac
}

recommended_preset() {
    local mb; mb=$(mem_total_mb)
    if   (( mb >= 12000 )); then echo gross
    elif (( mb >= 5500 ));  then echo standard
    else echo klein; fi
}

fit_ram() {
    local max; max=$(max_ram_gb)
    S_RAM_NOTE=""
    if (( S_RAM > max )); then
        S_RAM_NOTE=" (reduziert von ${S_RAM} GB – nur $(( $(mem_total_mb) / 1024 )) GB im System)"
        S_RAM=$max
    fi
}

summary_text() {
    local mode=$S_GAMEMODE; [[ "$S_HARDCORE" == "true" ]] && mode="hardcore"
    local backup="aus"; [[ "$S_BACKUP" == "true" ]] && backup="alle ${S_BACKUP_INTERVAL} h, ${S_BACKUP_KEEP} Tage behalten"
    local vlabel="$S_VERSION"; [[ "$S_VERSION" == "$(latest_release)" ]] && vlabel+=" (neueste Release)"
    local yn_pvp="aus" yn_on="aus (Cracked erlaubt)" yn_wl="aus"
    [[ "$S_PVP" == "true" ]] && yn_pvp="an"
    [[ "$S_ONLINE" == "true" ]] && yn_on="an"
    [[ "$S_WHITELIST" == "true" ]] && yn_wl="an"
    printf '%s' "Modus:        $(preset_label "$S_PRESET")
Version:      ${vlabel}
RAM/Spieler:  ${S_RAM} GB${S_RAM_NOTE} · max. ${S_PLAYERS} Spieler
Server-Name:  ${S_MOTD}
Gameplay:     ${mode} · ${S_DIFFICULTY} · PvP ${yn_pvp}
Sicherheit:   Online-Mode ${yn_on} · Whitelist ${yn_wl}
Sichtweite:   ${S_VIEW} Chunks (Simulation ${S_SIM}) · Port ${S_PORT}
Backups:      ${backup}
Verzeichnis:  ${S_DIR}${S_UPGRADE:+$([[ $S_UPGRADE == true ]] && echo " · vorher apt upgrade")}${S_ADMIN:+
Admin (OP):   ${S_ADMIN}}${S_SEED:+
Seed:         ${S_SEED}}"
}

custom_settings() {
    local max total=16 step=0 T=""
    max=$(max_ram_gb)
    nt() { step=$(( step + 1 )); T="Einstellungen ${step}/${total}"; }

    nt; ui_number "$T" "Arbeitsspeicher für den Server in GB.\n\nEmpfehlung: 1–5 Spieler 2–3 GB · 5–10 Spieler 4 GB · 10–20 Spieler 6 GB · 20+ Spieler 8 GB\nVerfügbar auf diesem System: bis ${max} GB" "$(( S_RAM > max ? max : S_RAM ))" 1 "$max" || return 1
    S_RAM=$UI_RESULT
    nt; ui_number "$T" "Maximale Anzahl gleichzeitiger Spieler:" "$S_PLAYERS" 1 500 || return 1
    S_PLAYERS=$UI_RESULT
    nt; ui_input "$T" "Server-Name (MOTD) – wird in der Serverliste angezeigt:" "$S_MOTD" || return 1
    S_MOTD=${UI_RESULT:-Minecraft Server}

    nt; ui_menu "$T" "Spielmodus:" "$([[ $S_HARDCORE == true ]] && echo hardcore || echo "$S_GAMEMODE")" \
        survival  "Survival  – klassisches Überleben (empfohlen)" \
        creative  "Creative  – unbegrenzte Ressourcen, fliegen" \
        adventure "Adventure – für Maps, Blöcke nicht abbaubar" \
        hardcore  "Hardcore  – Survival, schwer, nur ein Leben" || return 1
    if [[ "$UI_RESULT" == "hardcore" ]]; then
        S_GAMEMODE="survival"; S_HARDCORE="true"; S_DIFFICULTY="hard"; step=$(( step + 1 ))
    else
        S_GAMEMODE=$UI_RESULT; S_HARDCORE="false"
        nt; ui_menu "$T" "Schwierigkeit:" "$S_DIFFICULTY" \
            peaceful "Peaceful – keine Monster" \
            easy     "Easy" \
            normal   "Normal (empfohlen)" \
            hard     "Hard" || return 1
        S_DIFFICULTY=$UI_RESULT
    fi

    nt; if ui_yesno "$T" "PvP (Spieler gegen Spieler) erlauben?" "$([[ $S_PVP == true ]] && echo y || echo n)"; then S_PVP="true"; else S_PVP="false"; fi
    nt; if ui_yesno "$T" "Online-Mode aktivieren?\n\nJa   = nur gekaufte Minecraft-Accounts (empfohlen, sicher)\nNein = auch Offline-/Cracked-Clients, Namen werden NICHT geprüft" "$([[ $S_ONLINE == true ]] && echo y || echo n)"; then
        S_ONLINE="true"
    else
        S_ONLINE="false"
    fi
    nt; if ui_yesno "$T" "Whitelist aktivieren?\n\nNur freigeschaltete Spieler dürfen beitreten\n(später: sudo mcserver cmd \"whitelist add NAME\")." "$([[ $S_WHITELIST == true ]] && echo y || echo n)"; then
        S_WHITELIST="true"
    else
        S_WHITELIST="false"
    fi
    nt; ui_input "$T" "Dein Spielername – erhält Admin-Rechte (OP)$([[ $S_WHITELIST == true ]] && echo " und wird gewhitelistet").\nLeer lassen zum Überspringen. Mehrere Namen mit Leerzeichen trennen." "$S_ADMIN" || return 1
    S_ADMIN=$(printf '%s' "$UI_RESULT" | tr ',;' '  ' | tr -s ' ' | sed 's/^ //; s/ $//')

    nt; ui_number "$T" "Sichtweite in Chunks (höher = schöner, aber mehr Last):" "$S_VIEW" 2 32 || return 1
    S_VIEW=$UI_RESULT
    nt; ui_number "$T" "Simulationsdistanz in Chunks (wie weit Redstone, Mobs, Pflanzen aktiv sind):" "$S_SIM" 2 32 || return 1
    S_SIM=$UI_RESULT
    nt; ui_number "$T" "Netzwerk-Port des Servers:" "$S_PORT" 1024 65535 || return 1
    S_PORT=$UI_RESULT
    nt; ui_input "$T" "Welt-Seed (leer = zufällig).\nGilt nur, wenn eine neue Welt erzeugt wird." "$S_SEED" || return 1
    S_SEED=$UI_RESULT

    nt; if ui_yesno "$T" "Automatische Backups der Welt aktivieren?" "$([[ $S_BACKUP == true ]] && echo y || echo n)"; then
        S_BACKUP="true"
        ui_menu "$T" "Wie oft soll gesichert werden?" "$S_BACKUP_INTERVAL" \
            1 "Stündlich" 2 "Alle 2 Stunden" 3 "Alle 3 Stunden" 4 "Alle 4 Stunden" \
            6 "Alle 6 Stunden (empfohlen)" 8 "Alle 8 Stunden" 12 "Alle 12 Stunden" 24 "Täglich (04:00 Uhr)" || return 1
        S_BACKUP_INTERVAL=$UI_RESULT
        ui_number "Backups" "Wie viele Tage sollen Backups aufbewahrt werden?" "$S_BACKUP_KEEP" 1 365 || return 1
        S_BACKUP_KEEP=$UI_RESULT
    else
        S_BACKUP="false"
    fi

    nt
    pick_version "$S_VERSION" || return 1
    S_VERSION=$UI_RESULT

    while true; do
        ui_input "Einstellungen ${total}/${total}" "Installationsverzeichnis für Server, Welt und Backups:" "$S_DIR" || return 1
        if [[ "$UI_RESULT" =~ ^/[A-Za-z0-9._/-]+$ && "$UI_RESULT" != "/" ]]; then S_DIR=${UI_RESULT%/}; break; fi
        ui_msg "Ungültiger Pfad" "Bitte einen absoluten Pfad ohne Leerzeichen angeben (z. B. /opt/minecraft)."
    done
    if ui_yesno "System-Update" "Vor der Installation alle Systempakete aktualisieren (apt upgrade)?" "$([[ $S_UPGRADE == true ]] && echo y || echo n)"; then
        S_UPGRADE="true"
    else
        S_UPGRADE="false"
    fi
    S_PRESET="custom"
    return 0
}

eula_prompt() {
    [[ "$OPT_EULA" == "true" ]] && return 0
    if [[ "$OPT_YES" == "true" ]]; then
        die "Für die automatische Installation muss die Minecraft-EULA mit --accept-eula akzeptiert werden (${EULA_URL})."
    fi
    ui_yesno "Minecraft EULA" "Zum Betrieb eines Minecraft-Servers musst du der\nMinecraft-Endbenutzer-Lizenzvereinbarung (EULA) zustimmen:\n\n  ${EULA_URL}\n\nAkzeptierst du die EULA?" "n" \
        || die "Ohne Zustimmung zur EULA kann der Server nicht installiert werden."
    OPT_EULA="true"
}

# Hauptablauf des Assistenten → füllt S_* Variablen
wizard() {
    local rec mb cpus
    rec=$(recommended_preset); mb=$(mem_total_mb); cpus=$(cpu_count)
    info "Frage verfügbare Minecraft-Versionen bei Mojang ab…"
    fetch_manifest
    while true; do
        local intro
        intro="Willkommen! Dieser Assistent richtet einen Minecraft-Server ein.\n\nSystem: ${OS_NAME} · $(( (mb + 512) / 1024 )) GB RAM · ${cpus} CPU-Kerne\nNeueste Minecraft-Version: $(latest_release)\n\nWie möchtest du installieren?"
        ui_menu "Installationsmodus" "$intro" "$rec" \
            klein    "Schnellstart · Klein     2 GB RAM, bis 5 Spieler$([[ $rec == klein ]] && echo '   ← empfohlen')" \
            standard "Schnellstart · Standard  4 GB RAM, bis 10 Spieler$([[ $rec == standard ]] && echo '  ← empfohlen')" \
            gross    "Schnellstart · Groß      8 GB RAM, bis 30 Spieler$([[ $rec == gross ]] && echo '  ← empfohlen')" \
            custom   "Benutzerdefiniert        alle Werte selbst festlegen" \
            || die "Installation abgebrochen."
        if [[ "$UI_RESULT" == "custom" ]]; then
            apply_preset "$rec"
            S_VERSION=$(normalize_version "$WIZARD_VERSION")
            custom_settings || continue
        else
            apply_preset "$UI_RESULT"
            S_VERSION=$(normalize_version "$WIZARD_VERSION")
        fi
        fit_ram
        # Zusammenfassung mit Anpassungsmöglichkeit
        while true; do
            ui_menu "Zusammenfassung" "$(summary_text)" "install" \
                install "Installation starten" \
                version "Minecraft-Version ändern" \
                edit    "Alle Einstellungen anpassen" \
                back    "Zurück zur Modus-Auswahl" || continue 2
            case "$UI_RESULT" in
                install) eula_prompt; return 0 ;;
                version) if pick_version "$S_VERSION"; then S_VERSION=$UI_RESULT; fi ;;
                edit)    custom_settings || true; fit_ram ;;
                back)    continue 2 ;;
            esac
        done
    done
}

# ------------------------------------------------------------------------------
#  Installation
# ------------------------------------------------------------------------------
write_properties() {
    local file="${MC_DIR}/server.properties" new_world=$1
    [[ -f "$file" ]] || printf '#Minecraft server properties\n#Erstellt von %s\n' "$APP_NAME" >"$file"
    set_property "$file" server-port "$S_PORT"
    set_property "$file" query.port "$S_PORT"
    set_property "$file" max-players "$S_PLAYERS"
    set_property "$file" motd "$(prop_escape "$S_MOTD")"
    set_property "$file" gamemode "$S_GAMEMODE"
    set_property "$file" difficulty "$S_DIFFICULTY"
    set_property "$file" hardcore "$S_HARDCORE"
    set_property "$file" pvp "$S_PVP"
    set_property "$file" online-mode "$S_ONLINE"
    set_property "$file" white-list "$S_WHITELIST"
    set_property "$file" enforce-whitelist "$S_WHITELIST"
    set_property "$file" view-distance "$S_VIEW"
    set_property "$file" simulation-distance "$S_SIM"
    if [[ "$new_world" == "true" ]]; then
        set_property "$file" level-seed "$(prop_escape "$S_SEED")"
    fi
    chown "${MC_USER}:${MC_USER}" "$file"
    chmod 0644 "$file"
}

# Übernimmt eine Installation des alten v1-Skripts (screen + cron)
migrate_legacy() {
    if systemctl cat "${SERVICE}.service" 2>/dev/null | grep -c 'screen' >/dev/null; then
        info "Alte Installation (v1, screen-basiert) erkannt – wird übernommen, die Welt bleibt erhalten."
        systemctl stop "${SERVICE}.service" >>"$LOG_FILE" 2>&1 || true
        if command -v crontab >/dev/null 2>&1 && crontab -u "$MC_USER" -l >/dev/null 2>&1; then
            crontab -u "$MC_USER" -l | grep -v 'backup.sh' | crontab -u "$MC_USER" - || true
        fi
    fi
}

do_install() {
    headline "INSTALLATION"
    : >>"$LOG_FILE"; chmod 0640 "$LOG_FILE"
    log "Installation gestartet: $(summary_text | tr '\n' ';')"

    MC_DIR=$S_DIR; MC_PORT=$S_PORT; MC_RAM=$S_RAM
    BACKUP_ENABLED=$S_BACKUP; BACKUP_INTERVAL=$S_BACKUP_INTERVAL; BACKUP_KEEP=$S_BACKUP_KEEP
    BACKUP_DIR="${MC_DIR}/backups"

    # 1. Pakete
    apt_update
    if [[ "$S_UPGRADE" == "true" ]]; then
        run_step "Systempakete werden aktualisiert (kann dauern)" env DEBIAN_FRONTEND=noninteractive \
            apt-get -y -q -o Dpkg::Options::=--force-confold upgrade
    fi
    local pkgs=() p
    for p in curl jq ca-certificates tar gzip; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -c 'install ok installed' >/dev/null || pkgs+=("$p")
    done
    (( ${#pkgs[@]} )) && apt_install "${pkgs[@]}"

    # 2. Version & Java
    info "Ermittle Download für Minecraft ${S_VERSION}…"
    resolve_version "$S_VERSION"
    ok "Minecraft ${V_ID} (${V_TYPE}, ${V_DATE}) benötigt Java ${V_JAVA}"
    ensure_java "$V_JAVA"
    MC_VERSION=$V_ID

    # 3. Benutzer & Verzeichnis
    if id "$MC_USER" >/dev/null 2>&1; then
        ok "Systembenutzer '${MC_USER}' existiert bereits"
    else
        useradd --system --user-group --home-dir "$MC_DIR" --no-create-home --shell /usr/sbin/nologin "$MC_USER"
        ok "Systembenutzer '${MC_USER}' angelegt"
    fi
    migrate_legacy
    if is_active; then
        info "Laufender Server wird für die Neukonfiguration gestoppt…"
        systemctl stop "${SERVICE}.service" || true
    fi
    install -d -m 0750 -o "$MC_USER" -g "$MC_USER" "$MC_DIR" "$BACKUP_DIR"

    local level new_world="true"
    level=$(get_property "${MC_DIR}/server.properties" level-name); level=${level:-world}
    [[ -d "${MC_DIR}/${level}" ]] && new_world="false"
    [[ "$new_world" == "false" ]] && ok "Bestehende Welt '${level}' gefunden – bleibt erhalten"

    # 4. Server-Dateien
    [[ -f "${MC_DIR}/server.jar" ]] && cp -a "${MC_DIR}/server.jar" "${MC_DIR}/server.jar.bak"
    download_server_jar "${MC_DIR}/server.jar"
    printf '# Akzeptiert via %s (%s)\neula=true\n' "$APP_NAME" "$EULA_URL" >"${MC_DIR}/eula.txt"
    chown "${MC_USER}:${MC_USER}" "${MC_DIR}/eula.txt"
    write_properties "$new_world"
    ok "server.properties geschrieben"

    # 5. Verwaltung & Dienste
    INSTALLED_AT=${INSTALLED_AT:-$(date -Iseconds)}
    install_self
    save_config
    ok "Verwaltungsbefehl installiert: ${BIN_PATH}"
    write_units
    ok "systemd-Dienst '${SERVICE}.service' eingerichtet (Autostart beim Booten)"
    [[ "$BACKUP_ENABLED" == "true" ]] && ok "Automatische Backups: alle ${BACKUP_INTERVAL} h, ${BACKUP_KEEP} Tage Aufbewahrung"
    open_firewall "$MC_PORT"

    # 6. Start
    headline "SERVER-START"
    if start_and_wait; then
        if [[ -n "$S_ADMIN" ]]; then
            local name
            for name in $S_ADMIN; do
                [[ "$S_WHITELIST" == "true" ]] && send_cmd "whitelist add ${name}" || true
                send_cmd "op ${name}" || true
            done
            ok "Admin-Rechte vergeben an: ${S_ADMIN}"
        fi
        # Ab 1.21.9 ist PvP eine Spielregel statt einer server.properties-Option
        [[ "$S_PVP" == "false" ]] && { send_cmd "gamerule pvp false" || true; }
    fi
    print_finish
}

print_finish() {
    local ip; ip=$(server_ip)
    headline "FERTIG – VIEL SPASS!"
    cat <<EOF

  ${C_BOLD}Verbinden im Minecraft-Client (Version ${MC_VERSION}):${C_RESET}
      ${C_GREEN}${ip}$([[ "$MC_PORT" != "25565" ]] && echo ":${MC_PORT}")${C_RESET}

  ${C_BOLD}Verwaltung:${C_RESET}
      sudo mcserver              Verwaltungsmenü (GUI)
      sudo mcserver status       Status, Spieler, Version
      sudo mcserver console      Server-Konsole
      sudo mcserver update       Minecraft-Version wechseln
      sudo mcserver backup       Backup jetzt erstellen
      sudo mcserver help         alle Befehle

  ${C_DIM}Für Zugriff aus dem Internet: Port ${MC_PORT}/TCP im Router weiterleiten.
  Installations-Log: ${LOG_FILE}${C_RESET}

EOF
}

parse_install_args() {
    local preset=""
    while (( $# )); do
        case "$1" in
            -p|--preset)   preset=${2:?--preset braucht einen Wert}; shift ;;
            -v|--version)  S_VERSION=${2:?--version braucht einen Wert}; shift ;;
            --ram)         S_RAM=${2:?}; shift ;;
            --players)     S_PLAYERS=${2:?}; shift ;;
            --motd)        S_MOTD=${2:?}; shift ;;
            --port)        S_PORT=${2:?}; shift ;;
            --gamemode)    S_GAMEMODE=${2:?}; shift ;;
            --difficulty)  S_DIFFICULTY=${2:?}; shift ;;
            --admin)       S_ADMIN=${2:?}; shift ;;
            --dir)         S_DIR=${2:?}; shift ;;
            --no-backup)   S_BACKUP="false" ;;
            --upgrade)     S_UPGRADE="true" ;;
            --offline-mode) S_ONLINE="false" ;;
            --whitelist)   S_WHITELIST="true" ;;
            -y|--yes)      OPT_YES="true" ;;
            --accept-eula) OPT_EULA="true" ;;
            --dry-run)     OPT_DRY_RUN="true" ;;
            *) die "Unbekannte Option: $1 (siehe: mcserver help)" ;;
        esac
        shift
    done
    INSTALL_PRESET=$preset
}

INSTALL_PRESET=""
WIZARD_VERSION=""
cmd_install() {
    # Vorbelegte Werte aus Kommandozeile merken
    local o_ver=$S_VERSION o_ram=$S_RAM o_pl=$S_PLAYERS o_motd=$S_MOTD o_port=$S_PORT o_gm=$S_GAMEMODE \
          o_diff=$S_DIFFICULTY o_admin=$S_ADMIN o_dir=$S_DIR o_bak=$S_BACKUP o_up=$S_UPGRADE o_on=$S_ONLINE o_wl=$S_WHITELIST

    if [[ "$OPT_DRY_RUN" != "true" ]]; then need_root install "$@"; fi
    check_system
    ui_init
    ensure_tools

    if [[ "$OPT_YES" == "true" || -n "$INSTALL_PRESET" ]]; then
        case "${INSTALL_PRESET:-standard}" in
            klein|small|1)          apply_preset klein ;;
            standard|medium|normal|2) apply_preset standard ;;
            gross|groß|large|big|3) apply_preset gross ;;
            *) die "Unbekanntes Preset '${INSTALL_PRESET}' (klein | standard | gross)" ;;
        esac
        fetch_manifest
        S_VERSION=$(normalize_version "$o_ver")
        version_exists "$S_VERSION" || die "Minecraft-Version '${S_VERSION}' existiert nicht."
        [[ -n "$o_ram" ]] && S_RAM=$o_ram;   [[ -n "$o_pl" ]] && S_PLAYERS=$o_pl
        [[ -n "$o_motd" ]] && S_MOTD=$o_motd; [[ -n "$o_port" ]] && S_PORT=$o_port
        [[ -n "$o_gm" ]] && S_GAMEMODE=$o_gm; [[ -n "$o_diff" ]] && S_DIFFICULTY=$o_diff
        [[ -n "$o_admin" ]] && S_ADMIN=$o_admin; [[ -n "$o_dir" ]] && S_DIR=$o_dir
        [[ -n "$o_bak" ]] && S_BACKUP=$o_bak; [[ -n "$o_up" ]] && S_UPGRADE=$o_up
        [[ -n "$o_on" ]] && S_ONLINE=$o_on;  [[ -n "$o_wl" ]] && S_WHITELIST=$o_wl
        fit_ram
        if [[ "$OPT_YES" != "true" ]]; then
            ui_yesno "Zusammenfassung" "$(summary_text)\n\nInstallation starten?" y || die "Installation abgebrochen."
        else
            headline "KONFIGURATION"; summary_text; echo
        fi
        eula_prompt
    else
        if is_installed && [[ "$OPT_DRY_RUN" != "true" ]]; then
            load_config
            install_self
            ui_menu "Bestehende Installation" "Auf diesem System ist bereits ein Minecraft-Server installiert\n(Version ${MC_VERSION}, ${MC_DIR}).\n\nWas möchtest du tun?" manage \
                manage   "Verwaltungsmenü öffnen" \
                update   "Nur Minecraft-Version wechseln (Welt bleibt)" \
                reconfig "Neu konfigurieren (Welt bleibt erhalten)" || exit 0
            case "$UI_RESULT" in
                manage) cmd_menu; return ;;
                update) cmd_update; return ;;
            esac
        fi
        fetch_manifest
        WIZARD_VERSION=$(normalize_version "$o_ver")
        version_exists "$WIZARD_VERSION" || die "Minecraft-Version '${WIZARD_VERSION}' existiert nicht."
        wizard
    fi

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        headline "DRY-RUN – es wurde nichts installiert"
        summary_text; printf '\n\n'
        return 0
    fi
    do_install
}

# ------------------------------------------------------------------------------
#  Verwaltung
# ------------------------------------------------------------------------------
cmd_status() {
    require_installed
    local state="gestoppt" color=$C_RED since="" players="" ip
    ip=$(server_ip)
    if is_active; then
        state="läuft"; color=$C_GREEN
        since=$(systemctl show -p ActiveEnterTimestamp --value "${SERVICE}.service" 2>/dev/null || true)
        local ts; ts=$(date +%s)
        if send_cmd "list"; then
            sleep 1
            players=$(journalctl -u "${SERVICE}.service" --since "@${ts}" -o cat --no-pager 2>/dev/null \
                | grep -oE 'There are [0-9]+ (of a max of|/) ?[0-9]+ players online:.*' | tail -n1 \
                | sed -E 's/There are ([0-9]+) (of a max of|\/) ?([0-9]+) players online: ?(.*)/\1 von \3 online  \4/' || true)
        fi
    elif systemctl is-failed --quiet "${SERVICE}.service"; then
        state="FEHLER"; color=$C_RED
    fi
    local world size="–" level last="–" count=0 next="–"
    level=$(get_property "${MC_DIR}/server.properties" level-name); level=${level:-world}
    [[ -d "${MC_DIR}/${level}" ]] && size=$(du -sh "${MC_DIR}/${level}" 2>/dev/null | awk '{print $1}')
    if [[ -d "$BACKUP_DIR" ]]; then
        count=$(find "$BACKUP_DIR" -maxdepth 1 -name 'world-*.tar.gz' | wc -l)
        world=$(find "$BACKUP_DIR" -maxdepth 1 -name 'world-*.tar.gz' -printf '%T@ %f\n' | sort -n | tail -n1 | cut -d' ' -f2-)
        if [[ "$world" =~ world-([0-9-]{10})_([0-9]{2})-([0-9]{2}) ]]; then
            last="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}:${BASH_REMATCH[3]} Uhr"
        fi
    fi
    if [[ "$BACKUP_ENABLED" == "true" ]]; then
        next=$(systemctl show -p NextElapseUSecRealtime --value "${SERVICE}-backup.timer" 2>/dev/null || true)
        next=${next:-–}
    fi
    cat <<EOF

  ${C_BOLD}${APP_NAME}${C_RESET}
  Status:          ${color}${state}${C_RESET}${since:+ seit ${since}}
  Version:         ${MC_VERSION}
  Adresse:         ${ip}:${MC_PORT}
  Java:            ${MC_JAVA_MAJOR} (${MC_JAVA})
  RAM:             ${MC_RAM} GB
  Verzeichnis:     ${MC_DIR}
  Welt:            ${level} (${size})
  Spieler:         ${players:-–}
  Backups:         ${count} vorhanden, letztes: ${last}
  Auto-Backup:     $([[ "$BACKUP_ENABLED" == "true" ]] && echo "alle ${BACKUP_INTERVAL} h, nächstes: ${next}" || echo "aus")

EOF
}

cmd_start()   { require_installed; is_active && { ok "Server läuft bereits."; return 0; }; start_and_wait || exit 1; }
cmd_stop()    {
    require_installed
    is_active || { ok "Server ist bereits gestoppt."; return 0; }
    send_cmd "say Server wird in 5 Sekunden heruntergefahren…" || true
    sleep 5
    run_step "Server wird gestoppt (Welt wird gespeichert)" systemctl stop "${SERVICE}.service"
}
cmd_restart() {
    require_installed
    if is_active; then
        send_cmd "say Server startet in 5 Sekunden neu…" || true
        sleep 5
        run_step "Server wird gestoppt" systemctl stop "${SERVICE}.service"
    fi
    start_and_wait || exit 1
}

cmd_logs() {
    require_installed
    journalctl -u "${SERVICE}.service" -f -n "${1:-100}" -o cat || true
}

cmd_cmd() {
    require_installed
    (( $# )) || die "Verwendung: mcserver cmd <Befehl>   z. B. mcserver cmd \"op Steve\""
    local ts; ts=$(date +%s)
    send_cmd "$*" || die "Server läuft nicht."
    sleep 1
    journalctl -u "${SERVICE}.service" --since "@${ts}" -o cat --no-pager 2>/dev/null | tail -n 20 || true
}

cmd_console() {
    require_installed
    is_active || die "Server läuft nicht. Starten mit: sudo mcserver start"
    printf '%s\n' "${C_BOLD}Minecraft-Konsole${C_RESET} – Befehle ohne '/' eingeben. Beenden: ${C_BOLD}exit${C_RESET} oder Strg+D"
    printf '%s\n' "${C_DIM}(Der Befehl 'stop' fährt den Server herunter.)${C_RESET}"
    journalctl -u "${SERVICE}.service" -f -n 30 -o cat &
    local jpid=$! line
    trap ':' INT
    sleep 0.5
    while IFS= read -r -e line; do
        case "$line" in
            exit|quit) break ;;
            "") continue ;;
        esac
        history -s "$line" 2>/dev/null || true
        send_cmd "${line#/}" || { err "Server läuft nicht mehr."; break; }
    done
    trap - INT
    kill "$jpid" 2>/dev/null || true
    echo
}

# Backup erstellen (mit save-off/save-all für konsistente Welt)
cmd_backup() {
    local auto="false"; [[ "${1:-}" == "--auto" ]] && auto="true"
    require_installed
    install -d -m 0750 -o "$MC_USER" -g "$MC_USER" "$BACKUP_DIR"
    local level name tmp running="false" paths=() p
    level=$(get_property "${MC_DIR}/server.properties" level-name); level=${level:-world}
    for p in "$level" "${level}_nether" "${level}_the_end" server.properties whitelist.json ops.json \
             banned-players.json banned-ips.json; do
        [[ -e "${MC_DIR}/${p}" ]] && paths+=("$p")
    done
    [[ -d "${MC_DIR}/${level}" ]] || { warn "Keine Welt vorhanden – nichts zu sichern."; return 0; }
    name="world-$(date +%Y-%m-%d_%H-%M-%S).tar.gz"
    tmp="${BACKUP_DIR}/.${name}.part"

    if is_active; then
        running="true"
        local ts; ts=$(date +%s)
        send_cmd "save-off" || true
        send_cmd "save-all flush" || true
        wait_log 'Saved the game|Saved the world' "$ts" 60 || warn "Speicherbestätigung nicht erhalten – sichere trotzdem."
    fi
    local rc=0
    tar -C "$MC_DIR" --exclude='session.lock' -czf "$tmp" "${paths[@]}" 2>>"$LOG_FILE" || rc=$?
    [[ "$running" == "true" ]] && { send_cmd "save-on" || true; }
    # Exit-Code 1 bei tar = Dateien während des Lesens geändert (unkritisch)
    if (( rc > 1 )); then rm -f "$tmp"; die "Backup fehlgeschlagen (tar Code ${rc})."; fi
    mv "$tmp" "${BACKUP_DIR}/${name}"
    chown "${MC_USER}:${MC_USER}" "${BACKUP_DIR}/${name}"; chmod 0640 "${BACKUP_DIR}/${name}"
    find "$BACKUP_DIR" -maxdepth 1 -name 'world-*.tar.gz' -mtime +"$BACKUP_KEEP" -delete 2>/dev/null || true
    log "Backup erstellt: ${name}"
    ok "Backup erstellt: ${BACKUP_DIR}/${name} ($(du -h "${BACKUP_DIR}/${name}" | awk '{print $1}'))"
    [[ "$auto" == "true" && "$running" == "true" ]] && send_cmd "say Automatisches Backup abgeschlossen." || true
}

cmd_backups() {
    require_installed
    printf '\n  %s\n' "${C_BOLD}Backups in ${BACKUP_DIR}${C_RESET}"
    find "$BACKUP_DIR" -maxdepth 1 -name 'world-*.tar.gz' -printf '  %TY-%Tm-%Td %TH:%TM   %10s Byte   %f\n' 2>/dev/null | sort -r \
        || true
    echo
}

cmd_restore() {
    require_installed
    ui_init
    local file=${1:-}
    if [[ -z "$file" ]]; then
        local items=() f
        while IFS= read -r f; do
            items+=("$f" "${f}  ($(du -h "${BACKUP_DIR}/${f}" | awk '{print $1}'))")
        done < <(find "$BACKUP_DIR" -maxdepth 1 -name 'world-*.tar.gz' -printf '%f\n' 2>/dev/null | sort -r)
        (( ${#items[@]} )) || die "Keine Backups vorhanden."
        ui_menu "Backup wiederherstellen" "Welches Backup soll wiederhergestellt werden?\nDie aktuelle Welt wird vorher umbenannt (nicht gelöscht)." "" "${items[@]}" || return 0
        file=$UI_RESULT
    fi
    [[ "$file" == /* ]] || file="${BACKUP_DIR}/${file}"
    [[ -f "$file" ]] || die "Backup nicht gefunden: ${file}"
    ui_yesno "Wiederherstellen" "Server stoppen und Backup\n$(basename "$file")\nwiederherstellen?" n || return 0
    local was_active="false" level stamp
    is_active && { was_active="true"; run_step "Server wird gestoppt" systemctl stop "${SERVICE}.service"; }
    level=$(get_property "${MC_DIR}/server.properties" level-name); level=${level:-world}
    stamp=$(date +%Y%m%d-%H%M%S)
    local p
    for p in "$level" "${level}_nether" "${level}_the_end"; do
        [[ -e "${MC_DIR}/${p}" ]] && mv "${MC_DIR}/${p}" "${MC_DIR}/${p}.vor-restore-${stamp}"
    done
    run_step "Backup wird entpackt" tar -C "$MC_DIR" -xzf "$file"
    chown -R "${MC_USER}:${MC_USER}" "$MC_DIR"
    ok "Wiederhergestellt. Alte Welt: ${MC_DIR}/${level}.vor-restore-${stamp}"
    [[ "$was_active" == "true" ]] && start_and_wait
    return 0
}

cmd_update() {
    need_root update "$@"
    local target="" a
    for a in "$@"; do
        case "$a" in
            -y|--yes) OPT_YES="true" ;;
            -*) die "Unbekannte Option für update: $a" ;;
            *) target=$a ;;
        esac
    done
    require_installed
    check_system
    ui_init
    ensure_tools
    fetch_manifest
    if [[ -z "$target" ]]; then
        if [[ -t 0 && "$OPT_YES" != "true" ]]; then
            pick_version "$(latest_release)" "$MC_VERSION" || return 0
            target=$UI_RESULT
        else
            target=$(latest_release)
        fi
    fi
    target=$(normalize_version "$target")
    if [[ "$target" == "$MC_VERSION" ]]; then ok "Version ${target} ist bereits installiert."; return 0; fi
    resolve_version "$target"
    local cur_date new_date
    cur_date=$(version_date "$MC_VERSION"); new_date=$(version_date "$V_ID")
    if [[ -n "$cur_date" && "$new_date" < "$cur_date" && "$OPT_YES" == "true" ]]; then
        warn "Downgrade von ${MC_VERSION} auf ${V_ID} – kann die Welt beschädigen (Backup wird erstellt)."
    elif [[ -n "$cur_date" && "$new_date" < "$cur_date" ]]; then
        ui_yesno "Achtung: Downgrade" "Du wechselst von ${MC_VERSION} auf die ÄLTERE Version ${V_ID}.\nDas kann die Welt beschädigen! Es wird vorher ein Backup erstellt.\n\nTrotzdem fortfahren?" n || return 0
    elif [[ "$OPT_YES" != "true" ]]; then
        ui_yesno "Update" "Minecraft von ${MC_VERSION} auf ${V_ID} aktualisieren?\nVorher wird automatisch ein Backup erstellt." y || return 0
    fi
    headline "UPDATE ${MC_VERSION} → ${V_ID}"
    ensure_java "$V_JAVA"
    local was_active="false"
    is_active && was_active="true"
    cmd_backup
    if [[ "$was_active" == "true" ]]; then
        send_cmd "say Server wird für ein Update auf ${V_ID} neu gestartet…" || true
        sleep 3
        run_step "Server wird gestoppt" systemctl stop "${SERVICE}.service"
    fi
    cp -a "${MC_DIR}/server.jar" "${MC_DIR}/server.jar.bak" 2>/dev/null || true
    download_server_jar "${MC_DIR}/server.jar"
    MC_VERSION=$V_ID
    save_config
    install_self
    write_units
    ok "Update auf ${MC_VERSION} installiert"
    start_and_wait
}

cmd_ram() {
    need_root ram "$@"
    require_installed
    local max; max=$(max_ram_gb)
    local gb=${1:-}
    if [[ -z "$gb" ]]; then
        ui_init
        ui_number "RAM ändern" "Neuer Arbeitsspeicher für den Server in GB (aktuell ${MC_RAM} GB):" "$MC_RAM" 1 "$max" || return 0
        gb=$UI_RESULT
    fi
    [[ "$gb" =~ ^[0-9]+$ ]] && (( gb >= 1 && gb <= max )) || die "Bitte einen Wert zwischen 1 und ${max} GB angeben."
    MC_RAM=$gb
    save_config
    write_units
    ok "RAM auf ${MC_RAM} GB gesetzt."
    is_active && ask_restart "Der neue Wert gilt nach einem Neustart."
    return 0
}

ask_restart() {
    if [[ -t 0 ]]; then
        ui_init
        if ui_yesno "Neustart" "$1\nJetzt neu starten?" y; then cmd_restart; fi
    else
        warn "$1 Neustart mit: sudo mcserver restart"
    fi
}

cmd_edit() {
    need_root edit
    require_installed
    local editor=${EDITOR:-}
    if [[ -z "$editor" ]]; then if command -v nano >/dev/null 2>&1; then editor="nano"; else editor="vi"; fi; fi
    "$editor" "${MC_DIR}/server.properties"
    chown "${MC_USER}:${MC_USER}" "${MC_DIR}/server.properties"
    is_active && ask_restart "Änderungen werden nach einem Neustart aktiv."
    return 0
}

cmd_apply() {
    need_root apply
    require_installed
    write_units
    ok "Dienste aus ${CONF_FILE} neu erzeugt."
}

cmd_uninstall() {
    need_root uninstall
    require_installed
    ui_init
    ui_yesno "Deinstallieren" "Minecraft-Server, Dienste und den Befehl 'mcserver' entfernen?" n || return 0
    local purge="false"
    if ui_yesno "Daten löschen?" "Auch ALLE Daten in ${MC_DIR} löschen (Welt UND Backups)?\n\nNein = Daten bleiben erhalten." n; then purge="true"; fi
    systemctl disable --now "${SERVICE}-backup.timer" >/dev/null 2>&1 || true
    systemctl disable --now "${SERVICE}.service" >/dev/null 2>&1 || true
    systemctl stop "${SERVICE}.socket" >/dev/null 2>&1 || true
    rm -f "${UNIT_DIR}/${SERVICE}.service" "${UNIT_DIR}/${SERVICE}.socket" \
          "${UNIT_DIR}/${SERVICE}-backup.service" "${UNIT_DIR}/${SERVICE}-backup.timer"
    systemctl daemon-reload
    close_firewall "$MC_PORT"
    if [[ "$purge" == "true" ]]; then
        rm -rf --one-file-system "$MC_DIR"
        userdel "$MC_USER" >/dev/null 2>&1 || true
        ok "Daten und Benutzer entfernt."
    else
        ok "Daten bleiben erhalten in ${MC_DIR}"
    fi
    rm -f "$CONF_FILE"
    rm -f "$BIN_PATH"
    ok "Deinstallation abgeschlossen. (Java-Pakete wurden nicht entfernt.)"
}

cmd_menu() {
    need_root menu "$@"
    require_installed
    ui_init
    while true; do
        load_config
        local state="gestoppt"; is_active && state="läuft"
        ui_menu "Verwaltung" "Minecraft ${MC_VERSION} · Status: ${state} · $(server_ip):${MC_PORT}" status \
            status   "Status & Spieler anzeigen" \
            start    "Server starten" \
            stop     "Server stoppen" \
            restart  "Server neu starten" \
            console  "Konsole öffnen (Befehle eingeben)" \
            logs     "Live-Log anzeigen (Strg+C zum Beenden)" \
            backup   "Backup jetzt erstellen" \
            restore  "Backup wiederherstellen" \
            update   "Minecraft-Version wechseln / aktualisieren" \
            versions "Verfügbare Versionen anzeigen" \
            ram      "Arbeitsspeicher ändern (aktuell ${MC_RAM} GB)" \
            edit     "server.properties bearbeiten" \
            uninstall "Deinstallieren" \
            quit     "Beenden" || break
        case "$UI_RESULT" in
            status)   ui_msg "Status" "$(colors_off; cmd_status | sed '/^$/d; s/^  //')" ;;
            start)    clear_ui; cmd_start || true; pause ;;
            stop)     clear_ui; cmd_stop || true; pause ;;
            restart)  clear_ui; cmd_restart || true; pause ;;
            console)  clear_ui; cmd_console || true ;;
            logs)     clear_ui; trap ':' INT; cmd_logs 60 || true; trap - INT ;;
            backup)   clear_ui; cmd_backup || true; pause ;;
            restore)  cmd_restore || true; pause ;;
            update)   cmd_update || true; pause ;;
            versions) ui_msg "Versionen" "$(colors_off; cmd_versions -n 40 | sed '1{/^$/d}; s/^  //')" ;;
            ram)      cmd_ram || true ;;
            edit)     cmd_edit || true ;;
            uninstall) cmd_uninstall || true; is_installed || return 0 ;;
            quit)     break ;;
        esac
    done
}

clear_ui()    { [[ "$UI_MODE" == "gui" ]] && clear || true; }
pause()       { [[ -t 0 ]] && read -r -p "Weiter mit [Enter] " _ || true; }

cmd_help() {
    cat <<EOF

${C_BOLD}${APP_NAME} v${APP_VERSION}${C_RESET} – Installer & Verwaltung für Debian / Ubuntu

${C_BOLD}Installation${C_RESET}
  curl -fsSL ${SELF_URL} | sudo bash
  sudo mcserver install [Optionen]

  Optionen:
    -p, --preset NAME     Schnellstart ohne Fragen: klein | standard | gross
    -v, --version VER     Minecraft-Version (z. B. 1.21.4, latest, snapshot)
    --ram GB              RAM in GB          --players N     max. Spieler
    --motd TEXT           Server-Name        --port N        Port (25565)
    --gamemode MODUS      survival|creative|adventure
    --difficulty STUFE    peaceful|easy|normal|hard
    --admin NAME          Spieler erhält OP  --whitelist     Whitelist an
    --offline-mode        Cracked-Clients erlauben
    --no-backup           keine automatischen Backups
    --dir PFAD            Installationsverzeichnis (/opt/minecraft)
    --upgrade             vorher apt upgrade ausführen
    -y, --yes             keine Rückfragen (benötigt --accept-eula)
    --accept-eula         Minecraft-EULA akzeptieren (${EULA_URL})
    --dry-run             nur Assistent, nichts installieren
    --text                Textmodus statt GUI-Dialogen

${C_BOLD}Verwaltung${C_RESET}  (sudo mcserver <befehl>)
  menu                    Verwaltungsmenü (Standard ohne Befehl)
  status                  Status, Version, Spieler, Backups
  start | stop | restart  Server steuern
  console                 interaktive Server-Konsole
  cmd "BEFEHL"            einzelnen Konsolenbefehl senden (z. B. "op Steve")
  logs [N]                Live-Log
  versions [--snapshots|--all|--full]
                          verfügbare Minecraft-Versionen live von Mojang
  update [VERSION]        Version wechseln (mit Auswahlmenü und Backup)
  backup | backups        Backup erstellen | Backups auflisten
  restore [DATEI]         Backup wiederherstellen
  ram [GB]                Arbeitsspeicher ändern
  edit                    server.properties bearbeiten
  apply                   Dienste nach Änderung von ${CONF_FILE} neu erzeugen
  uninstall               Server entfernen
  help                    diese Hilfe

${C_BOLD}Beispiele${C_RESET}
  curl -fsSL ${SELF_URL} | sudo bash -s -- --preset standard --yes --accept-eula
  sudo mcserver update latest
  sudo mcserver cmd "whitelist add Steve"

EOF
}

# ------------------------------------------------------------------------------
#  Einstieg
# ------------------------------------------------------------------------------
main() {
    # Globale Optionen
    local args=()
    while (( $# )); do
        case "$1" in
            --text|--no-gui) UI_MODE="text" ;;
            --gui)           UI_MODE="gui" ;;
            --force)         OPT_FORCE="true" ;;
            -h|--help)       args=(help) ;;
            --version-info)  echo "${APP_NAME} ${APP_VERSION}"; return 0 ;;
            *)               args+=("$1") ;;
        esac
        shift
    done
    set -- "${args[@]+"${args[@]}"}"

    local cmd=${1:-}
    case "$cmd" in
        -*|"")
            if [[ -z "$cmd" ]] && is_installed && [[ "$(script_path)" == "$BIN_PATH" ]]; then
                cmd_menu
            else
                parse_install_args "$@"; cmd_install "$@"
            fi
            return ;;
    esac
    shift
    case "$cmd" in
        install)   parse_install_args "$@"; cmd_install "$@" ;;
        menu)      cmd_menu "$@" ;;
        status)    need_root status; cmd_status ;;
        start)     need_root start; cmd_start ;;
        stop)      need_root stop; cmd_stop ;;
        restart)   need_root restart; cmd_restart ;;
        console)   need_root console; cmd_console ;;
        cmd)       need_root cmd "$@"; cmd_cmd "$@" ;;
        logs|log)  need_root logs "$@"; cmd_logs "$@" ;;
        versions)  cmd_versions "$@" ;;
        update|upgrade) cmd_update "$@" ;;
        backup)    need_root backup "$@"; cmd_backup "$@" ;;
        backups)   need_root backups; cmd_backups ;;
        restore)   need_root restore "$@"; cmd_restore "$@" ;;
        ram)       cmd_ram "$@" ;;
        edit)      cmd_edit ;;
        apply)     cmd_apply ;;
        uninstall) cmd_uninstall ;;
        help)      cmd_help ;;
        *)         err "Unbekannter Befehl: ${cmd}"; cmd_help; return 1 ;;
    esac
}

# Bei "curl … | sudo bash" ist stdin die Pipe mit dem Skript selbst – Eingaben
# kommen dann vom Terminal. Ohne Terminal wird nichts aus der Pipe gelesen.
if [[ -t 0 ]]; then
    main "$@"
elif { : </dev/tty; } 2>/dev/null; then
    main "$@" </dev/tty
elif [[ -z "$(script_path)" ]]; then
    main "$@" </dev/null
else
    main "$@"
fi
exit $?
