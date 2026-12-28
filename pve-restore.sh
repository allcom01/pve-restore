#!/bin/bash
umask 022

# Ensure PATH includes sbin directories (important for cron, su, or restricted SSH environments)
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

# === DEFAULT CONFIGURATION ===
PBS_STORAGE="pbs"             # Default PBS storage ID (override via config or -p / --pbs-storage)
TARGET_STORAGE="local-lvm"    # Default target storage ID (override via config or -s / --storage)
ID_OFFSET=0                   # Optional offset added to restored guest IDs (override via config or -o / --id-offset)

# Fallback CPU type if VM CPU vendor does not match the current host ("host" or "x86-64-v2-AES")
FALLBACK_CPU="host"

# 1. Include by IDs (takes precedence! Leave empty "" for all backups, or e.g. "105" / "105 108")
INCLUDE_IDS=""

# 2. Exclude by IDs (applies only when INCLUDE_IDS is empty and -m is not used)
EXCLUDE_IDS="127 128 129 130 131"

# 3. Exclude by guest name/note regex (applies only when INCLUDE_IDS is empty and -m is not used)
EXCLUDE_NAME_PATTERN="vault"

# Load system-wide local configuration override if present (before parsing CLI args)
CONFIG_FILE="/etc/pve-restore.conf"
if [ -f "$CONFIG_FILE" ]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
fi
# =====================

# === PARSE ARGUMENTS ===
BATCH_MODE=false
INTERACTIVE_MENU=false
DRY_RUN=false
CLI_IDS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -b|--batch)
            BATCH_MODE=true
            shift
            ;;
        -m|--menu)
            INTERACTIVE_MENU=true
            shift
            ;;
        -d|--dry-run)
            DRY_RUN=true
            shift
            ;;
        -p|--pbs-storage)
            if [ -n "$2" ] && [[ "$2" != -* ]]; then
                PBS_STORAGE="$2"
                shift 2
            else
                echo "Error: Option $1 requires a PBS storage name." >&2
                exit 1
            fi
            ;;
        -s|--storage)
            if [ -n "$2" ] && [[ "$2" != -* ]]; then
                TARGET_STORAGE="$2"
                shift 2
            else
                echo "Error: Option $1 requires a target storage name." >&2
                exit 1
            fi
            ;;
        -o|--id-offset)
            if [ -n "$2" ] && [[ "$2" =~ ^[0-9]+$ ]]; then
                ID_OFFSET="$2"
                shift 2
            else
                echo "Error: Option $1 requires a non-negative integer offset." >&2
                exit 1
            fi
            ;;
        -h|--help)
            echo "Usage: $0 [OPTIONS] [ID1 ID2 ...]"
            echo ""
            echo "Options:"
            echo "  -p, --pbs-storage <name> Specify PBS storage ID (default: pbs)"
            echo "  -s, --storage <name>     Specify target storage ID for restore (default: $TARGET_STORAGE)"
            echo "  -o, --id-offset <num>    Add numeric offset to restored guest IDs (default: $ID_OFFSET)"
            echo "  -m, --menu               Show interactive selection menu for backups"
            echo "  -b, --batch              Run without confirmation prompt"
            echo "  -d, --dry-run            Simulate restore workflow without making changes"
            echo "  -h, --help               Show this help message"
            exit 0
            ;;
        *)
            CLI_IDS+=("$1")
            shift
            ;;
    esac
done

if ! [[ "$ID_OFFSET" =~ ^[0-9]+$ ]]; then
    echo "Error: ID_OFFSET must be a non-negative integer (got '$ID_OFFSET')." >&2
    exit 1
fi

if [ ${#CLI_IDS[@]} -gt 0 ]; then
    INCLUDE_IDS="${CLI_IDS[*]}"
fi
# =======================

# === COLOR DEFINITIONS ===
if [ -t 1 ]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_RED='\033[1;31m'
    C_GREEN='\033[1;32m'
    C_YELLOW='\033[1;33m'
    C_BLUE='\033[1;34m'
    C_CYAN='\033[1;36m'
    C_GRAY='\033[0;90m'
else
    C_RESET=''; C_BOLD=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_CYAN=''; C_GRAY=''
fi
# =========================

# Helper: Read configured namespace from /etc/pve/storage.cfg for display purposes
get_storage_cfg_namespace() {
    local storage="$1"
    [ -r /etc/pve/storage.cfg ] || return 0
    awk -v st="$storage" '
        /^[^[:space:]]+:/ {
            in_block = ($2 == st)
        }
        in_block && /^[[:space:]]+namespace[[:space:]]+/ {
            print $2
            exit
        }
    ' /etc/pve/storage.cfg
}

# Helper: Parse VolID regardless of namespace depth
# Sets global variables: PARSED_TYPE, PARSED_ID, PARSED_DATE
parse_volid() {
    local volid="$1"
    local path="${volid#*:backup/}"
    IFS='/' read -ra parts <<< "$path"
    local len=${#parts[@]}
    
    PARSED_TYPE="${parts[$((len-3))]}"
    PARSED_ID="${parts[$((len-2))]}"
    PARSED_DATE="${parts[$((len-1))]}"
}

# Helper: Resolve guest name or PBS note for a VM or CT
get_guest_name() {
    local type="$1"
    local id="$2"
    local pbs_note="$3"
    local local_name=""

    if [ "$type" = "vm" ] && qm status "$id" >/dev/null 2>&1; then
        local_name=$(qm config "$id" 2>/dev/null | awk -F': ' '/^name:/ {print $2; exit}')
    elif [ "$type" = "ct" ] && pct status "$id" >/dev/null 2>&1; then
        local_name=$(pct config "$id" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2; exit}')
    fi

    if [ -n "$local_name" ] && [ -n "$pbs_note" ] && [ "$local_name" != "$pbs_note" ]; then
        echo "$local_name (PBS: $pbs_note)"
    elif [ -n "$local_name" ]; then
        echo "$local_name"
    elif [ -n "$pbs_note" ]; then
        echo "$pbs_note"
    else
        echo "-"
    fi
}

echo -e "${C_BLUE}${C_BOLD}====================================================${C_RESET}"
echo -e "${C_BLUE}${C_BOLD}   PROXMOX VE - AUTOMATED PBS RESTORE               ${C_RESET}"
if [ "$DRY_RUN" = true ]; then
    echo -e "${C_YELLOW}${C_BOLD}   >>> DRY-RUN MODE ACTIVE (NO CHANGES APPLIED) <<< ${C_RESET}"
fi
echo -e "${C_BLUE}${C_BOLD}====================================================${C_RESET}"

# Check if Proxmox CLI tools are available (requires root on a PVE node)
if ! command -v pvesm >/dev/null 2>&1; then
    echo -e "${C_RED}[ERROR] 'pvesm' command not found!${C_RESET}"
    echo -e "${C_YELLOW}[HINT] Please run this script as 'root' directly on a Proxmox VE node.${C_RESET}"
    exit 1
fi

# Pre-flight check: Verify target storage exists and is active before touching any guests
if ! pvesm status --storage "$TARGET_STORAGE" 2>/dev/null | awk 'NR>1 {print $3}' | grep -q "^active$"; then
    echo -e "${C_RED}[ERROR] Target storage '$TARGET_STORAGE' does not exist or is not active on this host!${C_RESET}"
    echo -e "${C_YELLOW}[HINT] Check available storages with 'pvesm status' or pass a valid storage via -s <name>.${C_RESET}"
    exit 1
fi

# Detect current Proxmox host CPU vendor
HOST_VENDOR=$(lscpu | awk -F: '/Vendor ID|Anbieterkennung/ {gsub(/^[ \t]+/, "", $2); print $2}')
CFG_NAMESPACE=$(get_storage_cfg_namespace "$PBS_STORAGE")

echo -e "${C_CYAN}[INFO]${C_RESET} Host CPU Vendor: ${C_BOLD}${HOST_VENDOR:-Unknown}${C_RESET}"
echo -e "${C_CYAN}[INFO]${C_RESET} PBS Storage: ${C_BOLD}$PBS_STORAGE${C_RESET} (Namespace: ${C_BOLD}${CFG_NAMESPACE:-Root (/)}${C_RESET})"
echo -e "${C_CYAN}[INFO]${C_RESET} Target Storage: ${C_BOLD}$TARGET_STORAGE${C_RESET}"

if [ "$ID_OFFSET" -gt 0 ]; then
    echo -e "${C_CYAN}[INFO]${C_RESET} ID Offset: ${C_BOLD}+$ID_OFFSET${C_RESET}"
fi

# Read VolID and backup note (skip columns 1 to 5; remainder is the note including spaces)
RAW_LIST=$(pvesm list "$PBS_STORAGE" --content backup | awk 'NR>1 {
    vol=$1
    $1=$2=$3=$4=$5=""
    sub(/^[ \t]+/, "", $0)
    print vol "|" $0
}')

if [ -z "$RAW_LIST" ]; then
    echo -e "${C_RED}[ERROR] No backups found on storage '$PBS_STORAGE'!${C_RESET}"
    exit 1
fi

# Apply name/note exclude filter only if INCLUDE_IDS is empty and menu (-m) is not active
if [ "$INTERACTIVE_MENU" = false ] && [ -z "$INCLUDE_IDS" ] && [ -n "$EXCLUDE_NAME_PATTERN" ]; then
    RAW_LIST=$(echo "$RAW_LIST" | grep -viE "$EXCLUDE_NAME_PATTERN")
fi

# Keep only the latest backup entry per VM/CT along with its note
LATEST_ENTRIES=$(echo "$RAW_LIST" | sort -t'|' -k1,1 | awk -F'|' '
{
    n = split($1, a, "/")
    key = ""
    for (i = 1; i < n; i++) {
        key = (key == "" ? a[i] : key "/" a[i])
    }
    latest[key] = $0
}
END {
    for (k in latest) print latest[k]
}' | sort -t'|' -k1,1)

if [ -z "$LATEST_ENTRIES" ]; then
    echo -e "${C_RED}[ERROR] No matching backups found!${C_RESET}"
    exit 1
fi

declare -a SELECTED_VOLIDS

# === MODE 1: INTERACTIVE MENU (-m) ===
if [ "$INTERACTIVE_MENU" = true ]; then
    echo -e "\n${C_CYAN}${C_BOLD}Available Backups on '$PBS_STORAGE':${C_RESET}"
    echo -e "${C_GRAY}------------------------------------------------------------------------${C_RESET}"

    declare -a MENU_VOLIDS
    idx=1
    while IFS='|' read -r volid pbs_note; do
        parse_volid "$volid"
        backup_date=$(date -d "$PARSED_DATE" "+%Y-%m-%d %H:%M" 2>/dev/null || echo "$PARSED_DATE")
        guest_name=$(get_guest_name "$PARSED_TYPE" "$PARSED_ID" "$pbs_note")

        printf "  ${C_BOLD}%2d)${C_RESET} [${C_BLUE}%-2s${C_RESET}] ID: ${C_BOLD}%-5s${C_RESET} | Name: ${C_GREEN}%-22s${C_RESET} | Date: %s\n" "$idx" "${PARSED_TYPE^^}" "$PARSED_ID" "$guest_name" "$backup_date"
        MENU_VOLIDS[$idx]="$volid"
        ((idx++))
    done <<< "$LATEST_ENTRIES"

    echo -e "${C_GRAY}------------------------------------------------------------------------${C_RESET}"
    echo -e "Enter numbers (space-separated, e.g. ${C_BOLD}1 3 4${C_RESET}) or ${C_BOLD}a${C_RESET} for all:"
    read -r -p "> " selection

    if [[ "$selection" =~ ^[aA]$ ]]; then
        SELECTED_VOLIDS=("${MENU_VOLIDS[@]}")
    else
        for num in $selection; do
            if [[ "$num" =~ ^[0-9]+$ ]] && [ -n "${MENU_VOLIDS[$num]}" ]; then
                SELECTED_VOLIDS+=("${MENU_VOLIDS[$num]}")
            else
                echo -e "${C_YELLOW}[WARN] Skipping invalid selection: $num${C_RESET}"
            fi
        done
    fi

# === MODE 2: AUTOMATIC (INCLUDE / EXCLUDE) ===
else
    if [ -n "$INCLUDE_IDS" ]; then
        echo -e "${C_CYAN}[INFO]${C_RESET} Mode: ${C_GREEN}INCLUDE${C_RESET} (Only IDs: ${C_BOLD}$INCLUDE_IDS${C_RESET})"
    else
        echo -e "${C_CYAN}[INFO]${C_RESET} Mode: ${C_YELLOW}ALL BACKUPS${C_RESET} (Excludes active)"
    fi

    while IFS='|' read -r volid pbs_note; do
        parse_volid "$volid"

        if [ -n "$INCLUDE_IDS" ]; then
            if [[ " $INCLUDE_IDS " == *" $PARSED_ID "* ]]; then
                SELECTED_VOLIDS+=("$volid")
            fi
        else
            if [[ " $EXCLUDE_IDS " == *" $PARSED_ID "* ]]; then
                echo -e "${C_YELLOW}[SKIP] Skipping $PARSED_TYPE $PARSED_ID (exclude list)${C_RESET}"
                continue
            fi
            SELECTED_VOLIDS+=("$volid")
        fi
    done <<< "$LATEST_ENTRIES"
fi

if [ ${#SELECTED_VOLIDS[@]} -eq 0 ]; then
    echo -e "${C_RED}[ERROR] No backups selected for restore!${C_RESET}"
    exit 1
fi

# === SUMMARY & CONFIRMATION ===
echo -e "\n${C_BOLD}The following ${#SELECTED_VOLIDS[@]} guest(s) will be restored (Target: $TARGET_STORAGE | Source: $PBS_STORAGE):${C_RESET}"
for volid in "${SELECTED_VOLIDS[@]}"; do
    parse_volid "$volid"
    target_id=$((PARSED_ID + ID_OFFSET))
    backup_date=$(date -d "$PARSED_DATE" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "$PARSED_DATE")
    pbs_note=$(echo "$LATEST_ENTRIES" | awk -F'|' -v v="$volid" '$1==v {print $2; exit}')
    guest_name=$(get_guest_name "$PARSED_TYPE" "$PARSED_ID" "$pbs_note")
    if [ "$target_id" != "$PARSED_ID" ]; then
        echo -e "  - ${C_BOLD}${PARSED_TYPE^^} $PARSED_ID -> $target_id${C_RESET} (${C_GREEN}$guest_name${C_RESET} | Date: $backup_date)"
    else
        echo -e "  - ${C_BOLD}${PARSED_TYPE^^} $PARSED_ID${C_RESET} (${C_GREEN}$guest_name${C_RESET} | Date: $backup_date)"
    fi
done

if [ "$DRY_RUN" = true ]; then
    echo -e "\n${C_YELLOW}[DRY-RUN]${C_RESET} Simulating restore workflow (no disk writes)..."
elif [ "$BATCH_MODE" = false ]; then
    echo ""
    read -r -p "$(echo -e "${C_YELLOW}${C_BOLD}Start restore now? [y/N]: ${C_RESET}")" confirm
    if [[ ! "$confirm" =~ ^[yY]$ ]]; then
        echo -e "${C_RED}[ABORT] Restore aborted by user.${C_RESET}"
        exit 0
    fi
else
    echo -e "\n${C_CYAN}[BATCH]${C_RESET} Starting without confirmation prompt..."
fi

echo -e "${C_GRAY}----------------------------------------------------${C_RESET}"

# === RESTORE LOOP ===
for volid in "${SELECTED_VOLIDS[@]}"; do
    parse_volid "$volid"
    type="$PARSED_TYPE"
    src_id="$PARSED_ID"
    id=$((src_id + ID_OFFSET))
    backup_date=$(date -d "$PARSED_DATE" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "$PARSED_DATE")

    echo -e "\n${C_BLUE}>>> Starting restore for ${C_BOLD}${type^^} $id${C_RESET} ${C_YELLOW}($volid)${C_RESET} ${C_CYAN}(Date: $backup_date)${C_RESET}"

    if [ "$type" = "vm" ]; then
        if [ "$DRY_RUN" = true ]; then
            if qm status "$id" 2>/dev/null | grep -q "running"; then
                echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would stop running VM $id: ${C_GRAY}qm stop $id${C_RESET}"
            fi
            echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would execute: ${C_YELLOW}qmrestore \"$volid\" \"$id\" --storage \"$TARGET_STORAGE\" --force${C_RESET}"
            echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would execute: ${C_YELLOW}qm set \"$id\" --onboot 0${C_RESET}"
            echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would eject CD-ROM media & check CPU compatibility against '${HOST_VENDOR:-Unknown}'"
            continue
        fi

        if qm status "$id" 2>/dev/null | grep -q "running"; then
            echo -e "  ${C_YELLOW}[STOP]${C_RESET} Stopping running VM $id..."
            qm stop "$id"
        fi

        if qmrestore "$volid" "$id" --storage "$TARGET_STORAGE" --force; then
            echo -e "  ${C_GREEN}[OK]${C_RESET}   Restore completed successfully."
        else
            echo -e "  ${C_RED}[ERR]${C_RESET}  Failed to restore VM $id!"
            continue
        fi

        qm set "$id" --onboot 0 >/dev/null
        echo -e "  ${C_CYAN}[CONF]${C_RESET} Autostart (onboot) disabled."

        for cdrom in $(qm config "$id" | grep "media=cdrom" | cut -d':' -f1); do
            echo -e "  ${C_YELLOW}[ISO]${C_RESET}  Ejecting media from drive ${C_BOLD}$cdrom${C_RESET}..."
            qm set "$id" --"$cdrom" none,media=cdrom >/dev/null
        done

        VM_CPU=$(qm config "$id" | awk -F': ' '/^cpu:/ {print $2}')
        if [ -n "$VM_CPU" ]; then
            if [[ "$HOST_VENDOR" == "GenuineIntel" && "$VM_CPU" =~ (EPYC|Opteron|Phenom|Athlon) ]]; then
                echo -e "  ${C_YELLOW}[CPU]${C_RESET}  Incompatible AMD CPU (${C_BOLD}$VM_CPU${C_RESET}) on Intel host -> Setting to ${C_GREEN}$FALLBACK_CPU${C_RESET}"
                qm set "$id" --cpu "$FALLBACK_CPU" >/dev/null
            elif [[ "$HOST_VENDOR" == "AuthenticAMD" && "$VM_CPU" =~ (Xeon|Core|Skylake|Broadwell|Haswell|IvyBridge|SandyBridge|Westmere|Nehalem|Penryn|Conroe|Cascadelake|Cooperlake|Icelake|SapphireRapids) ]]; then
                echo -e "  ${C_YELLOW}[CPU]${C_RESET}  Incompatible Intel CPU (${C_BOLD}$VM_CPU${C_RESET}) on AMD host -> Setting to ${C_GREEN}$FALLBACK_CPU${C_RESET}"
                qm set "$id" --cpu "$FALLBACK_CPU" >/dev/null
            fi
        fi

    elif [ "$type" = "ct" ]; then
        if [ "$DRY_RUN" = true ]; then
            if pct status "$id" >/dev/null 2>&1; then
                echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would disable protection: ${C_GRAY}pct set \"$id\" -protection 0${C_RESET}"
                if pct status "$id" 2>/dev/null | grep -q "running"; then
                    echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would stop running CT $id: ${C_GRAY}pct stop $id${C_RESET}"
                fi
            fi
            echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would execute: ${C_YELLOW}pct restore \"$id\" \"$volid\" --storage \"$TARGET_STORAGE\" --force${C_RESET}"
            echo -e "  ${C_YELLOW}[DRY-RUN]${C_RESET} Would execute: ${C_YELLOW}pct set \"$id\" -onboot 0${C_RESET} & ${C_GRAY}-protection 1${C_RESET}"
            continue
        fi

        if pct status "$id" >/dev/null 2>&1; then
            pct set "$id" -protection 0 >/dev/null 2>&1
            if pct status "$id" 2>/dev/null | grep -q "running"; then
                echo -e "  ${C_YELLOW}[STOP]${C_RESET} Stopping running container $id..."
                pct stop "$id"
            fi
        fi

        if pct restore "$id" "$volid" --storage "$TARGET_STORAGE" --force; then
            echo -e "  ${C_GREEN}[OK]${C_RESET}   Restore completed successfully."
        else
            echo -e "  ${C_RED}[ERR]${C_RESET}  Failed to restore CT $id!"
            continue
        fi

        pct set "$id" -onboot 0 >/dev/null
        pct set "$id" -protection 1 >/dev/null 2>&1
        echo -e "  ${C_CYAN}[CONF]${C_RESET} Autostart (onboot) disabled."
        echo -e "  ${C_CYAN}[PROT]${C_RESET} Protection enabled."
    else
        echo -e "  ${C_RED}[WARN]${C_RESET} Unknown guest type '$type' for $volid - skipping."
    fi
done

echo -e "\n${C_GREEN}${C_BOLD}====================================================${C_RESET}"
if [ "$DRY_RUN" = true ]; then
    echo -e "${C_YELLOW}${C_BOLD}   DRY-RUN COMPLETED (NO CHANGES APPLIED)!          ${C_RESET}"
else
    echo -e "${C_GREEN}${C_BOLD}   ALL RESTORES COMPLETED!                          ${C_RESET}"
fi
echo -e "${C_GREEN}${C_BOLD}====================================================${C_RESET}"
