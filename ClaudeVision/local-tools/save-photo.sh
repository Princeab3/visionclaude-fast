#!/bin/bash
# Copy a VisionClaude inbox photo to ~/Pictures/VisionClaude.
# Usage: save-photo.sh <inbox photo path> [short description]
set -eu
inbox="$HOME/.claude/channels/visionclaude/inbox"
dest="$HOME/Pictures/VisionClaude"
src=$(/usr/bin/python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1")
case "$src" in "$inbox"/*) ;; *) echo "Refused: only photos from the VisionClaude inbox can be saved." >&2; exit 1;; esac
[ -f "$src" ] || { echo "No such photo: $src" >&2; exit 1; }
desc=$(printf '%s' "${2:-photo}" | tr -cs 'A-Za-z0-9 _-' ' ' | sed 's/^ *//;s/ *$//' | cut -c1-60)
[ -n "$desc" ] || desc=photo
ext="${src##*.}"
name="$(date '+%Y-%m-%d %H-%M-%S') $desc.$ext"
mkdir -p "$dest"
cp -n "$src" "$dest/$name"
echo "Saved: $dest/$name"
