#!/bin/bash
# app.sh <scene dir> <name> <poster frame>: a smaller copy of a clip for the app's own What's New page, bundled as
# library-whats-new-<name>.mp4 and .jpg.
set -e; d="$1"; out="$(dirname "$0")/../../../../Mac/Resources/Library/Art/library-whats-new-$2"
ffmpeg -v error -y -framerate 30 -i "$d/frames/%04d.png" -vf scale=1280:-2 -an -c:v libx264 -pix_fmt yuv420p -crf 24 -preset slow -movflags +faststart "$out.mp4"
ffmpeg -v error -y -i "$d/frames/$3.png" -vf scale=1280:-2 -frames:v 1 -update 1 -q:v 4 "$out.jpg"
ls -la "$out.mp4" "$out.jpg"
