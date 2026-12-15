# Local tools

Helper scripts that Claude Code runs on your Mac (see `CLAUDE.md`). Nothing here sends photos or face data anywhere.

| Script | What it does |
|---|---|
| `save-photo.sh` | Copies a photo from the VisionClaude inbox to `~/Pictures/VisionClaude`. |
| `faces/faces.sh` | Local face memory: `enroll <photo> <name>`, `identify <photo>`, `forget <name>`, `list`. Only people you enroll by name. |

## Install

```bash
dest=~/.claude/channels/visionclaude
mkdir -p "$dest/faces"
cp save-photo.sh "$dest/"
cp faces/face_tool.py faces/faces.sh faces/requirements.txt "$dest/faces/"
cd "$dest/faces"
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt   # face_recognition needs cmake (brew install cmake)
```

Saved faces are stored in `~/.claude/channels/visionclaude/faces/faces.json` (mode 600). Never commit that file.
