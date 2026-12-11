#!/bin/zsh
# backsync.sh

# Tool for restoring corrupt backup files by reading corrupt_files.txt,
# replacing the dir, and copying the files from known good backup
# back to primary location.
# Restores files logged as "Corrupt file", "CRC mismatch" or "Read error".
# Recommend running check_corrupt_files.sh after running this script.

# Paths relative to this script, matching check_corrupt_files.sh
SCRIPT_DIR="${0:A:h}"
CRC32MOD="$SCRIPT_DIR/crc32mod"
CORRUPT_FILES_LOG="$SCRIPT_DIR/corrupt_files.txt"
LOG_FILE="$SCRIPT_DIR/backsync_log.txt"
PRIMARY_DIR=""
BACKUP_DIR=""

DRY_RUN_FLAG=0
while [[ "$#" -gt 0 ]]; do
  case $1 in
    --primary-dir) PRIMARY_DIR="$2"; shift ;;
    --backup-dir) BACKUP_DIR="$2"; shift ;;
    --dry-run) DRY_RUN_FLAG=1 ;;
    --help)
      echo "Usage: $0 --primary-dir <directory> --backup-dir <directory> [--dry-run] [--help]"
      echo "  --primary-dir  Primary directory where files will be restored to."
      echo "  --backup-dir   Backup directory where files will be restored from."
      echo "  --dry-run      Show what files will be restored without actually restoring them."
      echo "  --help         Display this help message."
      exit 0
      ;;
    *)
      echo "Unknown parameter passed: $1"
      echo "Use --help for usage information."
      exit 1
      ;;
  esac
  shift
done

if [[ -z "$PRIMARY_DIR" || -z "$BACKUP_DIR" ]]; then
    echo "Error: --primary-dir and --backup-dir are required."
    echo "Use --help for usage information."
    exit 1
fi
# Compare paths without trailing slashes
PRIMARY_DIR="${PRIMARY_DIR%/}"
BACKUP_DIR="${BACKUP_DIR%/}"

if [[ ! -d "$BACKUP_DIR" ]]; then
    echo "Error: Backup directory $BACKUP_DIR does not exist."
    exit 1
fi

if [[ ! -f "$CORRUPT_FILES_LOG" ]]; then
    echo "Error: No log file found. Cannot undo."
    exit 1
fi

timestamp() {
  date '+%Y-%m-%d %H:%M:%S'
}

if [[ $DRY_RUN_FLAG -eq 1 ]]; then
    echo "\n$(timestamp) - Running in dry-run mode. No files will be restored" | tee -a "$LOG_FILE"
fi

# For every logged file in CORRUPT_FILES_LOG, copy the file from backup to primary
tail -r "$CORRUPT_FILES_LOG" | while IFS= read -r LINE; do
    case "$LINE" in
        *" - Corrupt file: "*) REASON="corrupt";  PRIMARY_FILE="${LINE#* - Corrupt file: }" ;;
        *" - CRC mismatch: "*) REASON="mismatch"; PRIMARY_FILE="${LINE#* - CRC mismatch: }" ;;
        *" - Read error: "*)   REASON="read";     PRIMARY_FILE="${LINE#* - Read error: }" ;;
        *) continue ;;
    esac

    # Swap the directory prefix literally (no regex, so ".", "&" etc. in paths are safe)
    if [[ "$PRIMARY_FILE" != "$PRIMARY_DIR"/* ]]; then
        echo "$(timestamp) - Warning: $PRIMARY_FILE is not under $PRIMARY_DIR. Skipping." | tee -a "$LOG_FILE"
        continue
    fi
    BACKUP_FILE="${BACKUP_DIR}${PRIMARY_FILE#"$PRIMARY_DIR"}"

    if [[ ! -f "$BACKUP_FILE" ]]; then
        echo "$(timestamp) - Warning: File $BACKUP_FILE does not exist. Skipping." | tee -a "$LOG_FILE"
        continue
    fi

    # For a checksum mismatch, only restore a backup copy that matches the stored checksum,
    # so a backup with the same damage never overwrites the primary file.
    if [[ "$REASON" == "mismatch" ]]; then
        STORED_CRC=$(tr -d '\r\n' < "${PRIMARY_FILE}.crc32.txt" 2>/dev/null)
        BACKUP_CRC=$("$CRC32MOD" "$BACKUP_FILE" 2>/dev/null)
        if [[ -z "$BACKUP_CRC" || "$BACKUP_CRC" != "${STORED_CRC:l}" ]]; then
            echo "$(timestamp) - Warning: Backup $BACKUP_FILE does not match the stored checksum either. Skipping." | tee -a "$LOG_FILE"
            continue
        fi
    fi

    if [[ $DRY_RUN_FLAG -eq 1 ]]; then
        echo "$(timestamp) - Would restore: $BACKUP_FILE -> $PRIMARY_FILE" | tee -a "$LOG_FILE"
    elif cp -p "$BACKUP_FILE" "$PRIMARY_FILE"; then
        echo "$(timestamp) - Restored: $BACKUP_FILE -> $PRIMARY_FILE" | tee -a "$LOG_FILE"
    else
        echo "$(timestamp) - Error: Could not copy $BACKUP_FILE -> $PRIMARY_FILE" | tee -a "$LOG_FILE"
    fi
done

exit 0
