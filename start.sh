#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
VENV_PY="$DIR/.venv/bin/python"
TTS_BACKEND="${CONSUELA_TTS:-qwen3}"
LOG_FILE="/tmp/consuela-server.log"

# Stop any prior backend on 5077
OLD_PIDS="$(lsof -tiTCP:5077 -sTCP:LISTEN 2>/dev/null || true)"
if [[ -n "$OLD_PIDS" ]]; then
  echo "Stopping existing Consuela backend ($OLD_PIDS)..."
  kill $OLD_PIDS 2>/dev/null || true
  sleep 1
fi

# Start backend detached so it survives shell exit
"$VENV_PY" -c "
import os, subprocess
log = open('$LOG_FILE', 'ab')
cmd = ['$VENV_PY', '$DIR/server.py', '--host', '0.0.0.0', '--port', '5077', '--tts', '$TTS_BACKEND']
model = os.environ.get('CONSUELA_MODEL', '').strip()
if model:
    cmd.extend(['--model', model])
p = subprocess.Popen(
    cmd,
    cwd='$DIR',
    stdin=subprocess.DEVNULL,
    stdout=log,
    stderr=log,
    start_new_session=True,
)
print(f'Started Consuela backend PID={p.pid} (log: $LOG_FILE)')
"

# Wait for /health
for i in $(seq 1 60); do
  if curl -sf http://127.0.0.1:5077/health >/dev/null 2>&1; then
    echo "Backend healthy: $(curl -s http://127.0.0.1:5077/health)"
    break
  fi
  sleep 1
done

# Build app if missing
if [[ ! -d "$DIR/Consuela.app" ]]; then
  "$DIR/build_app.sh"
fi

# Relaunch native overlay app (wait until old instance actually exits so `open` doesn't reuse it)
OLD_APP_PIDS="$(pgrep -x Consuela 2>/dev/null || true)"
if [[ -n "$OLD_APP_PIDS" ]]; then
  kill $OLD_APP_PIDS 2>/dev/null || true
  for _ in 1 2 3 4 5; do
    pgrep -x Consuela >/dev/null 2>&1 || break
    sleep 0.2
  done
  pkill -9 -x Consuela 2>/dev/null || true
fi
APP_PATH="/Applications/Consuela.app"
if [[ ! -d "$APP_PATH" ]]; then
  APP_PATH="$DIR/Consuela.app"
fi
open -n "$APP_PATH"
echo "Launched $APP_PATH"
