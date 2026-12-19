#!/usr/bin/env python3
"""Stdio MCP server for Consuela desktop voice & animation assistant.

Lets any MCP-compatible AI agent (Claude Code, Codex, Antigravity, Carnivore)
make Consuela walk onto your Mac screen, perform animations, deliver spoken
notifications in her voice (with automatic cartoon speech bubbles when Mac
audio is muted), or run Home Assistant commands through her.

Run via:
  /path/to/consuela/.venv/bin/python /path/to/consuela/mcp_server.py
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import urllib.error
import urllib.request
from typing import Any, Dict

BACKEND = os.environ.get("CONSUELA_BACKEND_URL", "http://127.0.0.1:5077").rstrip("/")
START_SCRIPT = str(Path(__file__).resolve().parent / "start.sh")

CHARACTERS = ["consuela", "kerry", "spaceman", "psychonaut"]

ANIMATIONS = [
    "idle",
    "lights_on",
    "lights_off",
    "all_off",
    "climate",
    "climate_heat",
    "climate_cool",
    "lookup",
    "media",
    "no_no",
    "clean",
    "shred",
    "smoke",
]

TOOLS = [
    {
        "name": "consuela_notify",
        "description": (
            "Have Consuela walk onto the user's Mac screen and deliver a spoken notification in her "
            "deadpan cartoon housekeeper voice. If Mac system audio is muted, she automatically displays "
            "a cartoon speech bubble instead so the message is never missed."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "message": {
                    "type": "string",
                    "description": "The notification message to deliver to Mr. Adam.",
                },
                "character": {
                    "type": "string",
                    "default": "consuela",
                    "description": "Which character walks out and speaks: built-in ('consuela', 'kerry', 'spaceman' / 'psychonaut') or any installed custom .consuelachar plugin ID.",
                },
                "animation": {
                    "type": "string",
                    "enum": ANIMATIONS,
                    "default": "idle",
                    "description": (
                        "Animation the character performs while speaking: idle, lights_on (bulb off->on), "
                        "lights_off (bulb on->off), all_off (broom + unplugged cord), climate, "
                        "climate_heat (sun + flames), climate_cool (snowflakes + shiver), lookup "
                        "(magnifying glass + clipboard), media (TV remote), no_no (finger wag for "
                        "alerts/errors/refusals), clean (window wiping), shred (Kerry Shred guitar flames), "
                        "or smoke (Psychonaut looking around puffing smoke + coughing)."
                    ),
                },
                "in_character": {
                    "type": "boolean",
                    "default": True,
                    "description": "If true (default), lightly rewrites the notification into Consuela's short deadpan cadence while preserving all facts. Set false to speak the exact message verbatim.",
                },
                "show_bubble": {
                    "type": "string",
                    "enum": ["auto", "always", "never"],
                    "default": "auto",
                    "description": "'auto' (default) shows a cartoon speech bubble whenever Mac audio is muted; 'always' shows the bubble alongside voice; 'never' disables the bubble.",
                },
                "callback_id": {
                    "type": "string",
                    "description": "Optional callback_id from a Consuela-dispatched prompt; on phase='final', cancels Consuela's fallback session watcher so Adam never hears a duplicate update.",
                },
                "phase": {
                    "type": "string",
                    "enum": ["progress", "final"],
                    "default": "final",
                    "description": "Use 'progress' for an immediate 'working on it' status update before doing the task (keeps fallback watcher alive and allows a later final report); use 'final' (default) when delivering the finished answer.",
                },
            },
            "required": ["message"],
        },
    },
    {
        "name": "consuela_animate",
        "description": (
            "Have Consuela walk onto the user's Mac screen and perform an animation (without "
            "necessarily speaking), with an optional cartoon speech bubble."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "animation": {
                    "type": "string",
                    "enum": ANIMATIONS,
                    "description": "Animation to perform (e.g. 'clean' for Consuela window wiping, 'shred' for Kerry Shred shredding guitar in flames, 'smoke' for Psychonaut looking around puffing smoke + coughing, 'no_no', 'lights_on', 'lights_off', 'all_off', 'climate_heat', 'climate_cool', 'lookup', 'media').",
                },
                "character": {
                    "type": "string",
                    "default": "consuela",
                    "description": "Which character performs the animation: built-in ('consuela', 'kerry', 'spaceman' / 'psychonaut') or any installed custom .consuelachar plugin ID.",
                },
                "duration": {
                    "type": "number",
                    "default": 3.5,
                    "minimum": 0.5,
                    "maximum": 30.0,
                    "description": "How many seconds Consuela performs the animation before walking offscreen.",
                },
                "bubble_text": {
                    "type": "string",
                    "default": "",
                    "description": "Optional short text to display in a cartoon speech bubble while animating.",
                },
            },
            "required": ["animation"],
        },
    },
    {
        "name": "consuela_ask",
        "description": (
            "Send a Home Assistant command or question through Consuela. She scrubs the desktop "
            "while thinking, executes the Home Assistant action, and replies on screen with her voice "
            "and matching action animation."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "text": {
                    "type": "string",
                    "description": "Natural-language Home Assistant command or question (e.g. 'Turn off the office lamp', 'What is the upstairs thermostat set to?').",
                },
                "character": {
                    "type": "string",
                    "default": "consuela",
                    "description": "Which character handles the command: built-in ('consuela', 'kerry', 'spaceman' / 'psychonaut') or any installed custom .consuelachar plugin ID.",
                },
                "show_bubble": {
                    "type": "string",
                    "enum": ["auto", "always", "never"],
                    "default": "auto",
                    "description": "'auto' shows a cartoon speech bubble when Mac audio is muted.",
                },
            },
            "required": ["text"],
        },
    },
    {
        "name": "consuela_status",
        "description": "Check whether the Consuela backend and macOS desktop overlay app are running, plus list available animations.",
        "inputSchema": {
            "type": "object",
            "properties": {},
        },
    },
]


def _ensure_consuela_running(wait_s: float = 25.0) -> bool:
    """Auto-wake Consuela backend + /Applications/Consuela.app if asleep when an agent reports back."""
    try:
        with urllib.request.urlopen(BACKEND + "/health", timeout=2.0) as r:
            h = json.loads(r.read().decode("utf-8"))
            if h.get("ok") and h.get("overlay_clients", 0) > 0:
                return True
    except Exception:
        pass
    if os.path.isfile(START_SCRIPT):
        try:
            subprocess.Popen(
                ["/bin/bash", START_SCRIPT],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except Exception:
            return False
    deadline = time.time() + wait_s
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(BACKEND + "/health", timeout=2.0) as r:
                h = json.loads(r.read().decode("utf-8"))
                if h.get("ok") and h.get("overlay_clients", 0) > 0:
                    return True
        except Exception:
            pass
        time.sleep(0.5)
    return False


def _http_json(method: str, path: str, body: Dict[str, Any] | None = None, timeout: float = 30.0, auto_wake: bool = True) -> Dict[str, Any]:
    url = BACKEND + path
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={"Content-Type": "application/json"} if data is not None else {},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        return {"ok": False, "http_status": e.code, "error": raw[:400]}
    except Exception as e:
        if auto_wake and path != "/health" and _ensure_consuela_running():
            return _http_json(method, path, body=body, timeout=timeout, auto_wake=False)
        return {
            "ok": False,
            "error": f"Consuela backend unreachable at {BACKEND}: {e}. Start it with {START_SCRIPT}",
        }


def _handle_tool_call(name: str, args: Dict[str, Any]) -> Dict[str, Any]:
    if name == "consuela_notify":
        body = {
            "message": args.get("message", ""),
            "character": args.get("character", "consuela"),
            "animation": args.get("animation", "idle"),
            "in_character": args.get("in_character", True),
            "show_bubble": args.get("show_bubble", "auto"),
        }
        if args.get("callback_id"):
            body["callback_id"] = args["callback_id"]
        if args.get("phase"):
            body["phase"] = args["phase"]
        res = _http_json("POST", "/notify", body)
    elif name == "consuela_animate":
        ch = args.get("character", "consuela")
        anim_payload: Dict[str, Any] = {
            "character": ch,
            "duration": args.get("duration", 3.5),
            "bubble_text": args.get("bubble_text", ""),
        }
        anim = str(args.get("animation") or "").strip()
        if anim:
            anim_payload["animation"] = anim
        res = _http_json("POST", "/animate", anim_payload)
    elif name == "consuela_ask":
        res = _http_json("POST", "/ask", {
            "text": args.get("text", ""),
            "character": args.get("character", "consuela"),
            "push": True,
            "show_bubble": args.get("show_bubble", "auto"),
        })
    elif name == "consuela_status":
        res = _http_json("GET", "/health", timeout=5.0)
    else:
        return {
            "content": [{"type": "text", "text": json.dumps({"ok": False, "error": f"Unknown tool: {name}"})}],
            "isError": True,
        }

    return {
        "content": [{"type": "text", "text": json.dumps(res, indent=2)}],
        "isError": not bool(res.get("ok", False)),
    }


def _send(obj: Dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main() -> None:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception:
            continue

        req_id = msg.get("id")
        method = msg.get("method", "")
        params = msg.get("params") or {}

        # Notifications have no id -> no response
        if req_id is None:
            continue

        if method == "initialize":
            _send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "consuela", "version": "1.0.0"},
                },
            })
        elif method == "ping":
            _send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif method == "tools/list":
            _send({"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}})
        elif method == "tools/call":
            result = _handle_tool_call(params.get("name", ""), params.get("arguments") or {})
            _send({"jsonrpc": "2.0", "id": req_id, "result": result})
        else:
            _send({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Method not found: {method}"},
            })


if __name__ == "__main__":
    main()
