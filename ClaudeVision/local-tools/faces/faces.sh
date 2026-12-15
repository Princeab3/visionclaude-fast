#!/bin/bash
# Runs face_tool.py with the virtualenv next to it (create it with: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt)
dir="$(cd "$(dirname "$0")" && pwd)"
exec "$dir/.venv/bin/python" -W ignore "$dir/face_tool.py" "$@"
