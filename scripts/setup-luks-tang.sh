#!/usr/bin/env bash
# Copyright 2026
# license that can be found in the LICENSE file.

set -Eeuo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $*" >&2; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

die() {
    log_error "$*"
    exit 1
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

check_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        die "This script must be run as root (e.g. sudo $0)"
    fi
}

check_dependencies() {
    local -a missing=()
    local -a required_bins=(
        "lsblk"
        "parted"
        "cryptsetup"
        "mkfs.ext4"
        "blkid"
        "clevis"
        "curl"
        "systemctl"
        "findmnt"
    )

    local bin=""
    for bin in "${required_bins[@]}"; do
        if ! command -v "$bin" >/dev/null 2>&1; then
            missing+=("$bin")
        fi
    done

    if ! command -v clevis-luks-bind >/dev/null 2>&1; then
        missing+=("clevis-luks")
    fi

    if [[ "${#missing[@]}" -gt 0 ]]; then
        die "Missing required tools: ${missing[*]}. Install cryptsetup, parted, clevis, clevis-luks, clevis-systemd, and curl first."
    fi
}

prompt_input() {
    local prompt_text="$1"
    local default_val="${2:-}"
    local result=""

    if [[ -n "$default_val" ]]; then
        read -r -p "$(echo -e "${CYAN}${prompt_text}${NC} [${default_val}]: ")" result
        result="$(trim "$result")"
        if [[ -z "$result" ]]; then
            result="$default_val"
        fi
    else
        read -r -p "$(echo -e "${CYAN}${prompt_text}${NC}: ")" result
        result="$(trim "$result")"
    fi

    printf '%s' "$result"
}

prompt_secret() {
    local prompt_text="$1"
    local pass1=""
    local pass2=""

    while true; do
        read -r -s -p "$(echo -e "${CYAN}${prompt_text}${NC}: ")" pass1
        echo "" >&2
        if [[ -z "$pass1" ]]; then
            log_warn "Passphrase cannot be empty."
            continue
        fi
        read -r -s -p "$(echo -e "${CYAN}Confirm backup LUKS passphrase${NC}: ")" pass2
        echo "" >&2
        if [[ "$pass1" != "$pass2" ]]; then
            log_warn "Passphrases do not match. Try again."
            continue
        fi
        break
    done

    printf '%s' "$pass1"
}

validate_device() {
    local dev="$1"
    if [[ -z "$dev" || ! -b "$dev" ]]; then
        log_error "Device '$dev' does not exist or is not a block device."
        return 1
    fi

    local dev_type=""
    dev_type="$(lsblk -no TYPE "$dev" 2>/dev/null | head -n 1 || true)"
    if [[ "$dev_type" != "disk" ]]; then
        log_error "Target '$dev' has type '${dev_type:-unknown}', expected a whole 'disk' (e.g. /dev/nvme1n1 or /dev/sdb)."
        return 1
    fi

    local root_src=""
    local root_disk=""
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    if [[ -n "$root_src" ]]; then
        root_disk="/dev/$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 || true)"
        if [[ "$dev" == "$root_src" || "$dev" == "$root_disk" ]]; then
            log_error "Refusing to wipe '$dev' because it hosts the root filesystem (/)."
            return 1
        fi
    fi

    if lsblk -no MOUNTPOINT "$dev" 2>/dev/null | grep -q '[^[:space:]]'; then
        log_error "Device '$dev' or one of its partitions is currently mounted. Unmount everything first."
        return 1
    fi

    return 0
}

get_first_partition_path() {
    local dev="$1"
    if [[ "$dev" =~ [0-9]$ ]]; then
        printf '%sp1' "$dev"
    else
        printf '%sp1' "$dev" | sed 's/p1$/1/'
    fi
}
collect_parameters() {
    echo -e "\n${BOLD}=== Available Block Devices ===${NC}" >&2
    lsblk -d -o NAME,PATH,SIZE,MODEL,TRAN,MOUNTPOINTS >&2
    echo "" >&2

    while true; do
        TARGET_DEV="$(prompt_input "Target disk device (e.g. /dev/nvme1n1 or /dev/sdb)")"
        if validate_device "$TARGET_DEV"; then
            break
        fi
    done

    TARGET_PART="$(get_first_partition_path "$TARGET_DEV")"

    while true; do
        MAPPER_NAME="$(prompt_input "Crypttab mapper name (must be unique)" "nvme_crypt")"
        if [[ ! "$MAPPER_NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
            log_warn "Mapper name may only contain letters, digits, '_' and '-'."
            continue
        fi
        if [[ -e "/dev/mapper/${MAPPER_NAME}" ]]; then
            log_warn "Mapper '/dev/mapper/${MAPPER_NAME}' already exists."
            continue
        fi
        if [[ -f /etc/crypttab ]] && grep -Eq "^[[:space:]]*${MAPPER_NAME}[[:space:]]" /etc/crypttab; then
            log_warn "Entry '${MAPPER_NAME}' already exists in /etc/crypttab."
            continue
        fi
        break
    done

    while true; do
        MOUNT_POINT="$(prompt_input "Mount point path" "/mnt/data")"
        if [[ "$MOUNT_POINT" != /* || "$MOUNT_POINT" == "/" ]]; then
            log_warn "Mount point must be an absolute path other than '/'."
            continue
        fi
        if findmnt -rn "$MOUNT_POINT" >/dev/null 2>&1; then
            log_warn "Mount point '$MOUNT_POINT' is already mounted."
            continue
        fi
        if grep -Eq "[[:space:]]${MOUNT_POINT}[[:space:]]" /etc/fstab; then
            log_warn "Mount point '$MOUNT_POINT' already exists in /etc/fstab."
            continue
        fi
        break
    done

    while true; do
        FS_LABEL="$(prompt_input "ext4 filesystem label (max 16 chars)" "data")"
        if [[ ! "$FS_LABEL" =~ ^[a-zA-Z0-9_-]{1,16}$ ]]; then
            log_warn "Label must be 1..16 chars (letters, digits, '_' or '-')."
            continue
        fi
        break
    done

    while true; do
        TANG_URL="$(prompt_input "Tang server URL" "http://192.168.1.250:7500")"
        TANG_URL="${TANG_URL%/}"
        if [[ ! "$TANG_URL" =~ ^https?://[^[:space:]]+$ ]]; then
            log_warn "Invalid URL format. Expected http://IP:PORT"
            continue
        fi
        log_info "Checking Tang server reachability at ${TANG_URL}/adv ..."
        if ! curl -fsS --connect-timeout 5 --max-time 10 "${TANG_URL}/adv" >/dev/null; then
            log_warn "Cannot reach ${TANG_URL}/adv from this host. Check Tang service and TANG_ALLOWED_IPS."
            local retry_choice=""
            retry_choice="$(prompt_input "Enter 'r' to retry or 'c' to change URL" "r")"
            if [[ "$retry_choice" == "r" ]]; then
                continue
            fi
            continue
        fi
        log_info "Tang server responded successfully."
        break
    done

    LUKS_PASSPHRASE="$(prompt_secret "Enter backup LUKS2 passphrase (for manual recovery)")"
}

confirm_destructive_action() {
    echo -e "\n${BOLD}${RED}==================== SUMMARY & WARNING ====================${NC}" >&2
    echo -e "  Target Disk:      ${BOLD}${TARGET_DEV}${NC} (ALL DATA WILL BE ERASED!)" >&2
    echo -e "  Target Partition: ${BOLD}${TARGET_PART}${NC}" >&2
    echo -e "  Mapper Name:      ${BOLD}${MAPPER_NAME}${NC} (/dev/mapper/${MAPPER_NAME})" >&2
    echo -e "  Filesystem:       ${BOLD}ext4${NC} (label: ${FS_LABEL})" >&2
    echo -e "  Mount Point:      ${BOLD}${MOUNT_POINT}${NC}" >&2
    echo -e "  Tang Server URL:  ${BOLD}${TANG_URL}${NC}" >&2
    echo -e "${BOLD}${RED}===========================================================${NC}\n" >&2

    local confirm=""
    read -r -p "$(echo -e "${RED}Type 'YES' in capital letters to wipe ${TARGET_DEV} and continue${NC}: ")" confirm
    if [[ "$confirm" != "YES" ]]; then
        die "Aborted by user."
    fi
}

partition_and_encrypt() {
    log_info "Creating GPT partition table and primary partition on ${TARGET_DEV}..."
    parted -s "$TARGET_DEV" mklabel gpt
    parted -s "$TARGET_DEV" mkpart primary 0% 100%

    udevadm settle --timeout=10
    if [[ ! -b "$TARGET_PART" ]]; then
        die "Partition device '${TARGET_PART}' did not appear after parted."
    fi

    log_info "Initializing LUKS2 container on ${TARGET_PART}..."
    printf '%s' "$LUKS_PASSPHRASE" | cryptsetup luksFormat --batch-mode --type luks2 --key-file - "$TARGET_PART"

    log_info "Opening LUKS2 container as ${MAPPER_NAME}..."
    printf '%s' "$LUKS_PASSPHRASE" | cryptsetup open --key-file - "$TARGET_PART" "$MAPPER_NAME"

    log_info "Formatting /dev/mapper/${MAPPER_NAME} as ext4 (label: ${FS_LABEL})..."
    mkfs.ext4 -F -m 1 -L "$FS_LABEL" "/dev/mapper/${MAPPER_NAME}"

    mkdir -p "$MOUNT_POINT"
    mount "/dev/mapper/${MAPPER_NAME}" "$MOUNT_POINT"
    log_info "Mounted /dev/mapper/${MAPPER_NAME} to ${MOUNT_POINT}."
}

bind_clevis_tang() {
    log_info "Binding ${TARGET_PART} to Tang (${TANG_URL})..."
    local tang_cfg=""
    tang_cfg="$(printf '{"url":"%s"}' "$TANG_URL")"

    # -y auto-trusts the Tang advertisement key; -k - reads existing passphrase from stdin
    printf '%s' "$LUKS_PASSPHRASE" | clevis luks bind -y -k - -d "$TARGET_PART" tang "$tang_cfg"

    unset LUKS_PASSPHRASE
    log_info "Clevis binding completed successfully."
}

configure_crypttab_and_fstab() {
    local crypt_uuid=""
    local fs_uuid=""

    crypt_uuid="$(blkid -s UUID -o value "$TARGET_PART")"
    fs_uuid="$(blkid -s UUID -o value "/dev/mapper/${MAPPER_NAME}")"

    if [[ -z "$crypt_uuid" || -z "$fs_uuid" ]]; then
        die "Failed to resolve UUIDs (CRYPT_UUID='${crypt_uuid}', FS_UUID='${fs_uuid}')."
    fi

    touch /etc/crypttab
    if grep -Eq "UUID=${crypt_uuid}" /etc/crypttab; then
        log_warn "UUID=${crypt_uuid} already present in /etc/crypttab, skipping append."
    else
        printf '%s  UUID=%s  none  luks,discard,_netdev,tries=3,timeout=15s\n' \
            "$MAPPER_NAME" "$crypt_uuid" >> /etc/crypttab
        log_info "Added ${MAPPER_NAME} to /etc/crypttab."
    fi

    if grep -Eq "UUID=${fs_uuid}" /etc/fstab; then
        log_warn "UUID=${fs_uuid} already present in /etc/fstab, skipping append."
    else
        printf 'UUID=%s  %s  ext4  defaults,nofail,discard,_netdev,x-systemd.device-timeout=15s  0  2\n' \
            "$fs_uuid" "$MOUNT_POINT" >> /etc/fstab
        log_info "Added ${MOUNT_POINT} to /etc/fstab."
    fi

    log_info "Enabling systemd units..."
    systemctl enable clevis-luks-askpass.path remote-cryptsetup.target
    if systemctl list-unit-files systemd-networkd-wait-online.service >/dev/null 2>&1; then
        systemctl enable systemd-networkd-wait-online.service
    fi
    systemctl daemon-reload
}

verify_auto_unlock() {
    log_info "Running pre-reboot verification (closing and unlocking via systemd)..."
    umount "$MOUNT_POINT"
    cryptsetup close "$MAPPER_NAME"

    systemctl start remote-cryptsetup.target
    mount -a

    if ! findmnt -rn "$MOUNT_POINT" >/dev/null 2>&1; then
        die "Verification failed: ${MOUNT_POINT} did not mount automatically."
    fi

    log_info "Verification succeeded! ${MOUNT_POINT} is unlocked and mounted:"
    df -h "$MOUNT_POINT" >&2
}

main() {
    check_root
    check_dependencies
    collect_parameters
    confirm_destructive_action
    partition_and_encrypt
    bind_clevis_tang
    configure_crypttab_and_fstab
    verify_auto_unlock
    log_info "All done! You can safely reboot to verify end-to-end boot automation."
}

main "$@"
