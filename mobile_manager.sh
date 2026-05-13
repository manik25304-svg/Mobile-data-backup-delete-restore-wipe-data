#!/bin/bash

# ============================================
#   Mobile Data Manager v2.0
#   ADB-based Tool for Linux
# ============================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

# ---- Check ADB ----
if ! command -v adb &> /dev/null; then
    echo -e "${RED}[ERROR] ADB not installed. Run: sudo apt install adb${NC}"
    exit 1
fi

# Install bc if missing (used for size calculations)
if ! command -v bc &> /dev/null; then
    sudo apt install bc -y > /dev/null 2>&1
fi

# ============================================
#   UTILITY FUNCTIONS
# ============================================

human_readable() {
    KB=$1
    if [ -z "$KB" ] || [ "$KB" = "0" ]; then echo "Unknown"; return; fi
    if [ "$KB" -ge 1048576 ]; then
        printf "%.1f GB" "$(echo "scale=2; $KB/1048576" | bc)"
    elif [ "$KB" -ge 1024 ]; then
        printf "%.1f MB" "$(echo "scale=2; $KB/1024" | bc)"
    else
        echo "${KB} KB"
    fi
}

get_free_kb() {
    df -k "$1" 2>/dev/null | tail -1 | awk '{print $4}'
}

get_total_kb() {
    df -k "$1" 2>/dev/null | tail -1 | awk '{print $2}'
}

get_used_kb() {
    df -k "$1" 2>/dev/null | tail -1 | awk '{print $3}'
}

draw_bar() {
    USED=$1
    TOTAL=$2
    BAR_WIDTH=20
    if [ -z "$TOTAL" ] || [ "$TOTAL" = "0" ]; then echo "[--------------------]"; return; fi
    FILLED=$(( (USED * BAR_WIDTH) / TOTAL ))
    [ "$FILLED" -gt "$BAR_WIDTH" ] && FILLED=$BAR_WIDTH
    EMPTY=$(( BAR_WIDTH - FILLED ))
    BAR="["
    for ((i=0; i<FILLED; i++)); do BAR+="█"; done
    for ((i=0; i<EMPTY; i++)); do BAR+="░"; done
    BAR+="]"
    echo "$BAR"
}

# ============================================
#   DEVICE CHECK
# ============================================

check_device() {
    echo -e "${DIM}Checking connected device...${NC}"
    DEVICE=$(adb devices 2>/dev/null | grep -v "List" | grep "device$")
    if [ -z "$DEVICE" ]; then
        echo -e "${RED}[ERROR] No device found!${NC}\n"
        echo "Please make sure:"
        echo "  1. Phone is connected via USB"
        echo "  2. USB Debugging is ON in Developer Options"
        echo "  3. You tapped Allow on the RSA key popup on phone"
        exit 1
    fi
    DEVICE_MODEL=$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r')
    DEVICE_BRAND=$(adb shell getprop ro.product.brand 2>/dev/null | tr -d '\r')
    ANDROID_VER=$(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')
    echo -e "${GREEN}✔ Connected: $DEVICE_BRAND $DEVICE_MODEL  (Android $ANDROID_VER)${NC}"
}

# ============================================
#   PHONE STORAGE INFO
# ============================================

get_phone_used_kb() {
    RAW=$(adb shell df /sdcard 2>/dev/null | tail -1 | awk '{print $3}')
    NUM=$(echo "$RAW" | tr -d 'KMGBkmgb')
    SUFFIX=$(echo "$RAW" | grep -oE '[KMGkmg]' | tail -1)
    if echo "$SUFFIX" | grep -qi "M"; then
        echo $(( NUM * 1024 ))
    elif echo "$SUFFIX" | grep -qi "G"; then
        echo $(( NUM * 1048576 ))
    else
        echo "$NUM"
    fi
}

show_phone_storage() {
    echo -e "\n${CYAN}${BOLD}--- Phone Storage Info ---${NC}"
    PHONE_USED=$(get_phone_used_kb)
    PHONE_TOTAL=$(adb shell df /sdcard 2>/dev/null | tail -1 | awk '{print $2}' | tr -d 'KMGBkmgb')
    PHONE_FREE=$(adb shell df /sdcard 2>/dev/null | tail -1 | awk '{print $4}' | tr -d 'KMGBkmgb')
    BAR=$(draw_bar "$PHONE_USED" "$PHONE_TOTAL")
    echo -e "Used : $(human_readable $PHONE_USED)"
    echo -e "Free : $(human_readable $PHONE_FREE)"
    echo -e "Total: $(human_readable $PHONE_TOTAL)"
    echo -e "$BAR"
}

# ============================================
#   DRIVE PICKER
# ============================================

pick_drive() {
    echo -e "\n${CYAN}${BOLD}=== SELECT WHERE TO STORE BACKUP ===${NC}\n"

    PHONE_USED_KB=$(get_phone_used_kb)
    echo -e "${YELLOW}Estimated data to backup from phone: ~$(human_readable $PHONE_USED_KB)${NC}"
    echo -e "${DIM}(Drives with insufficient space are marked with a warning)${NC}\n"

    # Arrays to hold drive info
    DRIVE_PATHS=()
    DRIVE_LABELS=()

    # Get all mounted drives, skip virtual/system ones
    while read -r TARGET FSTYPE; do
        # Skip system/virtual filesystems
        case "$FSTYPE" in
            tmpfs|devtmpfs|sysfs|proc|cgroup*|devpts|hugetlbfs|mqueue|\
            fusectl|binfmt_misc|overlay|squashfs|efivarfs|autofs|securityfs|\
            pstore|debugfs|tracefs|configfs|ramfs) continue ;;
        esac

        # Skip system paths
        case "$TARGET" in
            /sys*|/proc*|/dev*|/run*|/snap*|/boot/efi|/boot) continue ;;
        esac

        # Get space info
        FREE_KB=$(get_free_kb "$TARGET")
        TOTAL_KB=$(get_total_kb "$TARGET")
        USED_KB=$(get_used_kb "$TARGET")

        # Skip if no valid space info
        [ -z "$FREE_KB" ] || [ -z "$TOTAL_KB" ] && continue
        [ "$TOTAL_KB" = "0" ] && continue

        FREE_HR=$(human_readable $FREE_KB)
        TOTAL_HR=$(human_readable $TOTAL_KB)
        USED_HR=$(human_readable $USED_KB)
        BAR=$(draw_bar "$USED_KB" "$TOTAL_KB")

        # Space warning
        if [ ! -z "$PHONE_USED_KB" ] && [ "$PHONE_USED_KB" -gt "0" ] && [ "$FREE_KB" -lt "$PHONE_USED_KB" ] 2>/dev/null; then
            SPACE_WARN=" ${RED}⚠  NOT ENOUGH SPACE${NC}"
        else
            SPACE_WARN=" ${GREEN}✔ Enough space${NC}"
        fi

        # Drive label
        if [ "$TARGET" = "/" ]; then
            DLABEL="Main System Drive  (/)"
        elif echo "$TARGET" | grep -q "/media"; then
            DNAME=$(basename "$TARGET")
            DLABEL="External Drive: $DNAME"
        elif echo "$TARGET" | grep -q "/mnt"; then
            DNAME=$(basename "$TARGET")
            DLABEL="Mounted Drive: $DNAME"
        elif echo "$TARGET" | grep -q "/home"; then
            DLABEL="Home Partition  (/home)"
        else
            DLABEL="Drive: $TARGET"
        fi

        DRIVE_PATHS+=("$TARGET")
        DRIVE_LABELS+=("$DLABEL")

        IDX=$(( ${#DRIVE_PATHS[@]} - 1 ))
        echo -e "  ${BOLD}[$IDX]${NC} $DLABEL"
        echo -e "       Path  : $TARGET"
        echo -e "       Used  : $USED_HR  /  Total: $TOTAL_HR"
        echo -e "       Free  : $FREE_HR   $BAR$SPACE_WARN"
        echo ""

    done < <(findmnt -rn -o TARGET,FSTYPE 2>/dev/null || \
             awk 'NR>1 {print $2, $3}' /proc/mounts 2>/dev/null)

    # Manual entry option
    MANUAL_IDX=${#DRIVE_PATHS[@]}
    DRIVE_PATHS+=("MANUAL")
    DRIVE_LABELS+=("Enter path manually")
    echo -e "  ${BOLD}[$MANUAL_IDX]${NC} Enter a custom path manually\n"

    read -p "Select drive number: " CHOICE

    # Validate input
    if ! [[ "$CHOICE" =~ ^[0-9]+$ ]] || [ "$CHOICE" -ge "${#DRIVE_PATHS[@]}" ]; then
        echo -e "${RED}Invalid selection.${NC}"
        exit 1
    fi

    SELECTED_ROOT="${DRIVE_PATHS[$CHOICE]}"

    # Manual path entry
    if [ "$SELECTED_ROOT" = "MANUAL" ]; then
        echo ""
        read -p "Enter full destination path: " MANUAL_PATH
        if [ -z "$MANUAL_PATH" ]; then
            echo -e "${RED}No path entered.${NC}"; exit 1
        fi
        SELECTED_ROOT="$MANUAL_PATH"
    fi

    # Ask for folder name
    echo ""
    read -p "Enter backup folder name [default: MobileBackup]: " FOLDER_NAME
    [ -z "$FOLDER_NAME" ] && FOLDER_NAME="MobileBackup"

    BACKUP_DIR="$SELECTED_ROOT/$FOLDER_NAME"
    echo -e "\n${GREEN}✔ Backup destination set: ${YELLOW}$BACKUP_DIR${NC}"
}

# ============================================
#   BACKUP
# ============================================

backup_data() {
    echo -e "\n${CYAN}${BOLD}=== BACKUP MODE ===${NC}"
    show_phone_storage
    pick_drive

    TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
    SAFE_MODEL=$(echo "$DEVICE_MODEL" | tr ' ' '_')
    SESSION_DIR="$BACKUP_DIR/backup_${SAFE_MODEL}_$TIMESTAMP"
    mkdir -p "$SESSION_DIR"

    if [ ! -d "$SESSION_DIR" ]; then
        echo -e "${RED}[ERROR] Could not create backup folder. Check permissions.${NC}"
        exit 1
    fi

    echo -e "\n${CYAN}Starting backup to: $SESSION_DIR${NC}\n"

    echo -e "${YELLOW}[1/2] Pulling all files from phone storage (/sdcard)...${NC}"
    adb pull /sdcard/ "$SESSION_DIR/sdcard/" 2>&1 | grep -E "pulled|skipped|error" | tail -10

    echo -e "\n${YELLOW}[2/2] Creating full ADB backup (apps + data + shared storage)...${NC}"
    echo -e "${DIM}If a popup appears on your phone, tap 'Back up my data'${NC}"
    adb backup -all -apk -shared -f "$SESSION_DIR/full_backup.ab" 2>/dev/null

    echo -e "\n${GREEN}✔ Backup complete!${NC}"
    echo -e "Location : ${YELLOW}$SESSION_DIR${NC}"
    SIZE=$(du -sh "$SESSION_DIR" 2>/dev/null | awk '{print $1}')
    echo -e "Size     : $SIZE"
}

# ============================================
#   RESTORE
# ============================================

restore_data() {
    echo -e "\n${CYAN}${BOLD}=== RESTORE MODE ===${NC}"
    pick_drive

    echo -e "\nLooking for backups in: ${YELLOW}$BACKUP_DIR${NC}\n"

    if [ ! -d "$BACKUP_DIR" ]; then
        echo -e "${RED}Folder not found: $BACKUP_DIR${NC}"
        exit 1
    fi

    BACKUPS=($(ls -d "$BACKUP_DIR"/backup_* 2>/dev/null))
    if [ ${#BACKUPS[@]} -eq 0 ]; then
        echo -e "${RED}No backups found in $BACKUP_DIR${NC}"
        exit 1
    fi

    echo "Available backups:"
    echo ""
    for i in "${!BACKUPS[@]}"; do
        SIZE=$(du -sh "${BACKUPS[$i]}" 2>/dev/null | awk '{print $1}')
        echo -e "  ${BOLD}[$i]${NC} ${BACKUPS[$i]##*/}   (Size: $SIZE)"
    done

    echo ""
    read -p "Enter backup number to restore: " CHOICE

    if ! [[ "$CHOICE" =~ ^[0-9]+$ ]] || [ "$CHOICE" -ge "${#BACKUPS[@]}" ]; then
        echo -e "${RED}Invalid choice.${NC}"; exit 1
    fi

    SELECTED="${BACKUPS[$CHOICE]}"
    echo -e "\n${YELLOW}Selected: ${SELECTED##*/}${NC}"
    echo -e "${YELLOW}NOTE: Files will be pushed to phone. Existing files will NOT be deleted.${NC}"
    read -p "Continue? (yes/no): " CONFIRM
    [ "$CONFIRM" != "yes" ] && echo "Cancelled." && exit 0

    if [ -d "$SELECTED/sdcard" ]; then
        echo -e "\n${CYAN}Pushing files to phone...${NC}"
        adb push "$SELECTED/sdcard/." /sdcard/ 2>&1 | tail -5
        echo -e "${GREEN}✔ Files restored to phone.${NC}"
    fi

    if [ -f "$SELECTED/full_backup.ab" ]; then
        echo -e "\n${CYAN}Restoring app data backup...${NC}"
        echo -e "${DIM}Accept the restore prompt on your phone if it appears${NC}"
        adb restore "$SELECTED/full_backup.ab"
        echo -e "${GREEN}✔ App data restored.${NC}"
    fi
}

# ============================================
#   WIPE / FACTORY RESET
# ============================================

wipe_device() {
    echo -e "\n${RED}${BOLD}=== FACTORY RESET (WIPE) ===${NC}"
    echo -e "${RED}WARNING: This will FACTORY RESET your phone!${NC}"
    echo -e "${RED}ALL data will be permanently erased!${NC}\n"
    echo -e "${YELLOW}Please make sure you have taken a backup first!${NC}\n"

    read -p "Type  WIPE  to confirm: " C1
    [ "$C1" != "WIPE" ] && echo "Cancelled." && exit 0

    read -p "Type  YES  to proceed: " C2
    [ "$C2" != "YES" ] && echo "Cancelled." && exit 0

    echo -e "\n${CYAN}Rebooting phone into Recovery Mode...${NC}"
    sleep 1
    adb reboot recovery

    echo -e "\n${CYAN}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}${BOLD}║       PHONE IS REBOOTING TO RECOVERY MODE        ║${NC}"
    echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "${YELLOW}Wait for your phone screen to show the Recovery Menu${NC}"
    echo -e "${YELLOW}then follow these steps:${NC}"
    echo ""
    echo -e "  ${BOLD}Step 1${NC} — Press ${BOLD}Volume Down${NC} to scroll to"
    echo -e "           ${RED}\"Wipe data/factory reset\"${NC}"
    echo ""
    echo -e "  ${BOLD}Step 2${NC} — Press ${BOLD}Power button${NC} to select it"
    echo ""
    echo -e "  ${BOLD}Step 3${NC} — Press ${BOLD}Volume Down${NC} to scroll to"
    echo -e "           ${RED}\"Yes\"${NC}  or  ${RED}\"Factory reset\"${NC}"
    echo ""
    echo -e "  ${BOLD}Step 4${NC} — Press ${BOLD}Power button${NC} to confirm"
    echo ""
    echo -e "  ${BOLD}Step 5${NC} — Wait for wipe to finish"
    echo ""
    echo -e "  ${BOLD}Step 6${NC} — Press ${BOLD}Volume Down${NC} to go to"
    echo -e "           ${GREEN}\"Reboot system now\"${NC}"
    echo ""
    echo -e "  ${BOLD}Step 7${NC} — Press ${BOLD}Power button${NC} to reboot"
    echo ""
    echo -e "${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${DIM}TIP: If you see a 'No command' screen with an Android${NC}"
    echo -e "${DIM}     logo — hold Power + Volume Up together for 3 sec${NC}"
    echo -e "${DIM}     to get to the recovery menu${NC}"
    echo -e "${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    echo -e "${GREEN}✔ Recovery reboot command sent to your phone.${NC}"
}

# ============================================
#   MAIN MENU
# ============================================

clear
echo -e "${BOLD}${CYAN}"
echo "╔══════════════════════════════════════════╗"
echo "║        Mobile Data Manager v2.0          ║"
echo "║    ADB Backup Tool — Drive Selection     ║"
echo "╚══════════════════════════════════════════╝"
echo -e "${NC}"

check_device

echo ""
echo -e "${BOLD}What would you like to do?${NC}"
echo ""
echo -e "  ${BOLD}[1]${NC}  📦  Backup phone data to PC"
echo -e "  ${BOLD}[2]${NC}  📲  Restore backup to phone"
echo -e "  ${BOLD}[3]${NC}  🗑️   Factory Reset phone (WIPE)"
echo -e "  ${BOLD}[4]${NC}  ❌  Exit"
echo ""
read -p "Enter choice (1-4): " OPT

case $OPT in
    1) backup_data ;;
    2) restore_data ;;
    3) wipe_device ;;
    4) echo "Bye!"; exit 0 ;;
    *) echo -e "${RED}Invalid option.${NC}"; exit 1 ;;
esac
