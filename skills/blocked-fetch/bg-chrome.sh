#!/bin/bash
# Start (or reuse) a real Google Chrome that never shows a window or takes focus, and print its CDP port.
# Usage: bg-chrome.sh [profile] [port]    then: agent-browser --cdp <port> open 'URL'
# Why this shape (tested 2026-12-03): Chrome grabs focus whenever it opens a normal window, `open -g -j` alone
# doesn't stop that, and macOS pulls --window-position=-3000,-3000 back onto a screen. --no-startup-window starts
# it windowless, and CDP Target.createTarget {background, minimized} makes the one window without activating it.
set -euo pipefail
PROFILE=${1:-default}; PORT=${2:-9339}
DIR="$HOME/.cache/blocked-fetch/profiles/$PROFILE"
up() { curl -s -m 1 "localhost:$PORT/json/version" >/dev/null; }

if ! up; then
  mkdir -p "$DIR"
  open -g -j -n -a "Google Chrome" --args --user-data-dir="$DIR" --remote-debugging-port="$PORT" \
    --no-first-run --no-default-browser-check --no-startup-window \
    --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --window-size=1280,900
  for _ in $(seq 100); do up && break; sleep 0.1; done
  up || { echo "bg-chrome: Chrome did not start on port $PORT" >&2; exit 1; }
fi

if ! curl -s "localhost:$PORT/json/list" | grep -q '"type": "page"'; then
  uv run -q --with websockets python -I - "$PORT" <<'EOF'
import asyncio, json, sys, urllib.request, websockets
port = sys.argv[1]
async def main():
    ws = json.load(urllib.request.urlopen(f"http://localhost:{port}/json/version"))["webSocketDebuggerUrl"]
    async with websockets.connect(ws) as c:
        await c.send(json.dumps({"id": 1, "method": "Target.createTarget", "params": {
            "url": "about:blank", "background": True, "newWindow": True, "windowState": "minimized"}}))
        assert "result" in json.loads(await c.recv()), "createTarget failed"
asyncio.run(main())
EOF
fi

PID=$(pgrep -o -f -- "--remote-debugging-port=$PORT" || true)
[ -n "$PID" ] && osascript -e "tell application \"System Events\" to set visible of (first process whose unix id is $PID) to false" >/dev/null 2>&1 || true
echo "$PORT"
