#!/usr/bin/env bash
set -euo pipefail

TS_FOLDER="${TS_FOLDER:-/input}"
JPG_FOLDER="${JPG_FOLDER:-/output}"
FONT_PATH="${FONT_PATH:-/usr/share/fonts/truetype/Misc-Fixed-7x13.ttf}"
SHOW_NAME="Wubby"
SHOW_DIR="$TS_FOLDER/TV Shows/$SHOW_NAME"
CURRENT_SEASON="Season $(date +%y)"
SEASON_DIR="$SHOW_DIR/$CURRENT_SEASON"

RESCAN=false
STAY_ALIVE=false
for arg in "$@"; do
    [[ "$arg" == "--rescan" ]] && RESCAN=true
    [[ "$arg" == "--stay-alive" ]] && STAY_ALIVE=true
done

mkdir -p "$JPG_FOLDER/mobile" "$JPG_FOLDER/desktop"

# Serialize startup, watcher and manual passes on the shared output directory.
exec 9<"$JPG_FOLDER"
echo "[vcsi] waiting for processing lock"
flock -x 9
echo "[vcsi] $(date '+%F %T')  pass started"

# Freeze eligibility before generating anything. A recording that finishes
# mid-pass must wait for the next pass, including the Jellyfin move.
shopt -s nullglob
eligible() {
    local path=$1
    [[ -f "$path" && ! -e "${path%.mp4}.recording" ]] || return 1
    # Recorder staging names exist briefly before marker creation and after
    # marker removal. Published Twitch and Kick names use only eight hex digits.
    [[ ! ${path##*/} =~ ^(twitch|kick)-[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}\.mp4$ ]]
}

completed=()
while IFS= read -r -d '' mp4; do
    if eligible "$mp4"; then
        completed+=("$mp4")
    fi
done < <(find "$TS_FOLDER" -maxdepth 1 -name "*.mp4" -printf '%T@ %p\0' | sort -zn | cut -z -d ' ' -f 2-)

videos=("${completed[@]}")
if $RESCAN; then
    for mp4 in "$SHOW_DIR"/Season*/*.mp4; do
        if eligible "$mp4"; then
            videos+=("$mp4")
        fi
    done
fi

_purge_stale_sheets() {
    local vid_path base jpg_path sheet_dir
    for vid_path in "${videos[@]}"; do
        base="${vid_path##*/}"
        for sheet_dir in "$JPG_FOLDER/mobile" "$JPG_FOLDER/desktop"; do
            jpg_path="$sheet_dir/$base.jpg"
            if [ -f "$jpg_path" ] && [ "$vid_path" -nt "$jpg_path" ]; then
                echo "[vcsi] deleting stale sheet $jpg_path (video newer)"
                rm -v -- "$jpg_path"
            fi
        done
    done
}

_purge_stale_sheets

###############################################################################
# Step 1 – generate sheets; skip any JPEGs that still exist
###############################################################################
_generate_sheets() {
    local vid_path variant width grid
    for vid_path in "${videos[@]}"; do
      for variant in mobile desktop; do
        [[ -f "$JPG_FOLDER/$variant/${vid_path##*/}.jpg" ]] && continue
        if [ "$variant" = mobile ]; then
            width=1500
            grid=3x7
        else
            width=1800
            grid=5x6
        fi
        vcsi "$vid_path" --no-overwrite \
             -t -T sw -w "$width" -g "$grid" \
             --background-color 000000 \
             --metadata-font "$FONT_PATH" \
             --metadata-font-color ffffff \
             --metadata-font-size 12 \
             --timestamp-font "$FONT_PATH" \
             --timestamp-format "{H}:{M}:{S}" \
             --ignore-errors \
             --exclude-extensions jpg \
             -o "$JPG_FOLDER/$variant"
      done
    done
}

_generate_sheets

echo "[vcsi] $(date '+%F %T') for jellyfin pass started"

sleep 2

###############################################################################
# Step 1b – generate 16:9 poster sheets next to the .mp4 files
# Output: VOD_filename.mp4 -> VOD_filename.jpg (alongside the .mp4)
###############################################################################
_generate_posters() {
    local dir vid_path base poster_path gen_path
    for vid_path in "${videos[@]}"; do
        dir="${vid_path%/*}"
        base="$(basename "$vid_path")"        # e.g. VOD_filename.mp4
        poster_path="$dir/${base%.mp4}.jpg"   # e.g. VOD_filename.jpg
        gen_path="$dir/$base.jpg"             # e.g. VOD_filename.mp4.jpg (vcsi default)

        # Delete stale poster if video is newer
        if [ -f "$poster_path" ] && [ "$vid_path" -nt "$poster_path" ]; then
            echo "[vcsi] deleting stale poster for ${base%.mp4}.jpg (video newer)"
            rm -v "$poster_path"
        fi

        # Skip if poster already exists and is not stale
        if [ -f "$poster_path" ]; then
            continue
        fi

        # Generate poster (minimal, 16:9, no metadata/timestamps)
        vcsi "$vid_path" --no-overwrite \
          -w 3840 -g 5x3 \
          --background-color 000000 \
          --metadata-position hidden \
          --ignore-errors \
          --exclude-extensions jpg \
          -o "$dir"

        # Rename from "VOD_filename.mp4.jpg" to "VOD_filename.jpg"
        if [ -f "$gen_path" ]; then
            mv -v "$gen_path" "$poster_path"
            # Pad to exact 3840x2160 (centered, black bars top/bottom if needed)
            ffmpeg -hide_banner -y -i "$poster_path" -frames:v 1 -update 1 \
              -vf "scale=3840:-1,pad=3840:2160:(ow-iw)/2:(oh-ih)/2:black" \
              -q:v 2 \
              "$poster_path.tmp.jpg"
            mv -v "$poster_path.tmp.jpg" "$poster_path"
        fi
    done
}

_generate_posters

###############################################################################
# Step 2 – prune orphaned JPEGs (videos deleted or moved)
###############################################################################
for jpg_path in "$JPG_FOLDER/mobile"/*.jpg "$JPG_FOLDER/desktop"/*.jpg; do
    base="${jpg_path##*/}"; base="${base%.jpg}"
    # Match the exact filename in any Season folder, including historical VODs.
    season_match=( "$SHOW_DIR"/Season*/"$base" )
    [[ -f "$TS_FOLDER/$base" ]] || [[ -f "${season_match[0]:-}" ]] || { rm -v -- "$jpg_path"; }
done

###############################################################################
# Step 2b – prune orphaned 16:9 posters in $TS_FOLDER
###############################################################################
shopt -s nullglob
for jpg_path in "$TS_FOLDER"/*.jpg; do
    base="$(basename "$jpg_path" .jpg)"
    # Also keep posters whose video was renamed and moved to any Season folder
    season_match=( "$SHOW_DIR"/Season*/*"${base}.mp4" )
    [[ -f "$TS_FOLDER/$base.mp4" ]] || [[ -f "${season_match[0]:-}" ]] || { echo "[vcsi] removing orphaned poster: $jpg_path"; rm -v "$jpg_path"; }
done

###############################################################################
# Step 3 – rename and move completed VODs to current Season with Jellyfin naming
# Skips any mp4 whose .recording sentinel file still exists (still being written)
###############################################################################
mkdir -p "$SEASON_DIR"

echo "[vcsi] $(date '+%F %T') moving completed VODs to Season folders..."

# Move each completed mp4 (and its .jpg poster) from the input root to its respective Season DIR,
# sorted by modification time so multiple new VODs are numbered chronologically.
for mp4 in "${completed[@]}"; do
    eligible "$mp4" || continue
    base=$(basename "$mp4" .mp4)

    # Derive date from the file itself to ensure correct chronological sorting
    # and handle streams that cross midnight or are processed in batches.
    fyear=$(date -r "$mp4" +%y)
    fdate=$(date -r "$mp4" +%m%d)
    fseason_dir="$SHOW_DIR/Season ${fyear}"
    mkdir -p "$fseason_dir"

    # Handle multiple streams on the same day by appending a sequence number.
    # This ensures Jellyfin sorts them chronologically even if they share a date.
    # We check the destination folder for existing .mp4 files with the same date tag.
    count=$(find "$fseason_dir" -maxdepth 1 -name "* - S${fyear}E${fdate}*" -name "*.mp4" | wc -l)
    seq_str=$(printf "%02d" $((count + 1)))
    
    new_name="${SHOW_NAME} - S${fyear}E${fdate}${seq_str} - ${base}"

    mv -- "$mp4" "$fseason_dir/${new_name}.mp4"
    echo "[vcsi] moved ${base}.mp4 -> ${new_name}.mp4"
    jpg="$TS_FOLDER/${base}.jpg"
    if [ -f "$jpg" ]; then
        mv -- "$jpg" "$fseason_dir/${new_name}.jpg"
        echo "[vcsi] moved ${base}.jpg -> ${new_name}.jpg"
    fi
    for sheet_dir in "$JPG_FOLDER/mobile" "$JPG_FOLDER/desktop"; do
        sheet="$sheet_dir/${base}.mp4.jpg"
        if [ -f "$sheet" ]; then
            mv -- "$sheet" "$sheet_dir/${new_name}.mp4.jpg"
            echo "[vcsi] renamed sheet $sheet -> $sheet_dir/${new_name}.mp4.jpg"
        fi
    done
done

echo "[vcsi] $(date '+%F %T') VOD move finished"

echo "[vcsi] $(date '+%F %T')  pass finished"

exec 9<&-
if $STAY_ALIVE; then
    echo "[vcsi] Entering stay-alive mode..."
    exec sleep infinity
fi
