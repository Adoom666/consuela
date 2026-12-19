#!/usr/bin/env python3
"""Local Streamable-HTTP MCP client for Carnivore (http://127.0.0.1:8000/mcp).

Authenticates using an owner-minted external MCP token (`cmcp_...`) stored in
macOS Keychain (`consuela-carnivore`).
Never logs, prints, or persists credentials.
"""
import json
import os
from pathlib import Path
import subprocess
import threading
import time
from typing import Any, Dict, List, Optional, Tuple
import requests
from requests.adapters import HTTPAdapter

CARNIVORE_MCP_URL = os.environ.get("CARNIVORE_MCP_URL", "http://127.0.0.1:8000/mcp")
KEYCHAIN_CANDIDATES = ("consuela-carnivore",)
PROTOCOL_VERSION = "2025-11-25"
MAX_RESULT_CHARS = 6000

VOICE_AGENT_NAMES = {
    "consuela": "Consuela",
    "kerry": "Kerry",
    "psychonaut": "Spaceman",
}
VOICE_AGENT_WIRE_CHAR = {
    "consuela": "consuela",
    "kerry": "kerry",
    "psychonaut": "spaceman",
}
VOICE_AGENT_PROJECT = "Home"
VOICE_AGENT_WORKDIR = str(Path.home())
VOICE_AGENT_PROFILE = "antigravity"
DEFAULT_LAUNCH_PROFILES = [
    {"id": "antigravity", "label": "antigravity"},
    {"id": "claude", "label": "claude"},
    {"id": "codex-yolo", "label": "codex-yolo"},
]
_BUCKET_PRIORITY = {"live": 3, "asleep": 2, "closed": 1}


def _session_bucket(session: Dict[str, Any]) -> str:
    if session.get("closed"):
        return "closed"
    if session.get("asleep"):
        return "asleep"
    return "live"


def _merge_session_lists(*batches: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    by_id: Dict[str, Dict[str, Any]] = {}
    for batch in batches:
        for s in batch or []:
            if not isinstance(s, dict):
                continue
            sid = str(s.get("id") or s.get("session_id") or "").strip()
            if not sid:
                continue
            existing = by_id.get(sid)
            if existing is None:
                by_id[sid] = s
                continue
            new_prio = _BUCKET_PRIORITY[_session_bucket(s)]
            old_prio = _BUCKET_PRIORITY[_session_bucket(existing)]
            if new_prio > old_prio:
                by_id[sid] = s
            elif new_prio == old_prio and not existing.get("label") and s.get("label"):
                by_id[sid] = s
    return list(by_id.values())


def _hierarchy_error(msg: str) -> Dict[str, Any]:
    return {"ok": False, "error": msg, "companies": [], "projects": [], "launch_profiles": [dict(p) for p in DEFAULT_LAUNCH_PROFILES]}


def _build_agent_hierarchy(
    companies_raw: List[Dict[str, Any]],
    projects_raw: List[Dict[str, Any]],
    sessions_raw: List[Dict[str, Any]],
    launch_profiles_raw: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """Assemble Company -> Project -> Agent hierarchy with cycle-guarded parent_project_id resolution."""
    company_names: Dict[str, str] = {}
    companies_map: Dict[str, Dict[str, Any]] = {}

    for c in companies_raw or []:
        if isinstance(c, dict) and c.get("id") is not None:
            cid_str = str(c["id"])
            cname = str(c.get("name") or f"Company {cid_str}").strip()
            company_names[cid_str] = cname
            companies_map[cid_str] = {"id": cid_str, "name": cname, "_projects": {}}

    proj_by_id: Dict[Any, Dict[str, Any]] = {}
    proj_by_name: Dict[str, Dict[str, Any]] = {}
    for p in projects_raw or []:
        if not isinstance(p, dict):
            continue
        if p.get("id") is not None:
            proj_by_id[p["id"]] = p
        pname = str(p.get("name") or "").strip()
        if pname and pname.lower() not in proj_by_name:
            proj_by_name[pname.lower()] = p

    def resolve_company(proj: Optional[Dict[str, Any]]) -> Tuple[str, str]:
        visited, cur = set(), proj
        while cur is not None:
            pid = cur.get("id")
            if pid is not None:
                if pid in visited:
                    break
                visited.add(pid)
            cid = cur.get("company_id")
            cname = str(cur.get("company_name") or "").strip()
            if cid is not None or cname:
                ckey = str(cid) if cid is not None else f"name:{cname.lower()}"
                return ckey, cname or company_names.get(str(cid), f"Company {cid}")
            parent_id = cur.get("parent_project_id")
            cur = proj_by_id.get(parent_id) if parent_id is not None else None
        return "__unassigned__", "Orphaned / Unassigned"

    def ensure_proj(ckey: str, cname: str, proj_name: str, proj_obj: Optional[Dict[str, Any]]) -> Dict[str, Any]:
        comp_entry = companies_map.setdefault(ckey, {"id": ckey, "name": cname, "_projects": {}})
        pmap = comp_entry["_projects"]
        return pmap.setdefault(
            proj_name.lower(),
            {"id": proj_obj.get("id") if proj_obj else None, "name": proj_name, "path": str((proj_obj or {}).get("path") or ""), "sessions": []},
        )

    for p in projects_raw or []:
        if isinstance(p, dict) and not p.get("archived_at"):
            pname = str(p.get("name") or "").strip()
            if pname:
                ckey, cname = resolve_company(p)
                ensure_proj(ckey, cname, pname, p)

    counts = {"live": 0, "asleep": 0, "closed": 0}
    for s in _merge_session_lists(sessions_raw or []):
        sid = str(s.get("id") or s.get("session_id") or "").strip()
        if not sid:
            continue
        raw_pname = str(s.get("project") or "").strip()
        proj_obj = proj_by_id.get(s.get("project_id")) if s.get("project_id") is not None else None
        if proj_obj is None and raw_pname:
            proj_obj = proj_by_name.get(raw_pname.lower())
        ckey, cname = resolve_company(proj_obj)
        eff_pname = str((proj_obj or {}).get("name") or raw_pname or "Unassigned").strip()
        proj_entry = ensure_proj(ckey, cname, eff_pname, proj_obj)
        bucket = _session_bucket(s)
        counts[bucket] += 1
        label = str(s.get("label") or s.get("tmux_session") or sid).strip()
        proj_entry["sessions"].append({
            "session_id": sid, "id": sid, "label": label, "project": eff_pname, "company": cname,
            "agent_type": str(s.get("agent_type") or ""), "tmux_session": str(s.get("tmux_session") or ""),
            "bucket": bucket, "activity_status": str(s.get("activity_status") or ""),
            "asleep": bool(s.get("asleep")), "closed": bool(s.get("closed")),
        })

    bucket_sort = {"live": 0, "asleep": 1, "closed": 2}
    companies_out: List[Dict[str, Any]] = []
    flat_projects: List[Dict[str, Any]] = []
    for ckey, comp in sorted(companies_map.items(), key=lambda kv: (1 if kv[0] == "__unassigned__" else 0, str(kv[1]["name"]).lower())):
        projs_out = []
        for _, p in sorted(comp["_projects"].items(), key=lambda kv: kv[1]["name"].lower()):
            p["sessions"].sort(key=lambda item: (bucket_sort.get(item["bucket"], 9), item["label"].lower()))
            projs_out.append(p)
            flat_projects.append({"id": p["id"], "name": p["name"], "company": comp["name"], "company_id": comp["id"], "path": p["path"]})
        if projs_out:
            companies_out.append({"id": comp["id"], "name": comp["name"], "projects": projs_out})

    flat_projects.sort(key=lambda item: (item["name"].lower(), item["company"].lower()))

    profiles_out: List[Dict[str, Any]] = []
    seen_profiles = set()
    for lp in launch_profiles_raw or []:
        if not isinstance(lp, dict):
            continue
        pid = str(lp.get("id") or lp.get("label") or "").strip()
        if pid and pid not in seen_profiles:
            seen_profiles.add(pid)
            profiles_out.append({"id": pid, "label": str(lp.get("label") or pid).strip(), "harness": str(lp.get("harness") or ""), "default": bool(lp.get("default"))})
    if not profiles_out:
        profiles_out = [dict(p) for p in DEFAULT_LAUNCH_PROFILES]

    return {
        "ok": True,
        "companies": companies_out,
        "projects": flat_projects,
        "launch_profiles": profiles_out,
        "counts": {"companies": len(companies_out), "projects": len(flat_projects), "sessions": sum(counts.values()), **counts},
    }

CARNIVORE_CHEAT_SHEET = """CARNIVORE VOICE AGENT ROUTING (PREFERRED — USE `carnivore_ask_agent`):
- For ANY request involving Carnivore, coding agents (like Game, Argent-Features, Home, etc.), tasks/todos, Pack computers, sessions, alerts, stats, builds, files, or complex reasoning:
  ALWAYS call `carnivore_ask_agent(request="<clear complete request from Adam>")`!
- That routes directly to YOUR dedicated Gemini Neon High agent in Carnivore (Consuela -> 'Consuela', Kerry -> 'Kerry', Spaceman -> 'Spaceman') so each character keeps its own separate conversation, full skills, and deep reasoning.
- Once dispatched, your Neon agent carries out the whole task and automatically calls back to wake you up on screen with the final answer!
- After calling `carnivore_ask_agent`, immediately confirm in 1 short in-character sentence that you sent it to your Carnivore agent and will pop back out when they finish (or if it returned pending approval, tell Adam to approve it in Carnivore).
- Keep Home Assistant smart-home commands (lights, lamps, thermostats, locks, TVs, switches) directly on `ha_call_service` / `ha_get_state` for instant speed!
"""


def _load_keychain_token() -> tuple[Optional[str], Optional[str]]:
    for svc in KEYCHAIN_CANDIDATES:
        try:
            tok = subprocess.check_output(
                ["security", "find-generic-password", "-s", svc, "-w"],
                stderr=subprocess.DEVNULL,
                text=True,
            ).strip()
            if tok:
                return tok, svc
        except Exception:
            continue
    return None, None


class CarnivoreMCPClient:
    _build_agent_hierarchy = staticmethod(_build_agent_hierarchy)

    def __init__(
        self,
        url: Optional[str] = None,
        token: Optional[str] = None,
        project: Optional[str] = None,
        profile: Optional[str] = None,
        enabled: bool = True,
        registry: Optional[Any] = None,
        keychain_service: Optional[str] = None,
        auto_keychain: bool = True,
        character_agents: Optional[Dict[str, Dict[str, Any]]] = None,
    ):
        self.url = (url if url is not None else CARNIVORE_MCP_URL).strip()
        self.project = (project or VOICE_AGENT_PROJECT).strip()
        self.profile = (profile or VOICE_AGENT_PROFILE).strip()
        self.enabled = bool(enabled)
        self.registry = registry
        self._auto_keychain = bool(auto_keychain)
        self.character_agents: Dict[str, Dict[str, Any]] = {}
        if isinstance(character_agents, dict):
            for raw_k, raw_v in character_agents.items():
                if isinstance(raw_v, dict) and str(raw_v.get("session_id") or "").strip():
                    self.character_agents[self._normalize_char_key(raw_k)] = dict(raw_v)

        if token is not None:
            self._token: Optional[str] = str(token).strip() or None
            self._keychain_service: Optional[str] = keychain_service
        elif self.enabled and self._auto_keychain:
            self._token, self._keychain_service = _load_keychain_token()
        else:
            self._token, self._keychain_service = None, None

        self._lock = threading.Lock()
        self._session_id: Optional[str] = None
        self._req_id = 0
        self._tools: List[Dict[str, Any]] = []
        self._tools_ts: float = 0.0
        self._roster_summary: str = ""
        self._roster_ts: float = 0.0
        self._connected: bool = False
        self._last_error: Optional[str] = None if self.enabled else "Carnivore MCP disabled in settings"

        self._http = requests.Session()
        adapter = HTTPAdapter(pool_connections=4, pool_maxsize=8)
        self._http.mount("http://", adapter)
        self._http.mount("https://", adapter)

    @staticmethod
    def test_connection(url: str, token: Optional[str]) -> Dict[str, Any]:
        """Read-only live initialize + tools/list check against Carnivore MCP."""
        target_url = (url or "").strip()
        tok = (token or "").strip()
        if not target_url:
            return {"ok": False, "tool_count": 0, "message": "Carnivore MCP URL is empty"}
        if not tok:
            return {"ok": False, "tool_count": 0, "message": "Carnivore MCP token is not set"}

        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Authorization": f"Bearer {tok}",
        }
        sess = requests.Session()
        try:
            r = sess.post(
                target_url,
                json={
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "initialize",
                    "params": {
                        "protocolVersion": PROTOCOL_VERSION,
                        "capabilities": {},
                        "clientInfo": {"name": "consuela-test", "version": "1.0"},
                    },
                },
                headers=headers,
                timeout=6.0,
            )
            if r.status_code in (401, 403):
                return {"ok": False, "tool_count": 0, "message": f"HTTP {r.status_code} Unauthorized — check MCP token"}
            if r.status_code != 200:
                return {"ok": False, "tool_count": 0, "message": f"Carnivore MCP initialize HTTP {r.status_code}"}
            sid = r.headers.get("Mcp-Session-Id")
            if sid:
                headers["Mcp-Session-Id"] = sid

            r2 = sess.post(
                target_url,
                json={"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
                headers=headers,
                timeout=8.0,
            )
            if r2.status_code != 200:
                return {"ok": False, "tool_count": 0, "message": f"tools/list HTTP {r2.status_code}"}
            data = r2.json()
            tools = (data.get("result") or {}).get("tools") or []
            return {
                "ok": True,
                "tool_count": len(tools),
                "message": f"{len(tools)} MCP tools available",
            }
        except requests.exceptions.Timeout:
            return {"ok": False, "tool_count": 0, "message": f"Timed out connecting to {target_url}"}
        except requests.exceptions.RequestException as exc:
            return {"ok": False, "tool_count": 0, "message": f"Connection error: {type(exc).__name__}"}
        except Exception as exc:
            return {"ok": False, "tool_count": 0, "message": f"Unexpected error: {type(exc).__name__}"}
        finally:
            sess.close()

    def _voice_agent_label(self, character: str) -> str:
        if self.registry is not None:
            try:
                c = self.registry.get_character(character)
                lbl = str(c.get("carnivore_agent_name") or c.get("name") or "").strip()
                if lbl:
                    return lbl
            except Exception:
                pass
        return VOICE_AGENT_NAMES.get(character, character.title() if character else "Consuela")

    def _voice_agent_wire_char(self, character: str) -> str:
        if self.registry is not None:
            try:
                c = self.registry.get_character(character)
                wire = str(c.get("wire_character") or c.get("id") or "").strip()
                if wire:
                    return wire
            except Exception:
                pass
        return VOICE_AGENT_WIRE_CHAR.get(character, character or "consuela")

    def _next_id(self) -> int:
        self._req_id += 1
        return self._req_id

    def _headers(self, include_session: bool = True) -> Dict[str, str]:
        h = {
            "Content-Type": "application/json",
            "Accept": "application/json",
        }
        if self._token:
            h["Authorization"] = f"Bearer {self._token}"
        if include_session and self._session_id:
            h["Mcp-Session-Id"] = self._session_id
        return h

    def _post_raw(self, payload: Dict[str, Any], include_session: bool = True, timeout: float = 15.0) -> requests.Response:
        return self._http.post(
            self.url,
            json=payload,
            headers=self._headers(include_session=include_session),
            timeout=timeout,
        )

    def _ensure_initialized_locked(self, force: bool = False) -> bool:
        if not self.enabled:
            self._connected = False
            self._last_error = "Carnivore MCP disabled in settings"
            return False
        if not self._token and self._auto_keychain:
            self._token, self._keychain_service = _load_keychain_token()
        if not self._token:
            self._connected = False
            self._last_error = "No Carnivore MCP token configured (add it in Settings -> Connections)"
            return False
        if not self.url:
            self._connected = False
            self._last_error = "Carnivore MCP URL is empty"
            return False
        if self._session_id and not force:
            return True
        try:
            r = self._post_raw(
                {
                    "jsonrpc": "2.0",
                    "id": self._next_id(),
                    "method": "initialize",
                    "params": {
                        "protocolVersion": PROTOCOL_VERSION,
                        "capabilities": {},
                        "clientInfo": {"name": "consuela", "version": "1.0"},
                    },
                },
                include_session=False,
                timeout=8.0,
            )
            if r.status_code != 200:
                self._connected = False
                self._last_error = f"Carnivore MCP initialize HTTP {r.status_code}"
                return False
            sid = r.headers.get("Mcp-Session-Id")
            self._session_id = sid
            self._connected = True
            self._last_error = None
            return True
        except Exception as e:
            self._connected = False
            self._last_error = str(e)
            return False

    def warm(self) -> bool:
        """Best-effort startup connection + tool catalog load."""
        with self._lock:
            if not self._ensure_initialized_locked(force=True):
                return False
            self._refresh_tools_locked(force=True)
            return self._connected

    def _refresh_tools_locked(self, force: bool = False) -> List[Dict[str, Any]]:
        if not force and self._tools and (time.time() - self._tools_ts) < 300:
            return self._tools
        if not self._ensure_initialized_locked():
            return self._tools
        try:
            r = self._post_raw(
                {"jsonrpc": "2.0", "id": self._next_id(), "method": "tools/list", "params": {}},
                timeout=10.0,
            )
            if r.status_code == 404:
                if self._ensure_initialized_locked(force=True):
                    r = self._post_raw(
                        {"jsonrpc": "2.0", "id": self._next_id(), "method": "tools/list", "params": {}},
                        timeout=10.0,
                    )
            if r.status_code == 200:
                data = r.json()
                tools = (data.get("result") or {}).get("tools") or []
                if tools:
                    self._tools = tools
                    self._tools_ts = time.time()
                    self._connected = True
        except Exception as e:
            self._last_error = str(e)
        return self._tools

    def status(self) -> Dict[str, Any]:
        return {
            "enabled": self.enabled,
            "connected": self._connected,
            "url": self.url,
            "project": self.project,
            "profile": self.profile,
            "tool_count": len(self._tools),
            "keychain_service": self._keychain_service,
            "error": self._last_error,
        }

    def search_tools(self, query: str, limit: int = 12) -> Dict[str, Any]:
        with self._lock:
            tools = self._refresh_tools_locked()
        if not tools:
            return {"ok": False, "error": self._last_error or "Carnivore MCP offline", "matches": []}

        q_terms = [t for t in (query or "").lower().replace("_", " ").split() if t]
        scored: List[tuple[int, Dict[str, Any]]] = []
        for t in tools:
            name = str(t.get("name") or "")
            desc = str(t.get("description") or "")
            hay_name = name.lower().replace("_", " ")
            hay_desc = desc.lower()
            if not q_terms:
                score = 1
            else:
                score = 0
                for term in q_terms:
                    if term in hay_name:
                        score += 5
                    elif term in hay_desc:
                        score += 2
            if score > 0:
                schema = t.get("inputSchema") or {}
                scored.append((
                    score,
                    {
                        "name": name,
                        "description": desc[:200],
                        "required": schema.get("required") or [],
                        "properties": list((schema.get("properties") or {}).keys())[:12],
                    },
                ))
        scored.sort(key=lambda x: (-x[0], x[1]["name"]))
        return {
            "ok": True,
            "total_tools": len(tools),
            "matches": [m for _, m in scored[: max(1, min(20, int(limit)))]],
        }

    def call_tool(self, tool_name: str, arguments: Optional[Dict[str, Any]] = None, compact: bool = True) -> Dict[str, Any]:
        name = (tool_name or "").strip()
        if not name:
            return {"ok": False, "error": "tool_name is required"}
        args = arguments if isinstance(arguments, dict) else {}

        with self._lock:
            if not self._ensure_initialized_locked():
                return {"ok": False, "error": self._last_error or "Carnivore MCP offline"}
            payload = {
                "jsonrpc": "2.0",
                "id": self._next_id(),
                "method": "tools/call",
                "params": {"name": name, "arguments": args},
            }
            try:
                r = self._post_raw(payload, timeout=25.0)
                # Handle stale Mcp-Session-Id after a Carnivore server restart (404 / -32001)
                if r.status_code == 404:
                    if self._ensure_initialized_locked(force=True):
                        self._refresh_tools_locked(force=True)
                        payload["id"] = self._next_id()
                        r = self._post_raw(payload, timeout=25.0)
            except Exception as e:
                self._connected = False
                self._last_error = str(e)
                return {"ok": False, "tool": name, "error": f"Carnivore MCP unreachable: {e}"}

        if r.status_code != 200:
            return {"ok": False, "tool": name, "http_status": r.status_code, "error": r.text[:400]}

        try:
            body = r.json()
        except Exception as e:
            return {"ok": False, "tool": name, "error": f"Invalid JSON from Carnivore MCP: {e}"}

        if "error" in body and body["error"]:
            return {"ok": False, "tool": name, "error": body["error"]}

        result = body.get("result") or {}
        is_err = bool(result.get("isError"))
        content = result.get("content") or []
        texts: List[str] = []
        parsed: Any = None
        for item in content:
            if isinstance(item, dict) and item.get("type") == "text":
                txt = str(item.get("text") or "").strip()
                if not txt:
                    continue
                texts.append(txt)
                # Carnivore MCP puts JSON in content[0] and a human footer ("looked up agents") in content[1]
                if parsed is None and (txt.startswith("{") or txt.startswith("[")):
                    try:
                        parsed = json.loads(txt)
                    except Exception:
                        pass
        joined = "\n".join(texts).strip()

        # Smart fallback for agents_lookup when LLM passes filler words like "the game agent" -> retry "game"
        if (
            name == "agents_lookup"
            and not is_err
            and isinstance(parsed, dict)
            and not (parsed.get("agents") or [])
            and isinstance(args.get("query"), str)
        ):
            filler = {"the", "a", "an", "my", "agent", "session", "pane", "bot", "assistant", "carnivore"}
            orig_q = args["query"].strip()
            cleaned_words = [w for w in orig_q.split() if w.lower() not in filler]
            cleaned_q = " ".join(cleaned_words).strip()
            if cleaned_q and cleaned_q.lower() != orig_q.lower():
                retry = self.call_tool("agents_lookup", {**args, "query": cleaned_q})
                if retry.get("ok") and isinstance(retry.get("data"), dict) and retry["data"].get("agents"):
                    return retry

        # Compact oversized JSON payloads cleanly for LLM calls while preserving full data for internal lookups
        if compact:
            raw_len = len(json.dumps(parsed)) if parsed is not None else len(joined)
            if parsed is not None and raw_len > MAX_RESULT_CHARS:
                parsed = self._compact_payload(parsed)
            elif parsed is None and len(joined) > MAX_RESULT_CHARS:
                joined = joined[:MAX_RESULT_CHARS] + "\n... [truncated]"

        out: Dict[str, Any] = {
            "ok": not is_err,
            "verified_ok": not is_err,
            "tool": name,
        }
        if parsed is not None:
            out["data"] = parsed
        else:
            out["text"] = joined
        return out

    def get_roster_summary(self, force: bool = False) -> str:
        """Compact 30s-cached summary of live Carnivore agents so the brain knows exact names & IDs upfront."""
        if not force and self._roster_summary and (time.time() - self._roster_ts) < 30.0:
            return self._roster_summary
        res = self.call_tool("sessions_list", {"limit": 50})
        if not res.get("ok") or not isinstance(res.get("data"), dict):
            return self._roster_summary
        agents = res["data"].get("sessions") or res["data"].get("agents") or []
        lines: List[str] = []
        for a in agents:
            if not isinstance(a, dict):
                continue
            aid = a.get("id") or a.get("session_id") or ""
            aname = a.get("name") or a.get("label") or a.get("handle") or a.get("tmux_name") or aid
            proj = a.get("project") or ""
            st = a.get("status") or a.get("activity_status") or ""
            prov = a.get("provider") or a.get("agent_type") or ""
            host = a.get("host") or ""
            extra = f" project={proj}" if proj else ""
            if prov:
                extra += f" provider={prov}"
            if st:
                extra += f" status={st}"
            if host and host != "this machine":
                extra += f" host={host}"
            lines.append(f"- {aname} | id={aid}{extra}")
        if lines:
            self._roster_summary = "LIVE CARNIVORE AGENTS (status=idle/finished_unread means ONLINE & READY for session_send_message):\n" + "\n".join(lines)
            self._roster_ts = time.time()
        return self._roster_summary

    def _normalize_char_key(self, character: Optional[str]) -> str:
        raw = (character or "consuela").strip().lower()
        if not raw or raw in ("consuela", "housekeeper", "maid"):
            return "consuela"
        if self.registry is not None:
            try:
                norm = self.registry.normalize_character(raw)
                if norm != "consuela":
                    return norm
            except Exception:
                pass
        if raw in ("kerry", "kerry shred", "carrie", "carey", "shredder"):
            return "kerry"
        if raw in ("spaceman", "psychonaut", "psycho", "psychonaught", "psychoknot", "astronaut"):
            return "psychonaut"
        return raw

    def _fetch_all_sessions(self) -> Optional[List[Dict[str, Any]]]:
        r1 = self.call_tool(
            "sessions_list",
            {"include_asleep": True, "include_closed": True, "detail": True, "limit": 200},
            compact=False,
        )
        if not r1.get("ok") or not isinstance(r1.get("data"), dict):
            return None
        d1 = r1["data"]
        batches = [d1.get("sessions") or []]
        if d1.get("truncated"):
            r2 = self.call_tool(
                "sessions_list",
                {"include_asleep": True, "include_closed": False, "detail": True, "limit": 200},
                compact=False,
            )
            if r2.get("ok") and isinstance(r2.get("data"), dict):
                batches.append(r2["data"].get("sessions") or [])
            r3 = self.call_tool("sessions_list", {"detail": True, "limit": 200}, compact=False)
            if r3.get("ok") and isinstance(r3.get("data"), dict):
                batches.append(r3["data"].get("sessions") or [])
        return _merge_session_lists(*batches)

    def list_agent_hierarchy(self) -> Dict[str, Any]:
        if not self.enabled:
            return _hierarchy_error("Carnivore MCP is disabled in settings")
        sessions = self._fetch_all_sessions()
        if sessions is None:
            return _hierarchy_error(self._last_error or "Could not fetch Carnivore sessions")
        comp_res = self.call_tool("companies_list", {}, compact=False)
        proj_res = self.call_tool("projects_list", {}, compact=False)
        prof_res = self.call_tool("launch_profiles_list", {}, compact=False)
        companies_raw = (comp_res.get("data") or {}).get("companies") or [] if isinstance(comp_res.get("data"), dict) else []
        projects_raw = (proj_res.get("data") or {}).get("projects") or [] if isinstance(proj_res.get("data"), dict) else []
        profiles_raw = (prof_res.get("data") or {}).get("profiles") or [] if isinstance(prof_res.get("data"), dict) else []
        return _build_agent_hierarchy(companies_raw, projects_raw, sessions, profiles_raw)

    @staticmethod
    def fetch_agent_hierarchy(url: str, token: Optional[str]) -> Dict[str, Any]:
        target_url, tok = (url or "").strip(), (token or "").strip()
        if not target_url:
            return _hierarchy_error("Carnivore MCP URL is empty")
        if not tok:
            return _hierarchy_error("Carnivore MCP token is not set")
        client = CarnivoreMCPClient(url=target_url, token=tok, enabled=True, auto_keychain=False)
        try:
            return client.list_agent_hierarchy()
        finally:
            client._http.close()

    def create_and_pin_agent(self, project: str, name: str, launch_profile: str = "") -> Dict[str, Any]:
        if not self.enabled:
            return {"ok": False, "error": "Carnivore MCP is disabled in settings"}
        proj = (project or "").strip()
        clean_name = (name or "").strip()
        prof = (launch_profile or "").strip()
        if not proj:
            return {"ok": False, "error": "project is required"}
        if not clean_name:
            return {"ok": False, "error": "name is required"}

        args: Dict[str, Any] = {
            "project": proj,
            "name": clean_name,
            "placement": "here",
        }
        if prof:
            args["launch_profile"] = prof

        create_res = self.call_tool("session_create", args, compact=False)
        cdata = create_res.get("data") if isinstance(create_res.get("data"), dict) else {}
        if cdata.get("status") == "pending":
            return {
                "ok": True,
                "status": "pending_create",
                "approval_id": cdata.get("id"),
                "note": f"Creating {clean_name} in Carnivore is waiting for owner approval.",
            }
        if not create_res.get("ok"):
            return {
                "ok": False,
                "error": create_res.get("error") or create_res.get("text") or "session_create failed",
            }
        session_id = str(cdata.get("id") or cdata.get("session_id") or "").strip()
        if not session_id:
            return {"ok": False, "error": "Carnivore session_create did not return a session_id"}

        eff_proj = str(cdata.get("project") or proj).strip()
        company = str(cdata.get("company") or cdata.get("company_name") or "").strip()
        if not company:
            proj_res = self.call_tool("projects_list", {}, compact=False)
            projs = (proj_res.get("data") or {}).get("projects") or [] if isinstance(proj_res.get("data"), dict) else []
            for p in projs:
                if isinstance(p, dict) and str(p.get("name") or "").strip().lower() == eff_proj.lower():
                    company = str(p.get("company_name") or "").strip()
                    break

        return {
            "ok": True,
            "status": "created",
            "agent": {
                "session_id": session_id,
                "label": str(cdata.get("label") or cdata.get("name") or clean_name).strip(),
                "project": eff_proj,
                "company": company,
                "agent_type": str(cdata.get("agent_type") or prof or self.profile).strip(),
                "tmux_session": str(cdata.get("tmux_session") or "").strip(),
            },
        }

    def find_voice_agent(self, character: str) -> Optional[Dict[str, Any]]:
        """Locate the pinned or default dedicated Carnivore session for a built-in or plugin character."""
        if not self.enabled:
            return None
        ckey = self._normalize_char_key(character)
        pin = self.character_agents.get(ckey)
        sessions = self._fetch_all_sessions()

        if pin:
            pin_sid = str(pin.get("session_id") or "").strip()
            pin_tmux = str(pin.get("tmux_session") or "").strip()
            if sessions:
                for s in sessions:
                    if str(s.get("id") or "").strip() == pin_sid:
                        return {**s, "_pinned": True, "_pin": dict(pin), "_bucket": _session_bucket(s)}
                if pin_tmux:
                    for s in sessions:
                        if str(s.get("tmux_session") or "").strip() == pin_tmux:
                            return {**s, "_pinned": True, "_pin": dict(pin), "_bucket": _session_bucket(s)}
            return {
                "id": pin_sid or pin_tmux,
                "tmux_session": pin_tmux,
                "label": str(pin.get("label") or pin_sid or pin_tmux),
                "project": str(pin.get("project") or ""),
                "agent_type": str(pin.get("agent_type") or ""),
                "asleep": True,
                "_pinned": True,
                "_unlisted": True,
                "_pin": dict(pin),
                "_bucket": "asleep",
            }

        if not sessions:
            return None
        target_label = self._voice_agent_label(character)
        live_matches, asleep_matches, closed_matches = [], [], []
        for s in sessions:
            lbl = str(s.get("label") or "").strip()
            if lbl.lower() != target_label.lower():
                continue
            bucket = _session_bucket(s)
            if bucket == "closed":
                closed_matches.append(s)
            elif bucket == "asleep":
                asleep_matches.append(s)
            else:
                live_matches.append(s)
        if live_matches:
            return {**live_matches[0], "_pinned": False, "_bucket": "live"}
        if asleep_matches:
            return {**asleep_matches[0], "_pinned": False, "_bucket": "asleep"}
        if closed_matches:
            return {**closed_matches[0], "_pinned": False, "_bucket": "closed"}
        return None

    def voice_agents_status(self) -> Dict[str, Any]:
        if not self.enabled or not self._connected:
            return {}
        char_ids = self.registry.list_ids() if self.registry is not None else list(VOICE_AGENT_NAMES.keys())
        out: Dict[str, Any] = {}
        for ch in char_ids:
            label = self._voice_agent_label(ch)
            ckey = self._normalize_char_key(ch)
            pin = self.character_agents.get(ckey)
            s = self.find_voice_agent(ch)
            if s:
                entry: Dict[str, Any] = {
                    "label": str(s.get("label") or label),
                    "id": s.get("id"),
                    "bucket": s.get("_bucket"),
                    "status": s.get("activity_status"),
                    "agent_type": s.get("agent_type"),
                    "pinned": bool(pin),
                }
                if pin:
                    entry["pin"] = dict(pin)
                    entry["project"] = pin.get("project") or s.get("project") or ""
                    entry["company"] = pin.get("company") or ""
                    entry["tmux_session"] = pin.get("tmux_session") or s.get("tmux_session") or ""
                out[ch] = entry
            else:
                out[ch] = {"label": label, "id": None, "bucket": "missing", "pinned": bool(pin)}
        return out

    def _wake_session(self, character: str, wake_target: str, agent_name: str, pinned: bool = False) -> Tuple[Optional[str], Optional[Dict[str, Any]]]:
        wake_res = self.call_tool("session_wake", {"target": wake_target})
        wdata = wake_res.get("data") if isinstance(wake_res.get("data"), dict) else {}
        if wdata.get("status") == "pending":
            resp: Dict[str, Any] = {"ok": True, "verified_ok": True, "status": "pending_wake", "agent_name": agent_name, "approval_id": wdata.get("id"), "note": f"Waking {agent_name} in Carnivore requires owner approval."}
            if pinned:
                resp["pinned"] = True
            return None, resp
        if not wake_res.get("ok"):
            err_msg = wake_res.get("error") or wake_res.get("text") or "wake failed"
            prefix = f"Could not wake pinned agent {agent_name}" if pinned else f"Could not wake {agent_name}"
            resp = {"ok": False, "verified_ok": False, "agent_name": agent_name, "error": f"{prefix}: {err_msg}"}
            if pinned:
                resp["pinned"] = True
            return None, resp
        for _ in range(10):
            time.sleep(0.8)
            refreshed = self.find_voice_agent(character)
            if refreshed and refreshed.get("_bucket") == "live":
                return str(refreshed.get("id") or ""), None
        return str(wdata.get("id") or wdata.get("session_id") or wake_target), None

    def dispatch_to_voice_agent(self, character: str, request: str, callback_id: str, notify_port: int = 5077) -> Dict[str, Any]:
        """Route a voice request directly to this character's pinned or dedicated Carnivore agent."""
        if not self.enabled:
            return {"ok": False, "verified_ok": False, "error": "Carnivore MCP is disabled in settings"}
        ckey = self._normalize_char_key(character)
        pin = self.character_agents.get(ckey)
        label = self._voice_agent_label(character)
        wire_char = self._voice_agent_wire_char(character)
        found = self.find_voice_agent(character)

        target_id: Optional[str] = None
        if pin:
            if found and found.get("_bucket") == "live":
                target_id = str(found.get("id") or pin.get("session_id") or "")
            else:
                wake_target = str((found or {}).get("id") or pin.get("session_id") or pin.get("tmux_session") or "")
                target_id, early_resp = self._wake_session(character, wake_target, str(pin.get("label") or label), pinned=True)
                if early_resp is not None:
                    return early_resp
        elif found and found.get("_bucket") == "live":
            target_id = str(found.get("id") or "")
        elif found and found.get("_bucket") in ("asleep", "closed"):
            wake_target = str(found.get("id") or found.get("tmux_session") or "")
            target_id, early_resp = self._wake_session(character, wake_target, label, pinned=False)
            if early_resp is not None:
                return early_resp
        else:
            create_res = self.call_tool("session_create", {"name": label, "project": self.project, "agent_type": self.profile, "launch_profile": self.profile, "placement": "here"})
            cdata = create_res.get("data") if isinstance(create_res.get("data"), dict) else {}
            if cdata.get("status") == "pending":
                return {"ok": True, "verified_ok": True, "status": "pending_create", "agent_name": label, "approval_id": cdata.get("id"), "note": f"Creating the {label} agent in Carnivore is waiting for owner approval."}
            if not create_res.get("ok"):
                return {"ok": False, "verified_ok": False, "agent_name": label, "error": f"Could not create {label} agent: {create_res.get('error') or create_res.get('text')}"}
            target_id = str(cdata.get("id") or cdata.get("session_id") or "")
            time.sleep(2.5)

        if not target_id:
            return {"ok": False, "verified_ok": False, "agent_name": label, "error": f"{label} agent not reachable in Carnivore"}

        wrapped_prompt = (
            f"[CONSUELA_VOICE_DISPATCH character={wire_char} callback_id={callback_id}]\n"
            f"Adam (via {label} voice app): {request}\n\n"
            f"Follow the `consuela-voice-agent` skill (TWO-STEP CALLBACK REQUIRED):\n"
            f"1. IMMEDIATELY BEFORE starting work, call consuela_notify(message=\"<1 short sentence on what you're working on right now>\", "
            f'character="{wire_char}", callback_id="{callback_id}", phase="progress", animation="lookup", in_character=true) '
            f"(or POST http://127.0.0.1:{notify_port}/notify with phase=\"progress\") so Adam hears right away what you're doing.\n"
            f"2. Execute the request completely (Carnivore MCP / `{Path(__file__).resolve().parent / 'ha'}` / tools).\n"
            f"3. When finished (or blocked), call consuela_notify(message=\"<1-2 concise plain-English sentences with the final result>\", "
            f'character="{wire_char}", callback_id="{callback_id}", phase="final", animation="<lookup|no_no|lights_on|lights_off|climate_heat|climate_cool|idle>", in_character=true) '
            f"so {label} pops back out on screen and reports the answer."
        )
        send_res = self.call_tool("session_send_message", {"target": target_id, "text": wrapped_prompt})
        sdata = send_res.get("data") if isinstance(send_res.get("data"), dict) else {}
        return {
            "ok": bool(send_res.get("ok")),
            "verified_ok": bool(send_res.get("ok")),
            "agent_name": label,
            "target": target_id,
            "callback_id": callback_id,
            "status": sdata.get("status") or ("sent" if send_res.get("ok") else "error"),
            "dispatch_result": send_res,
        }

    @staticmethod
    def _compact_payload(obj: Any) -> Any:
        """Shrink large list-bearing Carnivore MCP JSON responses while preserving exact counts."""
        keep_keys = (
            "id", "session_id", "tmux_session", "name", "label", "title", "project",
            "agent_type", "activity_status", "status", "state", "computer", "host",
            "online", "connected", "attention", "reason", "text", "kind", "list",
        )
        if isinstance(obj, dict):
            compact: Dict[str, Any] = {}
            for k, v in obj.items():
                if isinstance(v, list):
                    compact[f"{k}_count"] = len(v)
                    shrunk = []
                    for item in v[:40]:
                        if isinstance(item, dict):
                            slim = {ik: item[ik] for ik in keep_keys if ik in item and item[ik] is not None}
                            shrunk.append(slim or {ik: item[ik] for ik in list(item.keys())[:6]})
                        else:
                            shrunk.append(item)
                    compact[k] = shrunk
                else:
                    compact[k] = v
            raw = json.dumps(compact)
            if len(raw) <= MAX_RESULT_CHARS:
                return compact
            # Second pass: keep counts + top 18 items
            for k, v in list(compact.items()):
                if isinstance(v, list) and len(v) > 18:
                    compact[k] = v[:18]
            return compact
        if isinstance(obj, list):
            return {"count": len(obj), "items": obj[:25]}
        return obj
