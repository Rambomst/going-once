#!/usr/bin/env bash
set -euo pipefail
umask 077
Xvfb :99 -screen 0 1440x1000x24 -nolisten tcp &
for attempt in {1..100}; do
    [[ -S /tmp/.X11-unix/X99 ]] && break
    sleep 0.1
done
[[ -S /tmp/.X11-unix/X99 ]]
fluxbox >/tmp/fluxbox.log 2>&1 &
python3 - <<'PY'
from pathlib import Path
import subprocess
password = Path('/run/secrets/worker_password').read_text().strip()
subprocess.run(['x11vnc', '-storepasswd', password[:8], '/tmp/vnc-password'], check=True, stdout=subprocess.DEVNULL)
PY
x11vnc -display :99 -rfbauth /tmp/vnc-password -forever -shared -localhost -rfbport 5900 -o /tmp/vnc.log &
websockify --web=/usr/share/novnc/ 6080 localhost:5900 >/tmp/websockify.log 2>&1 &
exec python3 worker.py
