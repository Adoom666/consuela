#!/usr/bin/env python3
"""Local HTTP backend + SSE push bus + live PCM audio streamer for Consuela.

Binds 0.0.0.0:5077 (kept warm in memory so LLM + HA + streaming MLX TTS run fast).
Endpoints:
  GET  /health               : liveness + connected overlay app count
  GET  /events               : SSE stream consumed by Consuela.app for MCP/agent pushes
  GET  /tts_stream/<id>      : HTTP chunked 24kHz 16-bit mono PCM stream (~0.37s TTFA)
  POST /ask                  : Home Assistant voice/text command (streams TTS or uses cache)
  POST /speak                : synthesize/stream speech directly
  POST /notify               : agent notification -> instant walk_in + streaming TTS/cache push
  POST /animate              : agent animation trigger -> push animation to Consuela.app
"""
import argparse
import json
import os
import queue
import subprocess
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional

from agent_watcher import AgentWatcher
from brain import ConsuelaBrain, DEFAULT_MODEL
from carnivore_client import CarnivoreMCPClient
from character_registry import CharacterRegistry
from config_store import ConfigStore
from ha_client import HomeAssistantClient
from tts_engine import ConsuelaTTS, SAMPLE_RATE, normalize_character

CONFIG: ConfigStore = None  # type: ignore
REGISTRY: CharacterRegistry = None  # type: ignore
HA: HomeAssistantClient = None  # type: ignore
BRAIN: ConsuelaBrain = None  # type: ignore
CARNIVORE: CarnivoreMCPClient = None  # type: ignore
WATCHER: AgentWatcher = None  # type: ignore
TTS: ConsuelaTTS = None  # type: ignore
SERVER_PORT: int = 5077
CLI_MODEL_OVERRIDE: Optional[str] = None
RELOAD_LOCK = threading.RLock()

VALID_CHARACTERS = ["consuela", "kerry", "psychonaut"]

VALID_ANIMATIONS = [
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
    "custom",
]


def _norm_char(character: Optional[str]) -> str:
    if REGISTRY is not None:
        return REGISTRY.normalize_character(character)
    return normalize_character(character)


def _valid_characters() -> List[str]:
    if REGISTRY is not None:
        return REGISTRY.list_ids()
    return list(VALID_CHARACTERS)


def reload_services(model_override: Optional[str] = None) -> Dict[str, Any]:
    """Rebuild HA, Carnivore, Brain, and Watcher live from ConfigStore + CharacterRegistry."""
    global HA, CARNIVORE, BRAIN, WATCHER
    with RELOAD_LOCK:
        settings = CONFIG.get_settings()
        ha_tok, _ = CONFIG.get_secret("ha")
        cv_tok, cv_src = CONFIG.get_secret("carnivore")
        or_tok, _ = CONFIG.get_secret("openrouter")

        ha = HomeAssistantClient(
            base_url=settings["ha_url"],
            token=ha_tok or "",
            enabled=bool(settings["ha_enabled"]),
        )
        ha_ok = False
        ha_entities = 0
        if ha.enabled:
            try:
                rows = ha.get_states(force=True)
                ha_ok = True
                ha_entities = len(rows)
            except Exception as exc:
                print(f"[HA] Pre-warm failed (continuing): {exc}", flush=True)

        carnivore = CarnivoreMCPClient(
            url=settings["carnivore_url"],
            token=cv_tok or "",
            project=settings["carnivore_project"],
            profile=settings["carnivore_profile"],
            enabled=bool(settings["carnivore_enabled"]),
            registry=REGISTRY,
            keychain_service=cv_src,
            auto_keychain=False,
            character_agents=settings.get("character_agents") or {},
        )
        if carnivore.enabled and cv_tok:
            try:
                carnivore.warm()
            except Exception as exc:
                print(f"[CARNIVORE] Warm failed (continuing): {exc}", flush=True)

        eff_model = (model_override or settings.get("openrouter_model") or DEFAULT_MODEL).strip()
        brain = ConsuelaBrain(
            ha=ha,
            model=eff_model,
            carnivore=carnivore,
            registry=REGISTRY,
            openrouter_key=or_tok or "",
            auto_keychain=False,
        )

        if WATCHER is None:
            WATCHER = AgentWatcher(
                carnivore=carnivore,
                summarize_fn=brain.summarize_agent_update,
                notify_fn=lambda msg, ch, anim, in_char: deliver_notification(
                    message=msg, character=ch, animation=anim, in_character=in_char
                ),
                notify_port=SERVER_PORT,
            )
        else:
            WATCHER.carnivore = carnivore
            WATCHER._summarize = brain.summarize_agent_update

        brain.watcher = WATCHER
        HA = ha
        CARNIVORE = carnivore
        BRAIN = brain
        if TTS is not None:
            TTS.set_registry(REGISTRY)

        c_st = CARNIVORE.status()
        return {
            "ha_enabled": bool(ha.enabled),
            "ha_ok": ha_ok,
            "ha_entities": ha_entities,
            "carnivore_enabled": bool(carnivore.enabled),
            "carnivore_ok": bool(c_st.get("connected")),
            "carnivore_tools": int(c_st.get("tool_count") or 0),
        }


class EventBus:
    def __init__(self):
        self._lock = threading.Lock()
        self._subs: List[queue.Queue] = []

    def subscribe(self) -> queue.Queue:
        q: queue.Queue = queue.Queue(maxsize=32)
        with self._lock:
            self._subs.append(q)
        return q

    def unsubscribe(self, q: queue.Queue) -> None:
        with self._lock:
            if q in self._subs:
                self._subs.remove(q)

    def count(self) -> int:
        with self._lock:
            return len(self._subs)

    def publish(self, event: Dict[str, Any]) -> int:
        delivered = 0
        with self._lock:
            subs = list(self._subs)
        for q in subs:
            try:
                q.put_nowait(event)
                delivered += 1
            except queue.Full:
                pass
        return delivered


class StreamRegistry:
    """Starts Qwen3-TTS streaming immediately on a producer thread so audio is already
    cooking before Consuela.app connects to GET /tts_stream/<id>."""
    def __init__(self):
        self._lock = threading.Lock()
        self._streams: Dict[str, queue.Queue] = {}

    def start(self, text: str, character: str = "consuela") -> str:
        sid = uuid.uuid4().hex[:12]
        q: queue.Queue = queue.Queue(maxsize=64)
        with self._lock:
            self._streams[sid] = q

        def produce():
            try:
                for pcm in TTS.synthesize_stream(text, character=character):
                    q.put(pcm)
            except Exception as e:
                print(f"[TTS_STREAM_ERR] {sid}: {e}", flush=True)
            finally:
                q.put(None)  # EOF sentinel

        threading.Thread(target=produce, name=f"tts-{sid}", daemon=True).start()
        return sid

    def pop(self, sid: str) -> Optional[queue.Queue]:
        with self._lock:
            return self._streams.pop(sid, None)


BUS = EventBus()
STREAMS = StreamRegistry()


def _prepare_audio(text: str, character: str = "consuela", allow_stream: bool = True) -> Dict[str, Any]:
    """Return either a cached file path (0ms!) or a live streaming PCM URL (~0.37s TTFA)."""
    ch = _norm_char(character)
    cached = TTS.cached_path(text, ch)
    if cached:
        return {"audio_path": cached, "stream_url": "", "cached": True, "tts_ms": 0}
    if allow_stream and TTS.supports_streaming():
        sid = STREAMS.start(text, character=ch)
        return {
            "audio_path": "",
            "stream_url": f"http://127.0.0.1:{SERVER_PORT}/tts_stream/{sid}",
            "cached": False,
            "tts_ms": 0,
        }
    audio_path, tts_ms = TTS.synthesize(text, character=ch)
    return {"audio_path": audio_path, "stream_url": "", "cached": False, "tts_ms": tts_ms}


def ensure_overlay_awake(wait_s: float = 5.0) -> int:
    """If /Applications/Consuela.app isn't connected to SSE yet, launch it so the character pops out on screen."""
    if BUS.count() > 0:
        return BUS.count()
    app_path = "/Applications/Consuela.app"
    if not os.path.isdir(app_path):
        app_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "Consuela.app")
    if os.path.isdir(app_path):
        try:
            subprocess.Popen(["open", app_path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            pass
    deadline = time.time() + wait_s
    while time.time() < deadline:
        if BUS.count() > 0:
            return BUS.count()
        time.sleep(0.2)
    return BUS.count()


def deliver_notification(
    message: str,
    character: str = "consuela",
    animation: str = "idle",
    show_bubble: str = "auto",
    in_character: bool = True,
    callback_id: Optional[str] = None,
    phase: str = "final",
) -> Dict[str, Any]:
    """Push a spoken notification onto the desktop overlay (used by POST /notify and AgentWatcher)."""
    ch = _norm_char(character)
    anim = animation if animation in VALID_ANIMATIONS else "idle"
    eff_phase = "progress" if str(phase or "final").strip().lower() == "progress" else "final"
    if callback_id and eff_phase != "progress" and WATCHER is not None:
        if not WATCHER.mark_reported(callback_id, source="direct"):
            print(f"[NOTIFY] Deduped callback_id={callback_id} (already reported)", flush=True)
            return {
                "ok": True,
                "deduped": True,
                "callback_id": callback_id,
                "phase": eff_phase,
                "character": ch,
                "delivered": 0,
            }
    t0 = time.time()
    ensure_overlay_awake(wait_s=5.0)
    # Start walking character out IMMEDIATELY so shuffle hides LLM/TTS latency!
    BUS.publish({"type": "walk_in", "character": ch})
    say = BRAIN.rewrite_notification(message, character=ch) if in_character else message
    aud = _prepare_audio(say, character=ch, allow_stream=True)
    delivered = BUS.publish({
        "type": "speak",
        "character": ch,
        "text": say,
        "audio_path": aud["audio_path"],
        "stream_url": aud["stream_url"],
        "animation": anim,
        "show_bubble": show_bubble,
    })
    total_ms = int((time.time() - t0) * 1000)
    print(f"[NOTIFY] char={ch} cb={callback_id or '-'} phase={eff_phase} say={say!r} anim={anim} stream={bool(aud['stream_url'])} cached={aud['cached']} delivered={delivered} dispatch_ms={total_ms}", flush=True)
    return {
        "ok": True,
        "character": ch,
        "say": say,
        "animation": anim,
        "audio_path": aud["audio_path"],
        "stream_url": aud["stream_url"],
        "cached": aud["cached"],
        "show_bubble": show_bubble,
        "callback_id": callback_id,
        "phase": eff_phase,
        "delivered": delivered,
        "dispatch_ms": total_ms,
    }


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send(self, code: int, obj: dict):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        print(f"[HTTP] {self.address_string()} {fmt % args}", flush=True)

    def do_GET(self):
        if self.path == "/health":
            c_st = CARNIVORE.status() if CARNIVORE is not None else {"connected": False}
            self._send(200, {
                "ok": True,
                "tts_backend": TTS.backend,
                "streaming_tts": TTS.supports_streaming(),
                "model": BRAIN.model,
                "overlay_clients": BUS.count(),
                "characters": _valid_characters(),
                "animations": VALID_ANIMATIONS,
                "ha": {
                    "enabled": bool(HA.enabled) if HA is not None else False,
                    "url": HA.base_url if HA is not None else "",
                },
                "carnivore_mcp": c_st,
                "voice_agents": CARNIVORE.voice_agents_status() if (CARNIVORE is not None and c_st.get("connected")) else {},
                "pending_callbacks": WATCHER.active_jobs() if WATCHER is not None else [],
            })
            return

        if self.path == "/config":
            self._send(200, {"ok": True, "config": CONFIG.get_public_config()})
            return

        if self.path == "/characters":
            REGISTRY.reload()
            self._send(200, {
                "ok": True,
                "plugins_dir": str(REGISTRY.plugins_dir),
                "characters": REGISTRY.list_manifests(),
            })
            return

        if self.path == "/carnivore/agents":
            if CARNIVORE is None:
                self._send(200, {"ok": False, "error": "Carnivore client not initialized", "companies": []})
                return
            self._send(200, CARNIVORE.list_agent_hierarchy())
            return

        if self.path.startswith("/tts_stream/"):
            sid = self.path.split("/tts_stream/", 1)[1].strip()
            q = STREAMS.pop(sid)
            if q is None:
                self._send(404, {"ok": False, "error": "stream not found"})
                return
            self.send_response(200)
            self.send_header("Content-Type", f"audio/pcm; rate={SAMPLE_RATE}; channels=1; bits=16")
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            try:
                while True:
                    chunk = q.get(timeout=30.0)
                    if chunk is None:
                        break
                    if chunk:
                        self.wfile.write(f"{len(chunk):x}\r\n".encode("ascii") + chunk + b"\r\n")
                        self.wfile.flush()
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError, queue.Empty):
                pass
            return

        if self.path == "/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            q = BUS.subscribe()
            print(f"[SSE] Overlay connected (clients={BUS.count()})", flush=True)
            try:
                self.wfile.write(b": connected\n\n")
                self.wfile.flush()
                while True:
                    try:
                        ev = q.get(timeout=20.0)
                        frame = f"data: {json.dumps(ev)}\n\n".encode("utf-8")
                        self.wfile.write(frame)
                        self.wfile.flush()
                    except queue.Empty:
                        self.wfile.write(b": keepalive\n\n")
                        self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            finally:
                BUS.unsubscribe(q)
                print(f"[SSE] Overlay disconnected (clients={BUS.count()})", flush=True)
            return

        self._send(404, {"ok": False, "error": "not found"})

    def do_POST(self):
        ln = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(ln) if ln > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8"))
        except Exception:
            self._send(400, {"ok": False, "error": "invalid json"})
            return

        if self.path == "/config":
            try:
                cfg = CONFIG.update(payload)
                status = reload_services()
                BUS.publish({"type": "config_changed"})
                self._send(200, {"ok": True, "config": cfg, **status})
            except Exception as e:
                print(f"[CONFIG_ERR] {type(e).__name__}: {e}", flush=True)
                self._send(400, {"ok": False, "error": str(e)})
            return

        if self.path == "/config/test-ha":
            settings = CONFIG.get_settings()
            raw_url = payload["ha_url"] if "ha_url" in payload and payload["ha_url"] is not None else settings.get("ha_url")
            url = str(raw_url or "").strip()
            tok = str(payload.get("ha_token") or "").strip()
            if not tok:
                saved_tok, _ = CONFIG.get_secret("ha")
                tok = saved_tok or ""
            res = HomeAssistantClient.test_connection(url, tok)
            self._send(200, res)
            return

        if self.path == "/config/test-carnivore":
            settings = CONFIG.get_settings()
            raw_url = (
                payload["carnivore_url"]
                if "carnivore_url" in payload and payload["carnivore_url"] is not None
                else settings.get("carnivore_url")
            )
            url = str(raw_url or "").strip()
            tok = str(payload.get("carnivore_token") or "").strip()
            if not tok:
                saved_tok, _ = CONFIG.get_secret("carnivore")
                tok = saved_tok or ""
            res = CarnivoreMCPClient.test_connection(url, tok)
            self._send(200, res)
            return

        if self.path == "/config/carnivore-agents":
            settings = CONFIG.get_settings()
            raw_url = (
                payload["carnivore_url"]
                if "carnivore_url" in payload and payload["carnivore_url"] is not None
                else settings.get("carnivore_url")
            )
            url = str(raw_url or "").strip()
            tok = str(payload.get("carnivore_token") or "").strip()
            if not tok:
                saved_tok, _ = CONFIG.get_secret("carnivore")
                tok = saved_tok or ""
            self._send(200, CarnivoreMCPClient.fetch_agent_hierarchy(url, tok))
            return

        if self.path == "/carnivore/agents/create":
            raw_cid = str(payload.get("character_id") or "").strip()
            project = str(payload.get("project") or "").strip()
            name = str(payload.get("name") or "").strip()
            launch_profile = str(payload.get("launch_profile") or "").strip()
            if not raw_cid:
                self._send(400, {"ok": False, "error": "character_id is required"})
                return
            if not project:
                self._send(400, {"ok": False, "error": "project is required"})
                return
            char_id = _norm_char(raw_cid)
            if (
                raw_cid.lower() not in _valid_characters()
                and char_id == "consuela"
                and raw_cid.lower() not in ("consuela", "housekeeper", "maid")
            ):
                self._send(400, {"ok": False, "error": f"Unknown character_id: {raw_cid}"})
                return
            if not name:
                manifest = REGISTRY.get_character(char_id) if REGISTRY is not None else {}
                name = str(manifest.get("name") or char_id.title()).strip()
            if CARNIVORE is None:
                self._send(400, {"ok": False, "error": "Carnivore client not initialized"})
                return
            res = CARNIVORE.create_and_pin_agent(project=project, name=name, launch_profile=launch_profile)
            if not res.get("ok"):
                self._send(400, res)
                return
            if res.get("status") == "pending_create":
                self._send(200, res)
                return
            agent = res.get("agent") or {}
            sid = str(agent.get("session_id") or "").strip()
            if not sid:
                self._send(400, {"ok": False, "error": "Carnivore session_create did not return a session_id"})
                return
            pin_obj = {
                k: str(agent.get(k) or "").strip()
                for k in ("session_id", "label", "project", "company", "agent_type", "tmux_session")
                if str(agent.get(k) or "").strip()
            }
            cfg = CONFIG.update({"character_agents": {char_id: pin_obj}})
            reload_services(model_override=CLI_MODEL_OVERRIDE)
            BUS.publish({"type": "config_changed"})
            self._send(200, {
                "ok": True,
                "character_id": char_id,
                "pinned": pin_obj,
                "character_agents": cfg.get("character_agents") or {},
                "agent": agent,
            })
            return

        if self.path == "/characters/import":
            src_path = (payload.get("path") or "").strip()
            try:
                res = REGISTRY.import_plugin(src_path)
                BUS.publish({"type": "characters_changed"})
                self._send(200, res)
            except Exception as e:
                self._send(400, {"ok": False, "error": str(e)})
            return

        if self.path == "/characters/export":
            cid = (payload.get("character_id") or "").strip()
            dest_path = (payload.get("dest_path") or "").strip()
            try:
                res = REGISTRY.export_plugin(cid, dest_path)
                self._send(200, res)
            except Exception as e:
                self._send(400, {"ok": False, "error": str(e)})
            return

        if self.path == "/characters/template":
            name = (payload.get("name") or "").strip()
            wake_word = (payload.get("wake_word") or "").strip()
            try:
                res = REGISTRY.create_template(name=name, wake_word=wake_word)
                BUS.publish({"type": "characters_changed"})
                self._send(200, res)
            except Exception as e:
                self._send(400, {"ok": False, "error": str(e)})
            return

        if self.path == "/characters/delete":
            cid = (payload.get("character_id") or "").strip()
            try:
                res = REGISTRY.delete_plugin(cid)
                BUS.publish({"type": "characters_changed"})
                self._send(200, res)
            except Exception as e:
                self._send(400, {"ok": False, "error": str(e)})
            return

        if self.path == "/ask":
            user_text = (payload.get("text") or "").strip()
            character = _norm_char(payload.get("character"))
            push = bool(payload.get("push", False))
            allow_stream = bool(payload.get("stream", True))
            show_bubble = str(payload.get("show_bubble") or "auto")
            if not user_text:
                self._send(400, {"ok": False, "error": "empty text"})
                return
            t0 = time.time()
            try:
                if push:
                    BUS.publish({"type": "thinking", "character": character})
                say, actions, timings, animation = BRAIN.ask(user_text, character=character)
                aud = _prepare_audio(say, character=character, allow_stream=allow_stream)
                timings["tts_ms"] = aud["tts_ms"]
                timings["cached"] = aud["cached"]
                timings["streaming"] = bool(aud["stream_url"])
                timings["total_ms"] = int((time.time() - t0) * 1000)
                print(f"[ASK] char={character} user={user_text!r} -> say={say!r} anim={animation} stream={bool(aud['stream_url'])} cached={aud['cached']} {timings}", flush=True)
                delivered = 0
                if push:
                    delivered = BUS.publish({
                        "type": "speak",
                        "character": character,
                        "text": say,
                        "audio_path": aud["audio_path"],
                        "stream_url": aud["stream_url"],
                        "animation": animation,
                        "show_bubble": show_bubble,
                    })
                self._send(200, {
                    "ok": True,
                    "character": character,
                    "say": say,
                    "animation": animation,
                    "audio_path": aud["audio_path"],
                    "stream_url": aud["stream_url"],
                    "cached": aud["cached"],
                    "actions": actions,
                    "delivered": delivered,
                    "timings": timings,
                })
            except Exception as e:
                print(f"[ASK_ERR] {e}", flush=True)
                self._send(500, {"ok": False, "error": str(e)})
            return

        if self.path == "/speak":
            text = (payload.get("text") or "").strip()
            character = _norm_char(payload.get("character"))
            animation = (payload.get("animation") or "idle").strip()
            allow_stream = bool(payload.get("stream", False))
            if not text:
                self._send(400, {"ok": False, "error": "empty text"})
                return
            aud = _prepare_audio(text, character=character, allow_stream=allow_stream)
            self._send(200, {
                "ok": True,
                "character": character,
                "text": text,
                "audio_path": aud["audio_path"],
                "stream_url": aud["stream_url"],
                "cached": aud["cached"],
                "animation": animation,
                "tts_ms": aud["tts_ms"],
            })
            return

        if self.path == "/notify":
            message = (payload.get("message") or payload.get("text") or "").strip()
            if not message:
                self._send(400, {"ok": False, "error": "empty message"})
                return
            character = _norm_char(payload.get("character"))
            animation = (payload.get("animation") or "idle").strip()
            in_character = bool(payload.get("in_character", True))
            show_bubble = str(payload.get("show_bubble") or "auto")
            callback_id = (payload.get("callback_id") or "").strip() or None
            phase = (payload.get("phase") or "final").strip().lower()
            try:
                res = deliver_notification(
                    message=message,
                    character=character,
                    animation=animation,
                    show_bubble=show_bubble,
                    in_character=in_character,
                    callback_id=callback_id,
                    phase=phase,
                )
                self._send(200, res)
            except Exception as e:
                print(f"[NOTIFY_ERR] {e}", flush=True)
                self._send(500, {"ok": False, "error": str(e)})
            return

        if self.path == "/animate":
            character = _norm_char(payload.get("character"))
            manifest = REGISTRY.get_character(character) if REGISTRY is not None else {}
            default_anim = (
                str(manifest.get("thinking_mode") or "").strip()
                or {"kerry": "shred", "psychonaut": "smoke"}.get(character, "clean")
            )
            animation = (payload.get("animation") or default_anim).strip()
            if animation not in VALID_ANIMATIONS:
                self._send(400, {"ok": False, "error": f"Unknown animation '{animation}'. Valid: {VALID_ANIMATIONS}"})
                return
            duration = float(payload.get("duration") or 3.5)
            duration = max(0.5, min(30.0, duration))
            bubble_text = (payload.get("bubble_text") or payload.get("text") or "").strip()
            ensure_overlay_awake(wait_s=5.0)
            delivered = BUS.publish({
                "type": "animate",
                "character": character,
                "animation": animation,
                "duration": duration,
                "text": bubble_text,
            })
            print(f"[ANIMATE] char={character} anim={animation} dur={duration}s bubble={bubble_text!r} delivered={delivered}", flush=True)
            self._send(200, {
                "ok": True,
                "character": character,
                "animation": animation,
                "duration": duration,
                "bubble_text": bubble_text,
                "delivered": delivered,
            })
            return

        self._send(404, {"ok": False, "error": "not found"})


def main():
    global CONFIG, REGISTRY, TTS, SERVER_PORT, CLI_MODEL_OVERRIDE
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=5077)
    ap.add_argument("--tts", default=os.environ.get("CONSUELA_TTS", "qwen3"), choices=["qwen3", "chatterbox", "elevenlabs"])
    ap.add_argument("--model", default=os.environ.get("CONSUELA_MODEL") or None)
    args = ap.parse_args()
    SERVER_PORT = args.port
    CLI_MODEL_OVERRIDE = args.model

    CONFIG = ConfigStore()
    REGISTRY = CharacterRegistry()
    reload_services(model_override=CLI_MODEL_OVERRIDE)
    TTS = ConsuelaTTS(backend=args.tts, registry=REGISTRY)

    srv = ThreadingHTTPServer((args.host, args.port), Handler)
    c_st = CARNIVORE.status()
    print(
        f"[CONSUELA] Backend listening on http://{args.host}:{args.port} "
        f"(model={BRAIN.model}, tts={args.tts}, streaming={TTS.supports_streaming()}, "
        f"ha_enabled={HA.enabled}, carnivore_mcp={c_st['connected']}/{c_st['tool_count']} tools, "
        f"characters={len(REGISTRY.list_ids())})",
        flush=True,
    )
    srv.serve_forever()


if __name__ == "__main__":
    main()
