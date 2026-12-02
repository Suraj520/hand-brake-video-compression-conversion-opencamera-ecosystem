#!/usr/bin/env bash

set -euo pipefail

INPUT_DIR=""
OUTPUT_DIR=""
TARGET_MB=45

while getopts "i:o:s:" opt; do
    case "$opt" in
        i) INPUT_DIR="$OPTARG" ;;
        o) OUTPUT_DIR="$OPTARG" ;;
        s) TARGET_MB="$OPTARG" ;;
        *)
            echo "Usage: $0 -i <input_dir> -o <output_dir> [-s target_MB]"
            exit 1
            ;;
    esac
done

if [[ -z "$INPUT_DIR" || ! -d "$INPUT_DIR" || -z "$OUTPUT_DIR" ]]; then
    echo "Error: Both -i <input_dir> and -o <output_dir> must be valid directories."
    exit 1
fi

for cmd in HandBrakeCLI ffprobe awk find stdbuf; do
    command -v "$cmd" >/dev/null || {
        echo "Missing dependency: $cmd"
        exit 1
    }
done

INPUT_DIR="$(cd "$INPUT_DIR" && pwd)"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

mapfile -d $'\0' VIDEO_FILES < <(find "$INPUT_DIR" -type f \( \
    -iname "*.mp4" -o -iname "*.mkv" -o -iname "*.avi" -o \
    -iname "*.mov" -o -iname "*.wmv" -o -iname "*.flv" -o \
    -iname "*.webm" -o -iname "*.m4v" -o -iname "*.ts" -o \
    -iname "*.mpg" -o -iname "*.mpeg" -o -iname "*.3gp" \
\) -print0 | sort -z)

TOTAL_FILES=${#VIDEO_FILES[@]}

if (( TOTAL_FILES == 0 )); then
    echo "No video files found in '$INPUT_DIR'."
    exit 0
fi

echo "Found $TOTAL_FILES video(s) to process."
echo "Target size: ~${TARGET_MB} MB (Range: 30-60 MB) | Engine: HandBrakeCLI (x265 2-Pass)"
echo "========================================================================="

CURRENT_INDEX=0

get_duration() {
    local file="$1"
    local dur
    dur=$(ffprobe -v error -show_entries format=duration \
        -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null | head -n 1 || true)

    if [[ -z "$dur" || "$dur" == "N/A" ]]; then
        dur=$(ffprobe -v error -select_streams v:0 -show_entries stream=duration \
            -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null | head -n 1 || true)
    fi

    if [[ -z "$dur" || "$dur" == "N/A" ]]; then
        echo "0"
    else
        echo "$dur"
    fi
}

for INPUT_FILE in "${VIDEO_FILES[@]}"; do
    CURRENT_INDEX=$((CURRENT_INDEX + 1))

    REL_PATH="${INPUT_FILE#"$INPUT_DIR"/}"
    REL_DIR="$(dirname "$REL_PATH")"
    FILENAME="$(basename "$INPUT_FILE")"
    BASENAME="${FILENAME%.*}"

    DEST_DIR="$OUTPUT_DIR"
    [[ "$REL_DIR" != "." ]] && DEST_DIR="$OUTPUT_DIR/$REL_DIR"
    mkdir -p "$DEST_DIR"

    OUTPUT_FILE="$DEST_DIR/${BASENAME}.mp4"

    echo ""
    echo "[$CURRENT_INDEX/$TOTAL_FILES] Processing: $REL_PATH"

    if [[ -f "$OUTPUT_FILE" ]]; then
        echo "  -> Skipping (already exists: $OUTPUT_FILE)"
        continue
    fi

    DURATION=$(get_duration "$INPUT_FILE")

    if ! awk -v d="$DURATION" 'BEGIN { exit !(d > 0) }'; then
        echo "  -> Error: Could not read duration. Skipping."
        continue
    fi

    TOTAL_BITRATE=$(awk -v size="$TARGET_MB" -v dur="$DURATION" \
        'BEGIN { printf "%.0f", (size * 8192 / dur) * 0.96 }')

    if (( TOTAL_BITRATE < 180 )); then
        MAX_HEIGHT=144
        AUDIO_BITRATE=48
    elif (( TOTAL_BITRATE < 320 )); then
        MAX_HEIGHT=240
        AUDIO_BITRATE=64
    else
        MAX_HEIGHT=360
        AUDIO_BITRATE=96
    fi

    VIDEO_BITRATE=$((TOTAL_BITRATE - AUDIO_BITRATE))
    if (( VIDEO_BITRATE < 80 )); then
        VIDEO_BITRATE=80
    fi

    echo "  -> Duration: ${DURATION%.*}s | Target: ${MAX_HEIGHT}p | Video: ${VIDEO_BITRATE} kbps | Audio: ${AUDIO_BITRATE} kbps"

    HandBrakeCLI \
        -i "$INPUT_FILE" \
        -o "$OUTPUT_FILE" \
        -f av_mp4 \
        --optimize \
        -e x265 \
        --encoder-preset slow \
        --encoder-profile main \
        -b "$VIDEO_BITRATE" \
        --two-pass \
        --turbo \
        --maxHeight "$MAX_HEIGHT" \
        --keep-display-aspect \
        -E av_aac \
        -B "$AUDIO_BITRATE" \
        --mixdown stereo \
        2>&1 | tr '\r' '\n' | stdbuf -oL awk -v cur="$CURRENT_INDEX" -v tot="$TOTAL_FILES" '
        /Encoding: task/ {
            pass = "?"
            if (match($0, /task [0-9]+ of [0-9]+/)) {
                pass = substr($0, RSTART+5, RLENGTH-5)
            }
            pct = 0
            if (match($0, /[0-9]+\.[0-9]+ %/)) {
                pct = substr($0, RSTART, RLENGTH-2) + 0
            }
            eta = "calculating..."
            if (match($0, /ETA [0-9hmd]+/)) {
                eta = substr($0, RSTART+4, RLENGTH-4)
            }

            filled = int(pct / 2.5)
            if (filled > 40) filled = 40
            bar = ""
            for (i = 0; i < filled; i++) bar = bar "#"
            for (i = filled; i < 40; i++) bar = bar "-"

            printf "\r  [File %d/%d | Pass %s] [%s] %5.1f%% | ETA: %-10s", cur, tot, pass, bar, pct, eta
            fflush()
        }
        END {
            printf "\r  [File %d/%d | Done    ] [########################################] 100.0%% | Complete        \n", cur, tot
        }'

    if [[ -f "$OUTPUT_FILE" ]]; then
        FINAL_SIZE=$(du -h "$OUTPUT_FILE" | cut -f1)
        echo "  -> Saved: $OUTPUT_FILE ($FINAL_SIZE)"
    else
        echo "  -> Error: Failed to encode $REL_PATH"
    fi
done

echo ""
echo "========================================================================="
echo "Batch compression complete! All files saved to: $OUTPUT_DIR"
