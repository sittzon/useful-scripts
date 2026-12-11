#!/bin/zsh
# check_corrupt_files.sh
#
# Tool for verifying file integrity for images, videos and audio.
# Uses ImageMagick (images) and ffmpeg (videos, fully decoded) for file verification.
# Calculates and stores CRC checksum for files that passes verification.

# Paths relative to this script, so it works from any working directory
SCRIPT_DIR="${0:A:h}"
CRC32MOD="$SCRIPT_DIR/crc32mod"

# Config
IMAGE_EXTENSIONS=("jpg" "jpeg" "png" "webp" "heic")
VIDEO_EXTENSIONS=("mp4" "mov" "mpg" "avi" "mkv" "flv" "wmv" "webm" "mts")

# Parse command-line arguments
TARGET_DIR=""
OUTPUT_FILE="$SCRIPT_DIR/corrupt_files.txt"
NO_VERIFY_FLAG=0
QUICK_VIDEO_FLAG=0
CORRUPT_FILES_FOUND=0
VERBOSE_FLAG=0
while [[ "$#" -gt 0 ]]; do
  case $1 in
    --dir) TARGET_DIR="$2"; shift ;;
    --no-verify) NO_VERIFY_FLAG=1 ;;
    --quick-video) QUICK_VIDEO_FLAG=1 ;;
    --verbose) VERBOSE_FLAG=1 ;;
    --help)
      echo "Usage: $0 --dir <directory> [--no-verify] [--quick-video] [--verbose] [--help]"
      echo "  --dir          Specify the directory containing images to check."
      echo "  --verbose      Echo crc matches and creation of crc files."
      echo "  --no-verify    Disables crc verification of files that have a corresponding crc file."
      echo "  --quick-video  Only check video headers with ffprobe instead of decoding the whole"
      echo "                 video. Much faster, but misses damage in the middle of a file."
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

# Check if the directory is provided
if [ -z "$TARGET_DIR" ]; then
  echo "Error: --dir option is required."
  echo "Use --help for usage information."
  exit 1
fi

# Check if the directory exists
if [ ! -d "$TARGET_DIR" ]; then
  echo "Error: Directory $TARGET_DIR does not exist."
  exit 1
fi

# Never fall back to another checksum tool: cksum uses a different algorithm and
# output format, so every stored checksum would mismatch.
if [ ! -x "$CRC32MOD" ]; then
  echo "Error: $CRC32MOD not found or not executable."
  exit 1
fi

# Clear the output file if it exists
truncate -s 0 "$OUTPUT_FILE"

echo "Checking image and video files in $TARGET_DIR  for corruption..."

timestamp() {
  date '+%Y-%m-%d %H:%M:%S'
}

# Print the CRC-32 checksum of a file (8 lowercase hex digits).
# Fails without output if the file could not be read completely.
# BUG WITH CRC32: https://unix.stackexchange.com/questions/481141/why-does-crc32-say-some-of-my-files-are-bad
# Replaced with modified crc32mod
calculate_crc() {
  local crc
  crc=$("$CRC32MOD" "$1" 2>/dev/null) || return 1
  [[ "$crc" =~ '^[0-9a-f]{8}$' ]] || return 1
  print -r -- "$crc"
}

# Write via a temp file and rename, so an interrupted run never leaves an empty crc file
write_crc_file() {
  local crc_file="$1" crc="$2"
  local tmp_file="${crc_file}.tmp.$$"
  print -r -- "$crc" > "$tmp_file" && mv -f "$tmp_file" "$crc_file"
}

# Check that a file decodes. Images with ImageMagick, videos with ffmpeg.
verify_media() {
  local file="$1"
  local fileext="${file##*.}"
  if (( ${VIDEO_EXTENSIONS[(Ie)${fileext:l}]} )); then
    if [[ "$QUICK_VIDEO_FLAG" -eq 1 ]]; then
      ffprobe -v error -i "$file" </dev/null >/dev/null 2>&1
      return
    fi
    # Decode every stream. ffprobe alone only reads the headers.
    # Messages from the null muxer ("[null @ ...]", e.g. non monotonically increasing dts)
    # are timestamp quirks of healthy files; anything else is a demux or decode error.
    local errors ffmpeg_status
    errors=$(ffmpeg -nostdin -v error -i "$file" -f null - 2>&1 >/dev/null)
    ffmpeg_status=$?
    errors=$(print -r -- "$errors" | grep -vE '^\[(out#[0-9]+/)?null @')
    [[ "$ffmpeg_status" -eq 0 && -z "$errors" ]]
  else
    identify -regard-warnings -verbose "$file" </dev/null >/dev/null 2>&1
  fi
}

# Find arguments. The name tests are grouped so -type f applies to all of them
# (otherwise a directory named e.g. "Trip.mov" is treated as a file).
find_args=("$TARGET_DIR" -type f "(")
for EXTENSION in "${IMAGE_EXTENSIONS[@]}" "${VIDEO_EXTENSIONS[@]}"; do
  find_args+=(-iname "*.${EXTENSION}" -o)
done
find_args[-1]=")"
if [[ "$VERBOSE_FLAG" -eq 1 ]]; then
  echo "find_command: find ${(q)find_args[@]}"
fi

# Find all image and video files in the directory and its subdirectories.
# NUL-separated so any file name is handled. The last part of a zsh pipeline runs in
# this shell, so CORRUPT_FILES_FOUND is still set after the loop.
current_dir=""
find "${find_args[@]}" -print0 | sort -z | while IFS= read -r -d '' file; do

  dir=$(dirname "$file")
  if [[ "$current_dir" != "$dir" ]]; then
    current_dir="$dir"
    echo "$(timestamp) - Verifying directory: $current_dir"
  fi

  crc_file="${file}.crc32.txt"
  stored_crc=""
  if [ -f "$crc_file" ]; then
    stored_crc=$(tr -d '\r\n' < "$crc_file") # Handle potential line endings
    stored_crc="${stored_crc:l}"
  fi

  # If a valid corresponding crc file is found, then verify
  if [[ -f "$crc_file" && "$stored_crc" =~ '^[0-9a-f]{8}$' ]]; then
    if [ $NO_VERIFY_FLAG -eq 0 ]; then
      # Perform CRC check
      if ! calculated_crc=$(calculate_crc "$file"); then
        echo "$(timestamp) - Read error: $file" | tee -a "$OUTPUT_FILE"
        CORRUPT_FILES_FOUND=1
      elif [ "$calculated_crc" != "$stored_crc" ]; then
        echo "$(timestamp) - CRC mismatch: $file" | tee -a "$OUTPUT_FILE"
        CORRUPT_FILES_FOUND=1
      elif [[ "$VERBOSE_FLAG" -eq 1 ]]; then
        echo "$(timestamp) - CRC match: $file"
      fi
    fi
  # Else (no crc file, or an empty/invalid one), verify the file and compute its crc
  else
    if [ -f "$crc_file" ]; then
      echo "$(timestamp) - Invalid crc file, verifying file again: $crc_file"
    elif [[ "$VERBOSE_FLAG" -eq 1 ]]; then
      echo "$(timestamp) - Verifying file: $file"
    fi
    if ! verify_media "$file"; then
      echo "$(timestamp) - Corrupt file: $file" | tee -a "$OUTPUT_FILE"
      CORRUPT_FILES_FOUND=1
    elif ! calculated_crc=$(calculate_crc "$file"); then
      echo "$(timestamp) - Read error: $file" | tee -a "$OUTPUT_FILE"
      CORRUPT_FILES_FOUND=1
    else
      # If no errors found, create (or replace the invalid) .crc file
      write_crc_file "$crc_file" "$calculated_crc"
      if [[ "$VERBOSE_FLAG" -eq 1 ]]; then
        echo "$(timestamp) - Created crc file: $crc_file"
      fi
    fi
  fi

done

# Provide feedback to the user
if [ $CORRUPT_FILES_FOUND -eq 1 ]; then
  echo "Corrupt files found. Check $OUTPUT_FILE for details."
  echo "Tip: Use backsync.sh to restore corrupt files from backup."
  exit 1
fi

echo "No corrupt files found."
exit 0
