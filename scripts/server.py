#!/usr/bin/env python3
"""Tiny HTTP server backing the auto-review dashboard.

Routes:
  GET  /                       → serves index.html
  GET  /api/state              → returns state.json
  POST /api/state/remove       → removes PR key from `reviewed` AND `completed`
                                 → the next poll will re-review this PR
  POST /api/state/complete     → adds PR key to `completed` (archives card)
  POST /api/state/uncomplete   → removes PR key from `completed` (restores card)
  body for all POST: {"key": "your-org/your-repo#123"}

State mutations trigger a build-index.sh regeneration so the HTML stays in sync.
Binds to 127.0.0.1 only — never exposed off-machine.
Managed by launchd (com.autoreview.server) with KeepAlive + RunAtLoad.
"""
import json
import os
import subprocess
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

BASE = Path(os.path.expanduser("~/.claude/auto-review"))
STATE = BASE / "state.json"
INDEX = BASE / "index.html"
BUILD_INDEX = BASE / "build-index.sh"
HOST = "127.0.0.1"
PORT = 8477


def read_state():
    data = {"reviewed": [], "completed": []}
    if STATE.exists():
        try:
            loaded = json.loads(STATE.read_text())
            data["reviewed"] = list(loaded.get("reviewed", []))
            data["completed"] = list(loaded.get("completed", []))
        except json.JSONDecodeError:
            pass
    return data


def write_state(data):
    tmp = STATE.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(STATE)


def regenerate_index():
    """Regenerate index.html after a state change. Non-fatal on failure."""
    if not BUILD_INDEX.exists():
        return
    try:
        subprocess.run(
            [str(BUILD_INDEX)],
            timeout=10,
            check=False,
            capture_output=True,
        )
    except (subprocess.TimeoutExpired, OSError):
        pass


class Handler(BaseHTTPRequestHandler):
    def _send(self, status, body, ctype="application/json; charset=utf-8"):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status, data):
        self._send(status, json.dumps(data, ensure_ascii=False).encode("utf-8"))

    def do_GET(self):
        if self.path in ("/", "/index.html"):
            if INDEX.exists():
                self._send(200, INDEX.read_bytes(), "text/html; charset=utf-8")
            else:
                self._json(503, {"error": "index.html not yet generated — wait for next poll"})
        elif self.path == "/api/state":
            self._json(200, read_state())
        else:
            self._json(404, {"error": "not found"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw or b"{}")
        except json.JSONDecodeError as e:
            return self._json(400, {"error": f"bad json: {e}"})

        key = payload.get("key", "")
        if not key and self.path.startswith("/api/state/"):
            return self._json(400, {"error": "key required"})

        data = read_state()

        if self.path == "/api/state/remove":
            before_r = len(data["reviewed"])
            before_c = len(data["completed"])
            # `reviewed` is SHA-keyed (e.g. "org/repo#123@<sha>"), so strip the legacy
            # bare-PR form and every SHA-suffixed form for this PR.
            prefix = key + "@"
            data["reviewed"] = [k for k in data["reviewed"] if k != key and not k.startswith(prefix)]
            data["completed"] = [k for k in data["completed"] if k != key]
            removed = (before_r - len(data["reviewed"])) + (before_c - len(data["completed"]))
            write_state(data)
            regenerate_index()
            return self._json(200, {"ok": True, "removed": removed, "state": data})

        if self.path == "/api/state/complete":
            if key not in data["completed"]:
                data["completed"].append(key)
                write_state(data)
                regenerate_index()
            return self._json(200, {"ok": True, "state": data})

        if self.path == "/api/state/uncomplete":
            before = len(data["completed"])
            data["completed"] = [k for k in data["completed"] if k != key]
            if before != len(data["completed"]):
                write_state(data)
                regenerate_index()
            return self._json(200, {"ok": True, "state": data})

        return self._json(404, {"error": "not found"})

    def log_message(self, fmt, *args):
        # Quiet default logging; launchd writes stderr to its own log.
        return


def main():
    HTTPServer((HOST, PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
