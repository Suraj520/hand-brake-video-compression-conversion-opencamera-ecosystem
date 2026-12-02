
#!/usr/bin/env bash

set -euo pipefail

INPUT=""
TARGET_MB=90
OUTPUT=""

while getopts "i:o:s:" opt; do
    case "$opt" in
        i) INPUT="$OPTARG" ;;
        o) OUTPUT="$OPTARG" ;;
        s) TARGET_MB="$OPTARG" ;;
        *)
            echo "Usage: $0 -i input.mp4 [-o output.mp4] [-s target_MB]"
            exit 1
            ;;
    esac
done

if [[ -z "$INPUT" || ! -f "$INPUT" ]]; then
    echo "Error: Invalid input. Use -i input.mp4"
    exit 1
fi

for cmd in ffmpeg ffprobe awk; do
    command -v "$cmd" >/dev/null || {
        echo "Missing dependency: $cmd"
        exit 1
    }
done

OUTPUT="${OUTPUT:-${INPUT%.*}_compressed.mp4}"

DURATION=$(ffprobe -v error \
    -show_entries format=duration \
    -of default=noprint_wrappers=1:nokey=1 "$INPUT")

TOTAL_BITRATE=$(awk -v size="$TARGET_MB" -v duration="$DURATION" \
    'BEGIN { printf "%.0f", (size * 8 * 1000 / duration) * 0.95 }')

AUDIO_BITRATE=96
VIDEO_BITRATE=$((TOTAL_BITRATE - AUDIO_BITRATE))

if (( VIDEO_BITRATE < 100 )); then
    echo "Error: Target size too small for video duration."
    exit 1
fi

PASSLOG=$(mktemp -u)
trap 'rm -f "${PASSLOG}"*' EXIT

format_time() {
    local seconds=$1
    printf "%02d:%02d:%02d" \
        $((seconds / 3600)) \
        $(((seconds % 3600) / 60)) \
        $((seconds % 60))
}

run_pass() {
    local PASS=$1
    local LABEL=$2
    local LAST_PERCENT=-1

    echo ""
    echo "$LABEL"

    ffmpeg -y -hide_banner -loglevel error \
        -i "$INPUT" \
        -c:v libx265 \
        -b:v "${VIDEO_BITRATE}k" \
        -preset medium \
        -x265-params "pass=${PASS}:stats=${PASSLOG}" \
        $([[ "$PASS" == "1" ]] && echo "-an -f null /dev/null" || echo "-c:a aac -b:a ${AUDIO_BITRATE}k -movflags +faststart") \
        "$([[ "$PASS" == "1" ]] && echo "/dev/null" || echo "$OUTPUT")" \
        -progress pipe:1 2>/dev/null |
    while IFS='=' read -r key value; do
        if [[ "$key" == "out_time_us" ]]; then
            CURRENT=$((value / 1000000))
            PERCENT=$(awk -v c="$CURRENT" -v d="$DURATION" \
                'BEGIN { p=int(c/d*100); if(p>100)p=100; print p }')

            if (( PERCENT != LAST_PERCENT )); then
                LAST_PERCENT=$PERCENT
                FILLED=$((PERCENT / 2))
                EMPTY=$((50 - FILLED))

                BAR=$(printf "%${FILLED}s" | tr ' ' '#')
                SPACE=$(printf "%${EMPTY}s" | tr ' ' '-')

                ELAPSED=$CURRENT
                REMAINING=0

                if (( CURRENT > 0 && PERCENT > 0 )); then
                    REMAINING=$(awk -v e="$ELAPSED" -v p="$PERCENT" \
                        'BEGIN { printf "%.0f", e*(100-p)/p }')
                fi

                printf "\r[%s%s] %3d%% | Elapsed: %s | Remaining: %s" \
                    "$BAR" "$SPACE" "$PERCENT" \
                    "$(format_time "$ELAPSED")" \
                    "$(format_time "$REMAINING")"
            fi
        fi

        if [[ "$key" == "progress" && "$value" == "end" ]]; then
            FILLED=50
            BAR=$(printf "%${FILLED}s" | tr ' ' '#')
            printf "\r[%s] 100%% | Complete                         \n" "$BAR"
        fi
    done
}

echo "Input:         $INPUT"
echo "Output:        $OUTPUT"
echo "Target size:   ${TARGET_MB} MB"
echo "Video bitrate: ${VIDEO_BITRATE} kbps"

run_pass 1 "Pass 1/2: Analyzing video..."
run_pass 2 "Pass 2/2: Encoding video..."

echo ""
echo "Compression completed!"
echo "Output file: $OUTPUT"
du -h "$OUTPUT"
