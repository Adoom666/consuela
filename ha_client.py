#!/usr/bin/env python3
"""Home Assistant REST client for Consuela.

Reads the Long-Lived Access Token from macOS Keychain (`consuela-ha-token`) —
never stores or prints secrets.
Features:
  - Fetches all controllable entities with HA Area names via `/api/template`
    (stripping unavailable entities and Sonos/sensor config toggle noise).
  - Supports single or multi-entity service calls across mixed domains
    (e.g. light.office_light + switch.office_lamp in one call).
  - Verifies readback state against the requested target state.
"""
from concurrent.futures import ThreadPoolExecutor
import json
import subprocess
import time
from typing import Any, Dict, List, Optional, Union
import requests
from requests.adapters import HTTPAdapter

HA_BASE_URL = "http://homeassistant.local:8123"
HA_KEYCHAIN_SERVICES = ("consuela-ha-token",)
HA_KEYCHAIN_SERVICE = "consuela-ha-token"

CONTROLLABLE_DOMAINS = (
    "light",
    "switch",
    "climate",
    "cover",
    "lock",
    "fan",
    "media_player",
    "scene",
    "script",
    "vacuum",
    "input_boolean",
)

NOISE_SUFFIXES = (
    "_crossfade",
    "_loudness",
    "_tv_autoplay",
    "_ungroup_on_autoplay",
    "_speech_enhancement",
    "_night_sound",
    "_surround_enabled",
    "_sub_enabled",
    "_touch_controls",
    "_status_light",
    "_surround_music_full_volume",
    "_subwoofer_enabled",
    "_motion_sensor",
    "_light_led",
    "_lights_led",
)

_ENTITY_TEMPLATE = (
    "{% set ns = namespace(r=[]) %}"
    "{% for s in "
    + " | list + ".join(f"states.{d}" for d in CONTROLLABLE_DOMAINS)
    + " | list %}"
    "{% if s.state != 'unavailable' %}"
    "{% set ns.r = ns.r + [["
    "s.entity_id, s.name, area_name(s.entity_id) or '', s.state, "
    "s.attributes.get('current_temperature'), s.attributes.get('temperature'), "
    "s.attributes.get('brightness'), s.attributes.get('supported_color_modes'), "
    "s.attributes.get('effect_list')"
    "]] %}"
    "{% endif %}{% endfor %}{{ ns.r | tojson }}"
)

SPECIAL_NOTES = (
    "SMART HOME RULES:\n"
    "- PLURAL ROOM LIGHTS: When the user says '<room> lights' (e.g. 'office lights', 'living room lights'), "
    "include ALL light.* AND light/lamp switch.* entities in that room.\n"
    "- COLOR & EFFECTS: For RGB/tunable bulbs that expose supported_color_modes or effect_list, "
    "call domain='light', service='turn_on' with data={'rgb_color': [r, g, b]}, {'color_temp_kelvin': K}, {'brightness_pct': pct}, or {'effect': 'Name'}.\n"
    "- HONEST READBACK: Always inspect verified_ok in tool results before claiming success or failure.\n"
)


def _get_ha_token() -> str:
    for svc in HA_KEYCHAIN_SERVICES:
        try:
            tok = subprocess.check_output(
                ["/usr/bin/security", "find-generic-password", "-s", svc, "-w"],
                stderr=subprocess.DEVNULL,
                text=True,
            ).strip()
            if tok:
                return tok
        except Exception:
            continue
    return ""


class HomeAssistantClient:
    def __init__(
        self,
        base_url: Optional[str] = None,
        token: Optional[str] = None,
        enabled: bool = True,
    ):
        self.base_url = (base_url if base_url is not None else HA_BASE_URL).strip().rstrip("/")
        if token is not None:
            self._token = str(token).strip()
        elif enabled:
            self._token = _get_ha_token()
        else:
            self._token = ""
        self.enabled = bool(enabled and self.base_url and self._token)
        self._headers = {
            "Content-Type": "application/json",
        }
        if self._token:
            self._headers["Authorization"] = f"Bearer {self._token}"
        self._session = requests.Session()
        adapter = HTTPAdapter(pool_connections=4, pool_maxsize=8)
        self._session.mount("http://", adapter)
        self._session.mount("https://", adapter)
        self._session.headers.update(self._headers)
        self._entities_cache: List[List[Any]] = []
        self._cache_ts: float = 0.0

    @staticmethod
    def test_connection(base_url: str, token: Optional[str]) -> Dict[str, Any]:
        """Read-only live connectivity + auth check against Home Assistant."""
        url = (base_url or "").strip().rstrip("/")
        tok = (token or "").strip()
        if not url:
            return {"ok": False, "entity_count": 0, "message": "Home Assistant URL is empty"}
        if not tok:
            return {"ok": False, "entity_count": 0, "message": "Home Assistant token is not set"}
        headers = {
            "Authorization": f"Bearer {tok}",
            "Content-Type": "application/json",
        }
        try:
            r = requests.post(
                f"{url}/api/template",
                json={"template": _ENTITY_TEMPLATE},
                headers=headers,
                timeout=6,
            )
            if r.status_code == 401:
                return {"ok": False, "entity_count": 0, "message": "HTTP 401 Unauthorized — check access token"}
            if r.status_code >= 400:
                return {"ok": False, "entity_count": 0, "message": f"HTTP {r.status_code} from Home Assistant"}
            rows = json.loads(r.text)
            filtered = [row for row in rows if not str(row[0]).endswith(NOISE_SUFFIXES)]
            return {
                "ok": True,
                "entity_count": len(filtered),
                "message": f"{len(filtered)} controllable entities found",
            }
        except requests.exceptions.Timeout:
            return {"ok": False, "entity_count": 0, "message": f"Timed out connecting to {url}"}
        except requests.exceptions.RequestException as exc:
            return {"ok": False, "entity_count": 0, "message": f"Connection error: {type(exc).__name__}"}
        except Exception as exc:
            return {"ok": False, "entity_count": 0, "message": f"Unexpected error: {type(exc).__name__}"}

    def get_entities(self, force: bool = False) -> List[List[Any]]:
        if not self.enabled:
            return []
        if not force and self._entities_cache and (time.time() - self._cache_ts) < 60:
            return self._entities_cache
        r = self._session.post(
            f"{self.base_url}/api/template",
            json={"template": _ENTITY_TEMPLATE},
            timeout=8,
        )
        r.raise_for_status()
        rows = json.loads(r.text)
        self._entities_cache = [
            row for row in rows if not str(row[0]).endswith(NOISE_SUFFIXES)
        ]
        self._cache_ts = time.time()
        return self._entities_cache

    def get_states(self, force: bool = False) -> List[List[Any]]:
        """Backwards-compatible pre-warm hook."""
        if not self.enabled:
            return []
        return self.get_entities(force=force)

    def get_entity_summary(self) -> str:
        if not self.enabled:
            return ""
        try:
            rows = self.get_entities()
        except Exception:
            return ""
        lines = []
        for row in rows:
            eid, fname, area, st, cur_t, tgt_t, bright = row[:7]
            color_modes = row[7] if len(row) > 7 else None
            effects = row[8] if len(row) > 8 else None
            extra = ""
            if area:
                extra += f" area={area}"
            if eid.startswith("climate."):
                extra += f" cur={cur_t} tgt={tgt_t}"
            elif eid.startswith("light."):
                if bright is not None:
                    pct = int(round(float(bright) * 100 / 255))
                    extra += f" br={pct}%"
                if color_modes:
                    modes = [str(m) for m in color_modes if m not in ("brightness", "onoff")]
                    if modes:
                        extra += f" modes={','.join(modes)}"
                if effects:
                    extra += f" effects={','.join(str(e) for e in effects)}"
            lines.append(f"- {eid} | {fname} | {st}{extra}")
        lines.sort()
        return SPECIAL_NOTES + "AVAILABLE ENTITIES:\n" + "\n".join(lines)

    def get_state(self, entity_id: str) -> Dict[str, Any]:
        if not self.enabled:
            return {"ok": False, "error": "Home Assistant is disabled or not configured"}
        r = self._session.get(
            f"{self.base_url}/api/states/{entity_id}",
            timeout=5,
        )
        if r.status_code == 404:
            return {"ok": False, "error": f"Entity not found: {entity_id}"}
        r.raise_for_status()
        s = r.json()
        attrs = s.get("attributes") or {}
        return {
            "ok": True,
            "entity_id": entity_id,
            "friendly_name": attrs.get("friendly_name", entity_id),
            "state": s.get("state"),
            "current_temperature": attrs.get("current_temperature"),
            "temperature": attrs.get("temperature"),
            "brightness": attrs.get("brightness"),
        }

    @staticmethod
    def _is_verified(service: str, eff_domain: str, after_st: Optional[str]) -> bool:
        if after_st == "unavailable":
            return False
        if service == "turn_off" and after_st not in ("off", None):
            return False
        if service == "turn_on" and eff_domain in ("light", "switch", "fan", "input_boolean") and after_st not in ("on", None):
            return False
        if service == "turn_on" and eff_domain == "climate" and after_st == "off":
            return False
        if service == "lock" and after_st not in ("locked", "locking", None):
            return False
        if service == "unlock" and after_st not in ("unlocked", "unlocking", None):
            return False
        return True

    def _call_one(
        self,
        domain: str,
        service: str,
        entity_id: str,
        data: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        # Always match the entity's real domain for standard power/toggle actions
        # so mixed light.* + switch.* calls never fail on domain mismatch.
        ent_domain = entity_id.split(".", 1)[0] if "." in entity_id else domain
        eff_domain = ent_domain if service in ("turn_on", "turn_off", "toggle") else (domain or ent_domain)

        before = None
        try:
            before = self.get_state(entity_id)
        except Exception:
            pass

        payload: Dict[str, Any] = dict(data or {})
        payload["entity_id"] = entity_id
        # Strip light-only params if targeting a switch
        if eff_domain == "switch":
            for k in ("brightness", "brightness_pct", "color_temp", "color_temp_kelvin", "rgb_color", "rgbw_color", "hs_color", "effect"):
                payload.pop(k, None)

        changed_states: List[Dict[str, Any]] = []
        try:
            r = self._session.post(
                f"{self.base_url}/api/services/{eff_domain}/{service}",
                json=payload,
                timeout=8,
            )
            if r.status_code >= 400:
                return {
                    "ok": False,
                    "verified_ok": False,
                    "entity_id": entity_id,
                    "http_status": r.status_code,
                    "error": r.text[:200],
                }
            try:
                parsed = r.json()
                if isinstance(parsed, list):
                    changed_states = parsed
            except Exception:
                pass
        except Exception as e:
            return {"ok": False, "verified_ok": False, "entity_id": entity_id, "error": str(e)}

        # Fast-path: check if HA already returned the updated state in the POST response,
        # otherwise poll quickly (0.2s steps up to 3.0s) so cloud-push integrations like
        # Tuya (which often push state updates 0.8-2.2s after flipping the physical bulb)
        # verify accurately without slowing down instant local devices!
        after = None
        for item in changed_states:
            if isinstance(item, dict) and item.get("entity_id") == entity_id:
                attrs = item.get("attributes") or {}
                after = {
                    "ok": True,
                    "entity_id": entity_id,
                    "friendly_name": attrs.get("friendly_name", entity_id),
                    "state": item.get("state"),
                    "current_temperature": attrs.get("current_temperature"),
                    "temperature": attrs.get("temperature"),
                    "brightness": attrs.get("brightness"),
                }
                break

        verified_ok = self._is_verified(service, eff_domain, (after or {}).get("state")) if after else False

        deadline = time.monotonic() + 3.0
        while not verified_ok:
            try:
                after = self.get_state(entity_id)
            except Exception:
                pass
            after_st = (after or {}).get("state")
            verified_ok = self._is_verified(service, eff_domain, after_st)
            if verified_ok or after_st == "unavailable" or time.monotonic() >= deadline:
                break
            time.sleep(0.25)

        after_st = (after or {}).get("state")

        return {
            "ok": True,
            "verified_ok": verified_ok,
            "domain": eff_domain,
            "service": service,
            "entity_id": entity_id,
            "before_state": (before or {}).get("state"),
            "before_temperature": (before or {}).get("temperature"),
            "after_state": after_st,
            "after_temperature": (after or {}).get("temperature"),
            "readback": after,
        }

    def call_service(
        self,
        domain: str,
        service: str,
        entity_id: Optional[Union[str, List[str]]] = None,
        entity_ids: Optional[List[str]] = None,
        data: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        if not self.enabled:
            return {"ok": False, "verified_ok": False, "error": "Home Assistant is disabled or not configured"}
        targets: List[str] = []
        if entity_ids:
            targets.extend([str(x).strip() for x in entity_ids if str(x).strip()])
        if isinstance(entity_id, list):
            targets.extend([str(x).strip() for x in entity_id if str(x).strip()])
        elif isinstance(entity_id, str) and entity_id.strip():
            targets.extend([x.strip() for x in entity_id.split(",") if x.strip()])
        # Dedupe preserving order
        seen = set()
        uniq_targets = [t for t in targets if not (t in seen or seen.add(t))]

        if not uniq_targets:
            return {"ok": False, "verified_ok": False, "error": "No entity_id provided"}

        self._cache_ts = 0.0
        if len(uniq_targets) == 1:
            results = [self._call_one(domain, service, uniq_targets[0], data)]
        else:
            with ThreadPoolExecutor(max_workers=min(6, len(uniq_targets))) as pool:
                results = list(pool.map(lambda eid: self._call_one(domain, service, eid, data), uniq_targets))
        all_ok = all(r.get("ok") and r.get("verified_ok") for r in results)
        return {
            "ok": any(r.get("ok") for r in results),
            "verified_ok": all_ok,
            "results": results,
        }
