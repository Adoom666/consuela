#!/usr/bin/env python3
"""Shareable user configuration + macOS Keychain secret store for Consuela.

Non-secret preferences live in `~/.config/consuela/config.json` (mode 0600).
All API tokens and keys are read from and saved to macOS Keychain via
`/usr/bin/security` — NEVER written to JSON, NEVER logged, and NEVER returned
raw over HTTP (only boolean `has_*` flags + Keychain service names).
"""
import getpass
import json
import os
from pathlib import Path
import subprocess
import threading
import uuid
from typing import Any, Dict, Optional, Tuple

SECURITY_BIN = "/usr/bin/security"
DEFAULT_CONFIG_PATH = Path.home() / ".config" / "consuela" / "config.json"

KEYCHAIN_SERVICES: Dict[str, Tuple[str, ...]] = {
    "ha": ("consuela-ha-token",),
    "carnivore": ("consuela-carnivore",),
    "openrouter": ("consuela-openrouter",),
    "deepgram": ("consuela-deepgram",),
}

SECRET_PAYLOAD_FIELDS: Dict[str, str] = {
    "ha_token": "ha",
    "carnivore_token": "carnivore",
    "openrouter_key": "openrouter",
    "deepgram_key": "deepgram",
}

NON_SECRET_DEFAULTS: Dict[str, Any] = {
    "ha_enabled": True,
    "ha_url": "http://homeassistant.local:8123",
    "carnivore_enabled": True,
    "carnivore_url": "http://127.0.0.1:8000/mcp",
    "carnivore_project": "Home",
    "carnivore_profile": "antigravity",
    "openrouter_model": "google/gemini-2.5-flash-lite",
    "character_agents": {},
}

PIN_METADATA_KEYS = ("session_id", "label", "project", "company", "agent_type", "tmux_session")


def _sanitize_pin_entry(raw: Any) -> Optional[Dict[str, str]]:
    """Whitelist non-secret pinned Carnivore session metadata; requires non-empty session_id."""
    if not isinstance(raw, dict):
        return None
    cleaned: Dict[str, str] = {}
    for key in PIN_METADATA_KEYS:
        if key in raw and raw[key] is not None:
            val = str(raw[key]).strip()
            if val:
                cleaned[key] = val
    if not cleaned.get("session_id"):
        return None
    return cleaned


def _sanitize_character_agents(raw: Any) -> Dict[str, Dict[str, str]]:
    if not isinstance(raw, dict):
        return {}
    out: Dict[str, Dict[str, str]] = {}
    for raw_cid, raw_entry in raw.items():
        cid = str(raw_cid or "").strip().lower()
        if not cid:
            continue
        entry = _sanitize_pin_entry(raw_entry)
        if entry:
            out[cid] = entry
    return out


def _keychain_read(service: str) -> Optional[str]:
    """Read a generic password from macOS Keychain without exposing errors/secrets."""
    try:
        res = subprocess.run(
            [SECURITY_BIN, "find-generic-password", "-s", service, "-w"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5.0,
        )
        if res.returncode == 0:
            val = (res.stdout or "").strip()
            if val:
                return val
    except Exception:
        pass
    return None


def _keychain_write(service: str, secret_value: str) -> None:
    """Save or update a generic password in macOS Keychain safely (never logged)."""
    account = getpass.getuser()
    try:
        res = subprocess.run(
            [
                SECURITY_BIN,
                "add-generic-password",
                "-U",
                "-a",
                account,
                "-s",
                service,
                "-w",
                secret_value,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=5.0,
        )
    except Exception as exc:
        raise RuntimeError(f"Failed to invoke macOS Keychain for service '{service}': {type(exc).__name__}") from None
    if res.returncode != 0:
        raise RuntimeError(f"macOS Keychain rejected save for service '{service}' (exit {res.returncode})")


class ConfigStore:
    """Manages `~/.config/consuela/config.json` and Keychain secret resolution."""

    def __init__(self, config_path: Optional[Path] = None):
        self.config_path = Path(config_path) if config_path else DEFAULT_CONFIG_PATH
        self._lock = threading.RLock()
        self._settings: Dict[str, Any] = self._load_settings()

    def _default_settings(self) -> Dict[str, Any]:
        defaults = dict(NON_SECRET_DEFAULTS)
        defaults["character_agents"] = {}
        return defaults

    def _load_settings(self) -> Dict[str, Any]:
        settings = self._default_settings()
        if self.config_path.exists():
            try:
                raw = json.loads(self.config_path.read_text(encoding="utf-8"))
                if isinstance(raw, dict):
                    for key, default_val in NON_SECRET_DEFAULTS.items():
                        if key in raw and raw[key] is not None:
                            if isinstance(default_val, bool):
                                settings[key] = bool(raw[key])
                            elif isinstance(default_val, dict):
                                settings[key] = _sanitize_character_agents(raw[key])
                            else:
                                val = str(raw[key]).strip()
                                if val or key in ("ha_url", "carnivore_url"):
                                    settings[key] = val
            except Exception:
                # Corrupt/unreadable JSON falls back cleanly to safe defaults
                pass
        return settings

    def _write_settings_atomic(self, settings: Dict[str, Any]) -> None:
        # Strict whitelist — never persist any secret key to disk
        clean = {
            "ha_enabled": bool(settings.get("ha_enabled", True)),
            "ha_url": str(settings.get("ha_url", NON_SECRET_DEFAULTS["ha_url"])).strip().rstrip("/"),
            "carnivore_enabled": bool(settings.get("carnivore_enabled", True)),
            "carnivore_url": str(settings.get("carnivore_url", NON_SECRET_DEFAULTS["carnivore_url"])).strip().rstrip("/"),
            "carnivore_project": str(settings.get("carnivore_project") or NON_SECRET_DEFAULTS["carnivore_project"]).strip(),
            "carnivore_profile": str(settings.get("carnivore_profile") or NON_SECRET_DEFAULTS["carnivore_profile"]).strip(),
            "openrouter_model": str(settings.get("openrouter_model") or NON_SECRET_DEFAULTS["openrouter_model"]).strip(),
            "character_agents": _sanitize_character_agents(settings.get("character_agents")),
        }
        parent = self.config_path.parent
        os.makedirs(parent, mode=0o700, exist_ok=True)
        tmp_path = parent / f".config.{uuid.uuid4().hex[:8]}.tmp"
        body = (json.dumps(clean, indent=2) + "\n").encode("utf-8")
        fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            with os.fdopen(fd, "wb") as fp:
                fp.write(body)
                fp.flush()
                os.fsync(fp.fileno())
            os.chmod(str(tmp_path), 0o600)
            os.replace(str(tmp_path), str(self.config_path))
        except Exception:
            try:
                os.unlink(str(tmp_path))
            except OSError:
                pass
            raise

    def get_settings(self) -> Dict[str, Any]:
        with self._lock:
            out = dict(self._settings)
            out["character_agents"] = _sanitize_character_agents(out.get("character_agents"))
            return out

    def get_secret(self, kind: str) -> Tuple[Optional[str], Optional[str]]:
        """Look up a secret by kind ('ha', 'carnivore', 'openrouter', 'deepgram').
        Returns `(secret_value, keychain_service_name)` or `(None, None)`."""
        candidates = KEYCHAIN_SERVICES.get(kind)
        if not candidates:
            raise ValueError(f"Unknown secret kind: {kind}")
        for svc in candidates:
            val = _keychain_read(svc)
            if val:
                return val, svc
        return None, None

    def set_secret(self, kind: str, value: str) -> str:
        candidates = KEYCHAIN_SERVICES.get(kind)
        if not candidates:
            raise ValueError(f"Unknown secret kind: {kind}")
        cleaned = (value or "").strip()
        if not cleaned:
            raise ValueError(f"Refusing to save empty secret for '{kind}'")
        primary_svc = candidates[0]
        _keychain_write(primary_svc, cleaned)
        return primary_svc

    def get_public_config(self) -> Dict[str, Any]:
        """Return safe non-secret config + boolean `has_*` flags and Keychain service names."""
        with self._lock:
            s = dict(self._settings)
        ha_tok, ha_src = self.get_secret("ha")
        cv_tok, cv_src = self.get_secret("carnivore")
        or_tok, or_src = self.get_secret("openrouter")
        dg_tok, dg_src = self.get_secret("deepgram")
        return {
            "ha_enabled": bool(s.get("ha_enabled", True)),
            "ha_url": str(s.get("ha_url", "")),
            "has_ha_token": bool(ha_tok),
            "ha_token_source": ha_src,
            "carnivore_enabled": bool(s.get("carnivore_enabled", True)),
            "carnivore_url": str(s.get("carnivore_url", "")),
            "carnivore_project": str(s.get("carnivore_project", NON_SECRET_DEFAULTS["carnivore_project"])),
            "carnivore_profile": str(s.get("carnivore_profile", NON_SECRET_DEFAULTS["carnivore_profile"])),
            "has_carnivore_token": bool(cv_tok),
            "carnivore_token_source": cv_src,
            "openrouter_model": str(s.get("openrouter_model", NON_SECRET_DEFAULTS["openrouter_model"])),
            "has_openrouter_key": bool(or_tok),
            "openrouter_key_source": or_src,
            "has_deepgram_key": bool(dg_tok),
            "deepgram_key_source": dg_src,
            "character_agents": _sanitize_character_agents(s.get("character_agents")),
        }

    def update(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        """Update non-secret fields in config.json and update Keychain ONLY for non-empty secret fields."""
        if not isinstance(payload, dict):
            raise ValueError("Config payload must be a JSON object")

        with self._lock:
            updated = dict(self._settings)
            if "ha_enabled" in payload:
                updated["ha_enabled"] = bool(payload["ha_enabled"])
            if "ha_url" in payload and payload["ha_url"] is not None:
                updated["ha_url"] = str(payload["ha_url"]).strip().rstrip("/")
            if "carnivore_enabled" in payload:
                updated["carnivore_enabled"] = bool(payload["carnivore_enabled"])
            if "carnivore_url" in payload and payload["carnivore_url"] is not None:
                updated["carnivore_url"] = str(payload["carnivore_url"]).strip().rstrip("/")
            if "carnivore_project" in payload and payload["carnivore_project"] is not None:
                proj = str(payload["carnivore_project"]).strip()
                updated["carnivore_project"] = proj or NON_SECRET_DEFAULTS["carnivore_project"]
            if "carnivore_profile" in payload and payload["carnivore_profile"] is not None:
                prof = str(payload["carnivore_profile"]).strip()
                updated["carnivore_profile"] = prof or NON_SECRET_DEFAULTS["carnivore_profile"]
            if "openrouter_model" in payload and payload["openrouter_model"] is not None:
                mdl = str(payload["openrouter_model"]).strip()
                updated["openrouter_model"] = mdl or NON_SECRET_DEFAULTS["openrouter_model"]
            if "character_agents" in payload:
                ca_patch = payload["character_agents"]
                if not isinstance(ca_patch, dict):
                    raise ValueError("character_agents must be a JSON object")
                merged_ca = _sanitize_character_agents(updated.get("character_agents"))
                for raw_cid, raw_entry in ca_patch.items():
                    cid = str(raw_cid or "").strip().lower()
                    if not cid:
                        continue
                    if (
                        raw_entry is None
                        or raw_entry == ""
                        or (isinstance(raw_entry, dict) and not str(raw_entry.get("session_id") or "").strip())
                    ):
                        merged_ca.pop(cid, None)
                    else:
                        clean_entry = _sanitize_pin_entry(raw_entry)
                        if clean_entry is None:
                            raise ValueError(f"Invalid character_agents entry for '{cid}'")
                        merged_ca[cid] = clean_entry
                updated["character_agents"] = merged_ca

            # Save non-empty secrets to macOS Keychain first so disk isn't mutated on Keychain failure
            for field_name, kind in SECRET_PAYLOAD_FIELDS.items():
                if field_name in payload and payload[field_name] is not None:
                    secret_val = str(payload[field_name]).strip()
                    if secret_val:
                        self.set_secret(kind, secret_val)

            self._write_settings_atomic(updated)
            self._settings = updated

        return self.get_public_config()
