#!/usr/bin/env bash
# Record a level being played, as a short video. The moving half of the
# look-at-the-real-game loop that capture.sh is the still half of: use it to show
# a visual or game-feel change instead of describing it.
#
#   bash godot/tools/record.sh level_01                  # 20 seconds
#   bash godot/tools/record.sh level_07 15               # 15 seconds
#   bash godot/tools/record.sh level_07 15 /tmp/before   # somewhere else
#   bash godot/tools/record.sh level_01 20 "" is         # in Icelandic
#
# Writes <outdir>/<level>.mp4 (H.264, 60 fps, 960x540, with the game's sound) and
# <outdir>/<level>.gif (480 wide, 20 fps, for pasting where video does not play).
# outdir defaults to output/recordings, or CROW_SHOT_DIR (absolute path) when
# that is set, exactly as capture.sh does.
#
# The level is played by an autopilot that presses the game's own input actions
# (see tools/record/record.gd). Seeded, on a fixed timestep, from an empty save:
# two runs of the same build play the same way, so a before/after pair differs by
# the change and not by luck.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"
LEVEL="${1:-}"
DURATION="${2:-20}"
OUT="${3:-${CROW_SHOT_DIR:-$HERE/../output/recordings}}"
# Which language to record in: en | is. Empty keeps the default.
LOCALE="${4:-}"

# These three are the film's format, and record.gd's FPS must agree with the
# first: --fixed-fps is what turns "seconds" into a frame count on both sides.
FPS=60
SIZE="960x540"
GIF_WIDTH=480
GIF_FPS=20

if [ -z "$LEVEL" ]; then
	echo "usage: bash godot/tools/record.sh <level> [seconds] [outdir] [locale]" >&2
	exit 2
fi

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/crow-record.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/frames"

# A THROWAWAY SAVE, ALWAYS. The autopilot answers maths questions correctly and
# banks coins, and all of that goes through the real managers into the real
# store. Pointed at a developer's own user dir it would rewrite their learner
# state with a robot's answers. It is also what makes a recording repeatable:
# which lessons have been seen and where the ELO sits decide what an owl asks.
export XDG_DATA_HOME="$WORK/userdata"

# --write-movie with a .png path writes one lossless frame per tick plus a .wav
# of the mix. Not the .avi it can also write: that is MJPEG, and JPEG blocks on
# pixel art are a visual change of their own in a tool for judging visual changes.
# --resolution, not a resize from script, for the reason given in capture.sh.
LOG="$WORK/godot.log"
# The scene quits itself when the film is the asked length. --quit-after is the
# backstop for when it cannot: a script that fails to parse leaves a scene with
# nothing in it, which the movie writer will happily film until the disk is full.
FRAMES="$(awk -v s="$DURATION" -v f="$FPS" 'BEGIN { printf "%d", s * f }')"
if [ "$FRAMES" -le 0 ]; then
	echo "[record] seconds must be above zero, got '$DURATION'" >&2
	exit 2
fi
set +e
xvfb-run -a --server-args="-screen 0 1600x1200x24" \
	"$GODOT" --path "$HERE" --resolution "$SIZE" --fixed-fps "$FPS" \
	--write-movie "$WORK/frames/f.png" --quit-after "$((FRAMES + FPS * 5))" \
	res://tools/record/Record.tscn -- "$LEVEL" "$DURATION" "$LOCALE" >"$LOG" 2>&1
STATUS=$?
set -e
grep -E "^\[record\]" "$LOG" || true
if [ "$STATUS" -ne 0 ] || ! ls "$WORK/frames"/f*.png >/dev/null 2>&1; then
	echo "[record] godot exited $STATUS without a film; its last words:" >&2
	tail -n 20 "$LOG" >&2
	exit 1
fi
# A recording of a game that was throwing is not evidence of anything.
if grep -q "SCRIPT ERROR" "$LOG"; then
	echo "[record] the game raised script errors while being recorded:" >&2
	grep -A3 "SCRIPT ERROR" "$LOG" | head -n 40 >&2
	exit 1
fi

AUDIO=()
if [ -s "$WORK/frames/f.wav" ]; then
	AUDIO=(-i "$WORK/frames/f.wav" -c:a aac -b:a 128k -shortest)
fi

MP4="$OUT/$LEVEL.mp4"
GIF="$OUT/$LEVEL.gif"
# Nearest-neighbour if a scale is ever needed: this is pixel art, and the default
# bicubic would soften every edge. yuv420p so the file plays everywhere.
ffmpeg -hide_banner -loglevel error -y \
	-framerate "$FPS" -i "$WORK/frames/f%08d.png" "${AUDIO[@]}" \
	-vf "scale=${SIZE/x/:}:flags=neighbor" -r "$FPS" \
	-c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p -movflags +faststart \
	"$MP4"
# One palette for the whole clip, built from the clip. 64 colours and no dither:
# the art is flat colour, and dithering a scrolling background is what makes a
# gif of this game large (4.7MB against 3MB for the same 20 seconds).
ffmpeg -hide_banner -loglevel error -y -i "$MP4" \
	-vf "fps=$GIF_FPS,scale=$GIF_WIDTH:-1:flags=area,split[a][b];[a]palettegen=max_colors=64:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
	"$GIF"

echo "[record] wrote $MP4 ($(du -h "$MP4" | cut -f1)) and $GIF ($(du -h "$GIF" | cut -f1))"
