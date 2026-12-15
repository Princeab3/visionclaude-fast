#!/bin/bash
set -eu
cd "$(dirname "$0")"
umask 077
dir="$HOME/Library/Application Support/OpenVisionConnector"
mkdir -p "$dir"
if /usr/bin/curl -fsS http://127.0.0.1:8787/health >/dev/null 2>&1; then
  echo "Port 8787 is already in use. Stop the previous test first."
  exit 1
fi
cp bridge.py "$dir/bridge.py"
: > "$dir/tunnel.log"
/bin/launchctl submit -l local.openvision.testbridge -e "$dir/server.log" -- /usr/bin/python3 "$dir/bridge.py"
for attempt in {1..15}; do
  if /usr/bin/curl -fsS http://127.0.0.1:8787/health 2>/dev/null | grep -q OpenVision; then break; fi
  sleep 1
done
/usr/bin/curl -fsS http://127.0.0.1:8787/health | grep -q OpenVision
/bin/launchctl submit -l local.openvision.testtunnel -e "$dir/tunnel.log" -- /opt/homebrew/bin/cloudflared tunnel --no-autoupdate --url http://127.0.0.1:8787
/bin/launchctl submit -l local.openvision.testtimeout -- /bin/bash -c 'sleep 7200; /bin/launchctl remove local.openvision.testtunnel; /bin/launchctl remove local.openvision.testbridge'
for attempt in {1..30}; do
  url=$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$dir/tunnel.log" | head -1)
  if [[ -n "$url" ]]; then
    echo "VisionClaude tunnel: $url"
    echo "Grok Bot connector: $url/mcp"
    echo "Paste $url into VisionClaude → Settings → Existing Grok Bot."
    echo "Test ends in two hours or at logout."
    exit 0
  fi
  sleep 1
done
echo "Check $dir/tunnel.log"
exit 1
