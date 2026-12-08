#!/bin/bash
# Renders the final plates for every lighting mode, then the colour LUT.
set -e
cd "$(dirname "$0")"
B=/Applications/Blender.app/Contents/MacOS/Blender
RES=${RES:-2560}
SAMPLES=${SAMPLES:-192}
for m in night golden day; do
  echo "== $m"
  $B -b --factory-startup --python build_scene.py -- --mode $m --res $RES --samples $SAMPLES --out out/final --passes 2>&1 | grep -E "Error|Traceback|RENDERED"
done
$B -b --factory-startup --python build_scene.py -- --lut --out out/final 2>&1 | grep -E "Error|Traceback|LUT"
ls -la out/final
