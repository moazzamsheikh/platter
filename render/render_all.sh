#!/bin/bash
# Renders the final plates for every lighting mode, then the colour LUT, then packs them for the app.
#   base       the room (without the tonearm, which the app draws)
#   tt_modern  the turntable again at higher density, for the close-up
#   arm_modern the tonearm cut out at three angles, with its exact shadow
set -e
cd "$(dirname "$0")"
B=/Applications/Blender.app/Contents/MacOS/Blender
RES=${RES:-3584}
SAMPLES=${SAMPLES:-192}
OUT=${OUT:-out/final}
JOBS=${JOBS:-base,tt_modern,arm_modern}
MODES=${MODES:-night golden day}
for m in $MODES; do
  echo "== $m $(date +%H:%M)"
  $B -b --factory-startup --python build_scene.py -- --mode $m --res $RES --samples $SAMPLES --out $OUT --jobs $JOBS 2>&1 | grep -E "Error|Traceback|JOB DONE"
done
$B -b --factory-startup --python build_scene.py -- --lut --out $OUT 2>&1 | grep -E "Error|Traceback|LUT"
$B -b --factory-startup --python pack_plates.py -- $OUT $OUT/packed 2>&1 | grep -E "Error|Traceback|LUT check|sprite"
echo "== done $(date +%H:%M)"
