#!/bin/bash
# Renders the rooms (studio, den, garden) in every light, with every turntable, the flowers and the bear,
# then the colour LUT, then packs each room for the app (out/rooms/<room>/packed).
#
#   ./render_rooms.sh                         everything (a long night on a laptop CPU)
#   ROOMS=garden MODES=day ./render_rooms.sh  one room, one light
#   JOBS=bear_none,bear_beanie ./render_rooms.sh
#
# Costs: the base plate uses SAMPLES; the turntables, arms, lids, flowers and bears use PATCH_SAMPLES.
# The turntables stay at density 2 for the close-up; arm and lid cut-outs use SPRITE_DENSITY.
set -e
cd "$(dirname "$0")"
B=/Applications/Blender.app/Contents/MacOS/Blender
RES=${RES:-3584}
SAMPLES=${SAMPLES:-128}
PATCH_SAMPLES=${PATCH_SAMPLES:-80}
SPRITE_DENSITY=${SPRITE_DENSITY:-1.5}
ROOMS=${ROOMS:-studio garden den}
MODES=${MODES:-night golden day}
OUT_BASE=${OUT_BASE:-out/rooms}
JOBS=${JOBS:-base,tt_modern,tt_suitcase,tt_vintage,arm_modern,arm_suitcase,arm_vintage,lid_suitcase,vase_sunflower,vase_tulip,vase_lily,vase_rose,bear_none,bear_headphones,bear_beanie,bear_bowtie,bear_sunglasses}
PACK=${PACK:-1}
for room in $ROOMS; do
  OUT="$OUT_BASE/$room"
  for m in $MODES; do
    echo "== $room $m $(date +%H:%M)"
    $B -b --factory-startup --python build_scene.py -- --room "$room" --styles --mode "$m" --res "$RES" \
      --samples "$SAMPLES" --patch-samples "$PATCH_SAMPLES" --sprite-density "$SPRITE_DENSITY" --out "$OUT" --jobs "$JOBS" \
      2>&1 | grep --line-buffered -E "Error|Traceback|JOB DONE"
  done
  if [ "$PACK" = "1" ]; then
    $B -b --factory-startup --python build_scene.py -- --lut --out "$OUT" 2>&1 | grep -E "Error|Traceback|LUT"
    $B -b --factory-startup --python pack_plates.py -- "$OUT" "$OUT/packed" 2>&1 | grep -E "Error|Traceback|LUT check|PACKED" | cut -c1-120
  fi
  echo "== $room done $(date +%H:%M)"
done
