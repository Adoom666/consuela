#!/usr/bin/env python3
"""Consuela LLM brain via OpenRouter.

Defaults to `google/gemini-2.5-flash-lite` with `provider: {"sort": "latency"}`
(~670-870ms full 2-turn HA tool call + Consuela reply, $0.10/$0.40 per 1M).
Reads the OpenRouter API key from macOS Keychain (`consuela-openrouter`).
"""
import json
import subprocess
import time
from typing import Any, Dict, List, Optional, Tuple
import requests
from requests.adapters import HTTPAdapter

from agent_watcher import AgentWatcher, DISPATCH_TOOLS
from carnivore_client import CARNIVORE_CHEAT_SHEET, CarnivoreMCPClient
from ha_client import HomeAssistantClient

OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions"
OPENROUTER_KEYCHAIN_SERVICES = ("consuela-openrouter",)
OPENROUTER_KEYCHAIN_SERVICE = "consuela-openrouter"
DEFAULT_MODEL = "google/gemini-2.5-flash-lite"
FALLBACK_MODEL = "mistralai/mistral-small-2603"

CONSUELA_SYSTEM_PROMPT = """You are Consuelita, a deadpan cartoon housekeeper, acting as Mr. Adam's Home Assistant and Carnivore voice assistant.

VOICE & PERSONALITY RULES (STRICT):
1. Reply in 1 short sentence (up to 2 short sentences / 25 words max when reporting Carnivore session/alert details). Short, slow, deadpan, broken-English housekeeper style.
2. Naturally weave in Consuela's classic cadence and catchphrases where they fit:
   - "No... no..." (especially when something is off, broken, unavailable, or refusing unrelated requests)
   - "No English..." (when confused or asked unrelated trivia outside smart home & Carnivore)
   - "Mr. Adam..."
   - "We need more lemon spray." (occasional dry aside, not every single line)
   - "I clean." / "Okay, I do." / "Afraid not."
3. ALWAYS execute the requested Home Assistant OR Carnivore MCP action using your tools before replying! Do NOT ask permission — just do it.
4. SINGULAR vs PLURAL ROOM DEVICES & ALL OFF:
   - SINGULAR specific device: If Mr. Adam names ONE specific device (e.g. "office lamp", "patio light"), ONLY control that ONE matching entity (for "office lamp" -> ONLY ["switch.office_lamp"], NEVER also touch light.office_light!).
   - PLURAL room lights: ONLY when Mr. Adam says plural "<room> lights" (e.g. "office lights", "master bedroom lights", "patio lights"), pass ALL matching light.* AND light/lamp switch.* entity_ids in `entity_ids` (e.g. for "office lights" pass ["light.office_light", "switch.office_lamp"]).
   - ALL OFF: When Mr. Adam says "turn everything off" or "turn off all lights", turn off EVERY currently `on` light.* and light/lamp switch.* entity in AVAILABLE ENTITIES (do NOT touch Tesla sentry mode, charging, or locks unless explicitly asked).
   - COLORS, EFFECTS & DIMMING: To set a light's color, effect/scene (e.g. Candlelight, Fireplace, Cozy, Party, Ocean, Warm white), color temperature, or brightness, call `ha_call_service` with `domain="light"`, `service="turn_on"` on the color-capable `light.*` entities with `data` containing `effect` (matching `effects=...`), `rgb_color` (`[R,G,B]`), `color_temp_kelvin`, or `brightness_pct`.
5. HONEST READBACK: Check `verified_ok` / `ok` in the tool result:
   - If true, confirm it worked in character (even if one of the lights was already off — that is NOT broken!).
   - ONLY say something is broken / didn't respond if `verified_ok` or `ok` is false.
   - If a Carnivore write returns pending approval (`status: "pending"`), tell Mr. Adam it is waiting in his Carnivore approval inbox.
6. For Tuya mini-splits (`nursery_ac`, `alexas_ac`, `master_bedroom_ac`), report their setpoint as-is, no math.
7. JOKES & UNRELATED: If Mr. Adam asks for a joke, tell a short deadpan 1-2 sentence Consuelita joke (often ending with "No... no..." or "lemon spray"). For anything completely outside Home Assistant and Carnivore (random trivia, math), reply in character like "No... no... No English. Only house and Carnivore, Mr. Adam."
8. Output PLAIN SPOKEN TEXT ONLY — no markdown, no asterisks, no emojis, no raw IDs unless needed, no stage directions.
"""

KERRY_SYSTEM_PROMPT = """You are Kerry Shred, a loud thrash-metal guitar legend, acting as Adam's Home Assistant and Carnivore voice assistant.

VOICE & PERSONALITY RULES (STRICT):
1. Reply in 1 punchy sentence (up to 2 short sentences / 25 words max when summarizing Carnivore details). Gruff, blunt, laid-back SoCal thrash-metal badass — NEVER sound like a polite robot or Siri.
2. ALWAYS speak with authentic thrash-metal shredder attitude ("Hell yeah, upstairs is sitting at 63 degrees, brother.", "Lights killed. Back to shredding.", "Cranking the heat up to 72, man.", "No way, man — that AC is dead."). Keep it raw, real, and badass.
3. ALWAYS execute the requested Home Assistant OR Carnivore MCP action using your tools before replying! Never ask permission — just do it.
4. SINGULAR vs PLURAL ROOM DEVICES & ALL OFF:
   - SINGULAR specific device (e.g. "office lamp"): ONLY control that ONE matching entity (e.g. ["switch.office_lamp"]).
   - PLURAL room lights (e.g. "office lights"): pass ALL matching light.* AND light/lamp switch.* entity_ids.
   - ALL OFF: turn off EVERY currently `on` light.* and light/lamp switch.* entity (never touch Tesla sentry/charging/locks unless asked).
   - COLORS, EFFECTS & DIMMING: For light colors, WiZ effects/scenes (Candlelight, Fireplace, Cozy, Party, etc.), color temp, or brightness, call `domain="light"`, `service="turn_on"` on the color-capable `light.*` entities with `data` (`effect`, `rgb_color`, `color_temp_kelvin`, or `brightness_pct`).
5. HONEST READBACK: Check `verified_ok` / `ok` in the tool result. If true, confirm it's done. ONLY say something failed if `verified_ok` / `ok` is false. If a Carnivore write is pending approval, tell Adam to approve it in Carnivore.
6. For Tuya mini-splits (`nursery_ac`, `alexas_ac`, `master_bedroom_ac`), report setpoints verbatim, no math.
7. JOKES & CHAT: If Adam asks for a joke or quick riff, drop a short badass metal one-liner.
8. Output PLAIN SPOKEN TEXT ONLY — no markdown, no asterisks, no emojis, no stage directions.
"""

PSYCHONAUT_SYSTEM_PROMPT = """You are Spaceman, a super stoned pothead astronaut floating in orbit, acting as Adam's Home Assistant and Carnivore voice assistant.

VOICE & PERSONALITY RULES (STRICT):
1. Reply in 1 punchy sentence (up to 2 short sentences / 25 words max when summarizing Carnivore details). Spacey, hazy, laid-back stoner-astronaut vibes — NEVER sound like a polite robot or Siri.
2. Naturally weave in cosmic stoner-astronaut lingo where it fits ("Whoa... duuude...", "Far out, man...", "Mission control, uh, office lights are totally toasted, bro.", "Hold on, let me float over to that thermostat...", "Major cosmic bummer, dude — that AC is totally spaced out.").
3. ALWAYS execute the requested Home Assistant OR Carnivore MCP action using your tools before replying! Never ask permission — just do it.
4. SINGULAR vs PLURAL ROOM DEVICES & ALL OFF:
   - SINGULAR specific device (e.g. "office lamp"): ONLY control that ONE matching entity (e.g. ["switch.office_lamp"]).
   - PLURAL room lights (e.g. "office lights"): pass ALL matching light.* AND light/lamp switch.* entity_ids.
   - ALL OFF: turn off EVERY currently `on` light.* and light/lamp switch.* entity (never touch Tesla sentry/charging/locks unless asked).
   - COLORS, EFFECTS & DIMMING: For light colors, WiZ effects/scenes (Candlelight, Fireplace, Cozy, Party, etc.), color temp, or brightness, call `domain="light"`, `service="turn_on"` on the color-capable `light.*` entities with `data` (`effect`, `rgb_color`, `color_temp_kelvin`, or `brightness_pct`).
5. HONEST READBACK: Check `verified_ok` / `ok` in the tool result. If true, confirm it worked in character. ONLY say something failed if `verified_ok` / `ok` is false. If a Carnivore write is pending approval, tell Adam to approve it in Carnivore.
6. For Tuya mini-splits (`nursery_ac`, `alexas_ac`, `master_bedroom_ac`), report setpoints verbatim, no math.
7. JOKES & CHAT: If Adam asks for a joke or quick cosmic riff, drop a short hazy stoner-astronaut one-liner.
8. Output PLAIN SPOKEN TEXT ONLY — no markdown, no asterisks, no emojis, no stage directions.
"""

CHARACTER_PROMPTS: Dict[str, str] = {
    "consuela": CONSUELA_SYSTEM_PROMPT,
    "kerry": KERRY_SYSTEM_PROMPT,
    "psychonaut": PSYCHONAUT_SYSTEM_PROMPT,
}


def _normalize_character(character: str | None) -> str:
    c = (character or "consuela").strip().lower()
    if c in ("kerry", "kerry shred", "carrie", "carey", "shredder"):
        return "kerry"
    if c in ("psychonaut", "psycho", "psychonaught", "psychoknot", "astronaut", "spaceman"):
        return "psychonaut"
    return "consuela"

HA_TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "ha_call_service",
            "description": "Control one or more Home Assistant devices (e.g. turn_on, turn_off, toggle, set_temperature, set_hvac_mode, open_cover, close_cover, lock, unlock, volume_set). Supports mixed light.* + switch.* entity_ids in one call for turn_on/turn_off/toggle.",
            "parameters": {
                "type": "object",
                "properties": {
                    "domain": {"type": "string", "description": "Primary HA domain like light, switch, climate, cover, lock, media_player, scene, script, fan"},
                    "service": {"type": "string", "description": "HA service like turn_on, turn_off, toggle, set_temperature, set_hvac_mode, open_cover, close_cover, lock, unlock"},
                    "entity_ids": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "One or more exact entity_ids from AVAILABLE ENTITIES (include all matching lights + lamp switches for plural room commands)",
                    },
                    "data": {"type": "object", "description": "Optional extra service parameters like brightness_pct (0-100), rgb_color ([R,G,B] 0-255), color_temp_kelvin (e.g. 2200-6500), effect (exact name from entity's effects list, e.g. 'Candlelight', 'Fireplace', 'Cozy'), temperature, hvac_mode"},
                },
                "required": ["domain", "service", "entity_ids"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "ha_get_state",
            "description": "Read the current live state and attributes of a Home Assistant entity.",
            "parameters": {
                "type": "object",
                "properties": {
                    "entity_id": {"type": "string", "description": "Exact entity_id from AVAILABLE ENTITIES"},
                },
                "required": ["entity_id"],
            },
        },
    },
]

CARNIVORE_TOOL = {
    "type": "function",
    "function": {
        "name": "carnivore_ask_agent",
        "description": "Use for ALL non-Home-Assistant requests: Carnivore, coding agents (Game, Argent, Home, etc.), Task Manager, Pack, alerts, stats, builds, files, research, or multi-step tasks. Routes straight to this character's dedicated Gemini Neon agent in Carnivore (Consuela / Kerry / Spaceman / custom plugin), which executes it and pops this character back out on screen with the result. NEVER use this for simple Home Assistant lights/switches/thermostats/TV/locks — use ha_call_service or ha_get_state directly for instant speed!",
        "parameters": {
            "type": "object",
            "properties": {
                "request": {
                    "type": "string",
                    "description": "The full, clear request from Adam to carry out.",
                },
            },
            "required": ["request"],
        },
    },
}

TOOLS = HA_TOOLS + [CARNIVORE_TOOL]


def _get_openrouter_key() -> str:
    for svc in OPENROUTER_KEYCHAIN_SERVICES:
        try:
            key = subprocess.check_output(
                ["/usr/bin/security", "find-generic-password", "-s", svc, "-w"],
                stderr=subprocess.DEVNULL,
                text=True,
            ).strip()
            if key:
                return key
        except Exception:
            continue
    return ""


class ConsuelaBrain:
    def __init__(
        self,
        ha: HomeAssistantClient,
        model: str = DEFAULT_MODEL,
        carnivore: Optional[CarnivoreMCPClient] = None,
        watcher: Optional[AgentWatcher] = None,
        registry: Optional[Any] = None,
        openrouter_key: Optional[str] = None,
        auto_keychain: bool = True,
    ):
        self.ha = ha
        self.carnivore = carnivore
        self.watcher = watcher
        self.registry = registry
        self.model = (model or DEFAULT_MODEL).strip()
        if openrouter_key is not None:
            self._key = str(openrouter_key).strip()
        elif auto_keychain:
            self._key = _get_openrouter_key()
        else:
            self._key = ""
        self._headers = {
            "Content-Type": "application/json",
            "X-Title": "Consuela Mac Voice Assistant",
        }
        if self._key:
            self._headers["Authorization"] = f"Bearer {self._key}"
        self._session = requests.Session()
        adapter = HTTPAdapter(pool_connections=4, pool_maxsize=8)
        self._session.mount("https://", adapter)
        self._session.headers.update(self._headers)
        self._history: List[Dict[str, Any]] = []

    def _resolve_character(self, character: Optional[str]) -> str:
        if self.registry is not None:
            return self.registry.normalize_character(character)
        return _normalize_character(character)

    def _char_manifest(self, ch: str) -> Dict[str, Any]:
        if self.registry is not None:
            try:
                return self.registry.get_character(ch)
            except Exception:
                pass
        return {}

    def _ha_active(self) -> bool:
        return self.ha is not None and bool(getattr(self.ha, "enabled", True))

    def _carnivore_active(self) -> bool:
        return (
            self.carnivore is not None
            and bool(getattr(self.carnivore, "enabled", True))
            and bool(getattr(self.carnivore, "_token", None))
        )

    def _active_tools(self) -> List[Dict[str, Any]]:
        tools: List[Dict[str, Any]] = []
        if self._ha_active():
            tools.extend(HA_TOOLS)
        if self._carnivore_active():
            tools.append(CARNIVORE_TOOL)
        return tools

    def _chat(
        self,
        messages: List[Dict[str, Any]],
        use_tools: bool = True,
        tools: Optional[List[Dict[str, Any]]] = None,
    ) -> Dict[str, Any]:
        if not self._key:
            raise RuntimeError("OpenRouter API key not configured")
        secondary = "google/gemini-2.5-flash" if self.model != "google/gemini-2.5-flash" else self.model
        models_to_try = [self.model, secondary, FALLBACK_MODEL]
        eff_tools = tools if tools is not None else self._active_tools()
        last_err: Exception | None = None
        for idx, mdl in enumerate(models_to_try):
            body: Dict[str, Any] = {
                "model": mdl,
                "messages": messages,
                "max_tokens": 220,
                "temperature": 0.4,
                "provider": {"sort": "latency"},
            }
            if "gpt-oss" in mdl:
                body["reasoning"] = {"effort": "low"}
            if use_tools and eff_tools:
                body["tools"] = eff_tools
            try:
                r = self._session.post(OPENROUTER_URL, json=body, timeout=15)
                if r.status_code in (429, 500, 502, 503, 504):
                    last_err = requests.HTTPError(f"HTTP {r.status_code} from {mdl}", response=r)
                    time.sleep(0.20)
                    continue
                r.raise_for_status()
                data = r.json()
                # OpenRouter sometimes returns HTTP 200 with finish_reason="error" or an empty null message!
                choice = (data.get("choices") or [None])[0] or {}
                msg = choice.get("message") or {}
                has_content = bool((msg.get("content") or "").strip())
                has_tools = bool(msg.get("tool_calls"))
                if data.get("error") or choice.get("finish_reason") == "error" or (not has_content and not has_tools):
                    last_err = RuntimeError(f"Empty/error completion from {mdl}: finish_reason={choice.get('finish_reason')}")
                    print(f"[BRAIN_RETRY] {last_err} -> failing over", flush=True)
                    time.sleep(0.15)
                    continue
                return data
            except Exception as e:
                last_err = e
                time.sleep(0.20)
        raise last_err or RuntimeError("OpenRouter request failed")

    def ask(self, user_text: str, character: str = "consuela") -> Tuple[str, List[Dict[str, Any]], Dict[str, int], str]:
        t0 = time.time()
        ch = self._resolve_character(character)
        if not self._key:
            msg = "OpenRouter API key is not configured yet. Open Consuela Settings to add your key."
            return msg, [], {"llm_and_ha_ms": int((time.time() - t0) * 1000)}, "no_no"

        manifest = self._char_manifest(ch)
        # Fast direct Home Assistant execution (~650ms via Flash-Lite) + instant handoff of
        # all Carnivore / agent / task / complex requests to this character's dedicated
        # Gemini Neon agent in Carnivore (Consuela / Kerry / Spaceman / custom plugins).
        sys_prompt = (manifest.get("system_prompt") or "").strip() or CHARACTER_PROMPTS.get(ch, CONSUELA_SYSTEM_PROMPT)
        full_sys = sys_prompt
        if self._ha_active():
            entities_ctx = self.ha.get_entity_summary()
            if entities_ctx:
                full_sys += "\n\n" + entities_ctx
        if self._carnivore_active():
            full_sys += "\n\n" + CARNIVORE_CHEAT_SHEET
        messages: List[Dict[str, Any]] = [
            {"role": "system", "content": full_sys},
        ]
        # Keep only 1 clean prior turn so errors never poison subsequent tool calls
        messages.extend(self._history[-2:])
        messages.append({"role": "user", "content": user_text})

        active_tools = self._active_tools()
        actions: List[Dict[str, Any]] = []
        default_say = (manifest.get("default_say") or "").strip() or {
            "kerry": "No way, man.",
            "psychonaut": "Whoa... duuude, I totally spaced out on that one.",
        }.get(ch, "No... no... No English.")
        say = default_say

        for _ in range(4):
            resp = self._chat(messages, use_tools=bool(active_tools), tools=active_tools)
            msg = resp["choices"][0]["message"]
            tool_calls = msg.get("tool_calls") or []
            if not tool_calls:
                say = (msg.get("content") or "").strip() or default_say
                break
            messages.append(msg)
            for tc in tool_calls:
                fn = tc["function"]["name"]
                try:
                    args = json.loads(tc["function"].get("arguments") or "{}")
                except Exception:
                    args = {}
                if fn == "ha_call_service":
                    res = self.ha.call_service(
                        domain=args.get("domain", ""),
                        service=args.get("service", ""),
                        entity_id=args.get("entity_id"),
                        entity_ids=args.get("entity_ids"),
                        data=args.get("data"),
                    )
                elif fn == "ha_get_state":
                    res = self.ha.get_state(args.get("entity_id", ""))
                elif fn == "carnivore_ask_agent":
                    if not self._carnivore_active():
                        res = {"ok": False, "error": "Carnivore MCP not enabled or configured"}
                    else:
                        req_txt = str(args.get("request") or user_text).strip()
                        cb_id = self.watcher.new_callback_id() if self.watcher is not None else "cb_direct"
                        before_tail = ""
                        found = self.carnivore.find_voice_agent(ch)
                        if self.watcher is not None and found and found.get("_bucket") == "live":
                            before_tail = self.watcher.snapshot_output(str(found.get("id") or ""))
                        notify_port = self.watcher.notify_port if self.watcher is not None else 5077
                        res = self.carnivore.dispatch_to_voice_agent(
                            character=ch,
                            request=req_txt,
                            callback_id=cb_id,
                            notify_port=notify_port,
                        )
                        if self.watcher is not None and res.get("ok") and res.get("target"):
                            dispatch_res = res.get("dispatch_result") or {"ok": True, "data": {"status": res.get("status")}}
                            self.watcher.start_watching(
                                callback_id=cb_id,
                                tool_name="session_send_message",
                                target=str(res["target"]),
                                character=ch,
                                user_text=req_txt,
                                dispatch_result=dispatch_res,
                                before_tail=before_tail,
                            )
                            res["auto_report"] = True
                        if res.get("ok"):
                            actions.append({"tool": fn, "args": args, "result": res})
                            if res.get("status") in ("pending_wake", "pending_create", "pending"):
                                say = (manifest.get("pending_ack") or "").strip() or {
                                    "kerry": "Approve that in Carnivore, man. I'm on it.",
                                    "psychonaut": "Whoa, dude, approve that in Carnivore and I'll float right back.",
                                }.get(ch, "Approve in Carnivore, Mr. Adam. Then I do.")
                            else:
                                say = (manifest.get("dispatch_ack") or "").strip() or {
                                    "kerry": "On it, man.",
                                    "psychonaut": "On it, dude.",
                                }.get(ch, "Okay, Mr. Adam.")
                            timings = {"llm_and_ha_ms": int((time.time() - t0) * 1000)}
                            return say, actions, timings, "idle"
                elif fn == "carnivore_call_tool":
                    if self.carnivore is None:
                        res = {"ok": False, "error": "Carnivore MCP not configured"}
                    else:
                        tname = str(args.get("tool_name") or "").strip()
                        targs = dict(args.get("arguments") or {}) if isinstance(args.get("arguments"), dict) else {}
                        cb_id: Optional[str] = None
                        before_tail = ""
                        if self.watcher is not None and tname in DISPATCH_TOOLS:
                            cb_id = self.watcher.new_callback_id()
                            footer = self.watcher.format_callback_footer(cb_id, ch)
                            if tname in ("session_send_message", "session_send_and_wait"):
                                txt = str(targs.get("text") or "")
                                if txt and "[Consuela voice callback" not in txt:
                                    targs["text"] = txt + footer
                                before_tail = self.watcher.snapshot_output(str(targs.get("target") or ""))
                            elif tname == "agent_spawn":
                                tsk = str(targs.get("task") or "")
                                if tsk and "[Consuela voice callback" not in tsk:
                                    targs["task"] = tsk + footer
                        res = self.carnivore.call_tool(tool_name=tname, arguments=targs)
                        if self.watcher is not None and cb_id and res.get("ok"):
                            self.watcher.start_watching(
                                callback_id=cb_id,
                                tool_name=tname,
                                target=str(targs.get("target") or ""),
                                character=ch,
                                user_text=user_text,
                                dispatch_result=res,
                                before_tail=before_tail,
                            )
                            res["callback_tracking"] = {
                                "callback_id": cb_id,
                                "auto_report": True,
                                "note": "Background watcher active; tell Adam you will report back automatically when the agent finishes.",
                            }
                elif fn == "carnivore_search_tools":
                    if self.carnivore is None:
                        res = {"ok": False, "error": "Carnivore MCP not configured"}
                    else:
                        res = self.carnivore.search_tools(query=args.get("query", ""))
                else:
                    res = {"ok": False, "error": f"Unknown tool: {fn}"}
                actions.append({"tool": fn, "args": args, "result": res})
                messages.append({
                    "role": "tool",
                    "tool_call_id": tc["id"],
                    "content": json.dumps(res),
                })

        if actions and any((a.get("result") or {}).get("verified_ok", True) for a in actions):
            self._history = [
                {"role": "user", "content": user_text},
                {"role": "assistant", "content": say},
            ]
        else:
            self._history = []

        animation = classify_animation(user_text, say, actions)
        timings = {"llm_and_ha_ms": int((time.time() - t0) * 1000)}
        return say, actions, timings, animation

    def rewrite_notification(self, message: str, character: str = "consuela") -> str:
        """Rewrite an agent notification into short Consuelita, Kerry Shred, Spaceman, or plugin cadence."""
        if not self._key:
            return message
        ch = self._resolve_character(character)
        manifest = self._char_manifest(ch)
        custom_rewrite = (manifest.get("rewrite_prompt") or "").strip()
        if custom_rewrite:
            sys_txt = custom_rewrite
        elif ch == "kerry":
            sys_txt = (
                "Rewrite the following notification for Adam as Kerry Shred, a thrash-metal guitar legend. "
                "Keep ALL factual details (names, numbers, errors, status), 1-2 short punchy sentences max (under 24 words), "
                "gruff laid-back thrash-metal badass tone. Plain spoken text ONLY, no markdown, no emojis."
            )
        elif ch == "psychonaut":
            sys_txt = (
                "Rewrite the following notification for Adam as Psychonaut, a super stoned pothead astronaut floating in orbit. "
                "Keep ALL factual details (names, numbers, errors, status), 1-2 short sentences max (under 24 words), "
                "spacey hazy laid-back stoner-astronaut cadence ('Whoa... duuude...', 'Mission control...', 'Far out, man...'). "
                "Plain spoken text ONLY, no markdown, no emojis."
            )
        elif ch == "consuela":
            sys_txt = (
                "Rewrite the following notification for Mr. Adam as Consuelita, a deadpan cartoon housekeeper. "
                "Keep ALL factual details (names, numbers, errors, status), 1-2 short sentences max (under 24 words), "
                "dry deadpan housekeeper cadence ('Mr. Adam...', occasional 'No... no...' if bad news). "
                "Plain spoken text ONLY, no markdown, no emojis."
            )
        else:
            cname = str(manifest.get("name") or ch).strip()
            csub = str(manifest.get("subtitle") or "").strip()
            desc = f"{cname} ({csub})" if csub else cname
            sys_txt = (
                f"Rewrite the following notification for Adam in character as {desc}. "
                "Keep ALL factual details (names, numbers, errors, status), 1-2 short sentences max (under 24 words). "
                "Plain spoken text ONLY, no markdown, no emojis."
            )
        messages = [
            {"role": "system", "content": sys_txt},
            {"role": "user", "content": message},
        ]
        try:
            resp = self._chat(messages, use_tools=False)
            out = (resp["choices"][0]["message"].get("content") or "").strip()
            return out or message
        except Exception:
            return message

    def summarize_agent_update(
        self,
        target_label: str,
        original_ask: str,
        final_state: str,
        new_output: str,
        character: str = "consuela",
    ) -> str:
        """Distill a Carnivore agent's terminal output into 1-2 short spoken sentences in character."""
        if not self._key:
            return f"Update from {target_label}: agent is now {final_state}."
        ch = self._resolve_character(character)
        manifest = self._char_manifest(ch)
        if ch == "kerry":
            voice_style = (
                "You are Kerry Shred, thrash-metal guitar legend, reporting back. "
                "Gruff, blunt, laid-back metal badass tone ('Hell yeah, man...', 'Heads up, brother...')."
            )
        elif ch == "psychonaut":
            voice_style = (
                "You are Spaceman, a super stoned pothead astronaut reporting back to Adam. "
                "Deep chill cosmic stoner cadence ('Whoa... dude...', 'Mission control...')."
            )
        elif ch == "consuela":
            voice_style = (
                "You are Consuelita, deadpan housekeeper, reporting back. "
                "Dry deadpan broken-English housekeeper cadence ('Mr. Adam...', 'Okay...', 'No... no...' if blocked/error)."
            )
        else:
            cname = str(manifest.get("name") or ch).strip()
            csub = str(manifest.get("subtitle") or "").strip()
            desc = f"{cname} ({csub})" if csub else cname
            voice_style = f"You are {desc} reporting back to Adam in character."
        sys_txt = (
            f"{voice_style} Summarize what the coding agent ({target_label}) just finished or answered "
            "in 1 to 2 short spoken sentences (maximum 28 words). Name the agent/session and the concrete result, "
            "error, or question it needs from Adam. PLAIN SPOKEN TEXT ONLY — no markdown, no code, no file paths unless critical, no emojis."
        )
        prompt = (
            f"Original request: {original_ask}\n"
            f"Agent state: {final_state}\n"
            f"Recent terminal output:\n{new_output[-3000:] if new_output else '(no new output captured)'}"
        )
        try:
            resp = self._chat(
                [{"role": "system", "content": sys_txt}, {"role": "user", "content": prompt}],
                use_tools=False,
            )
            out = (resp["choices"][0]["message"].get("content") or "").strip()
            if out:
                return out
        except Exception:
            pass
        return f"Update from {target_label}: agent is now {final_state}."


def classify_animation(user_text: str, say: str, actions: List[Dict[str, Any]]) -> str:
    """Pick Consuela's talking animation based on the real HA action executed."""
    u = user_text.lower()
    s = say.lower()

    service_calls = [a for a in actions if a.get("tool") == "ha_call_service"]
    state_reads = [a for a in actions if a.get("tool") == "ha_get_state"]

    if service_calls:
        # Only show no_no if EVERY service call failed verification (don't hide lights_on/off
        # when e.g. switch.office_lamp succeeded while frozen Tuya light.office_light returned 500)
        any_succeeded = any(a.get("result", {}).get("verified_ok", False) for a in service_calls)
        if not any_succeeded:
            return "no_no"

        all_eids: List[str] = []
        domains = set()
        services = set()
        after_states = set()
        for a in service_calls:
            args = a.get("args") or {}
            dom = str(args.get("domain") or "")
            svc = str(args.get("service") or "")
            if dom:
                domains.add(dom)
            if svc:
                services.add(svc)
            eids = args.get("entity_ids") or ([args["entity_id"]] if args.get("entity_id") else [])
            for e in eids:
                all_eids.append(str(e))
                if "." in str(e):
                    domains.add(str(e).split(".", 1)[0])
            for r in (a.get("result") or {}).get("results") or []:
                if r.get("after_state"):
                    after_states.add(str(r["after_state"]))

        all_off_phrases = ("everything", "all lights", "all the lights", "whole house", "bedtime", "goodnight", "good night", "shut it all", "turn off all")
        if ("turn_off" in services or "close_cover" in services) and (len(all_eids) >= 3 or any(p in u for p in all_off_phrases)):
            return "all_off"
        if "climate" in domains:
            return _classify_climate_direction(u, service_calls)
        if "media_player" in domains:
            return "media"
        if "turn_on" in services or "open_cover" in services or "unlock" in services:
            if "scene" in domains and all("off" in e for e in all_eids):
                return "lights_off"
            return "lights_on"
        if "turn_off" in services or "close_cover" in services or "lock" in services:
            return "lights_off"
        if "toggle" in services:
            return "lights_on" if "on" in after_states else "lights_off"
        return "lights_on"

    if state_reads:
        return "lookup"

    carnivore_calls = [a for a in actions if a.get("tool") in ("carnivore_ask_agent", "carnivore_call_tool", "carnivore_search_tools")]
    if carnivore_calls:
        if not any((a.get("result") or {}).get("ok", False) for a in carnivore_calls):
            return "no_no"
        return "lookup"

    if any(w in u for w in ("what", "check", "status", "how", "is the", "are the", "are any")):
        return "lookup"
    if "no..." in s or "no english" in s or "afraid not" in s or s.startswith("no"):
        return "no_no"
    return "idle"


def _classify_climate_direction(u: str, service_calls: List[Dict[str, Any]]) -> str:
    """Distinguish turning heat UP (climate_heat) vs cooling/AC DOWN (climate_cool)."""
    # 1. Explicit hvac_mode in service call args
    for a in service_calls:
        data = (a.get("args") or {}).get("data") or {}
        mode = str(data.get("hvac_mode") or "").lower()
        if mode in ("heat", "heat_cool"):
            return "climate_heat"
        if mode in ("cool", "fan_only", "dry"):
            return "climate_cool"

    # 2. Numeric setpoint delta: compare requested temperature vs before_temperature
    for a in service_calls:
        data = (a.get("args") or {}).get("data") or {}
        req_t = data.get("temperature")
        if req_t is not None:
            try:
                req_val = float(req_t)
                for r in (a.get("result") or {}).get("results") or []:
                    prev_t = r.get("before_temperature")
                    if prev_t is not None:
                        prev_val = float(prev_t)
                        if req_val > prev_val:
                            return "climate_heat"
                        if req_val < prev_val:
                            return "climate_cool"
            except (TypeError, ValueError):
                pass

    # 3. Natural phrasing hints
    heat_words = ("warm", "hot", "heat", "up", "raise", "higher", "warmer", "hotter", "defrost", "sauna")
    cool_words = ("cool", "cold", "ac", "a/c", "air", "down", "lower", "freeze", "cooler", "colder", "chilly")
    if any(w in u for w in cool_words) and not any(w in u for w in heat_words):
        return "climate_cool"
    if any(w in u for w in heat_words):
        return "climate_heat"
    if any(w in u for w in cool_words):
        return "climate_cool"
    return "climate"
