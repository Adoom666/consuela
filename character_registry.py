#!/usr/bin/env python3
"""Modular character plugin registry for Consuela.

Supports built-in characters (`consuela`, `kerry`, `psychonaut`) plus user-installed
modular `.consuelachar` character plugin folders under:
  ~/Library/Application Support/Consuela/characters/<id>/

Plugin bundle layout (`.consuelachar` zip archive):
  character.json         - Manifest (id, name, wake words, prompts, animation modes, ref_text)
  sprites/idle.png       - Required idle sprite (transparent PNG)
  sprites/walk_0..3.png  - Optional walk frames
  sprites/talk_1..3.png  - Optional talk frames
  sprites/think_0..3.png - Optional thinking/action loop frames
  audio/ref_locked.wav   - Optional 5-10s voice reference WAV for Qwen3-TTS cloning
  audio/wake_ack.wav     - Optional instant wake ack clip
  audio/think_loop.wav   - Optional thinking sound loop clip
"""
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import threading
import uuid
import zipfile
from typing import Any, Dict, List, Optional, Tuple

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_PLUGINS_DIR = Path.home() / "Library" / "Application Support" / "Consuela" / "characters"

BUILTIN_IDS = ("consuela", "kerry", "psychonaut")
CHAR_ID_RE = re.compile(r"^[a-z0-9_-]{2,32}$")
HEX_COLOR_RE = re.compile(r"^#?[0-9A-Fa-f]{6}$")

MAX_ZIP_FILE_BYTES = 100 * 1024 * 1024  # 100 MB compressed or uncompressed cap
MAX_ZIP_ENTRIES = 200
ALLOWED_ROOT_FILES = {"character.json", "readme.txt", "readme.md"}
ALLOWED_SPRITE_EXTS = {".png"}
ALLOWED_AUDIO_EXTS = {".wav"}

VALID_THINKING_MODES = {"clean", "shred", "smoke", "custom"}
VALID_PARTICLE_MODES = {"", "inferno", "smoke", "heat", "cool"}
VALID_TALK_MODES = {"lipsync", "calm_poses"}

CONSUELA_REWRITE_PROMPT = (
    "Rewrite the following notification for Mr. Adam as Consuelita, a deadpan cartoon housekeeper. "
    "Keep ALL factual details (names, numbers, errors, status), 1-2 short sentences max (under 24 words), "
    "dry deadpan housekeeper cadence ('Mr. Adam...', occasional 'No... no...' if bad news). "
    "Plain spoken text ONLY, no markdown, no emojis."
)

KERRY_REWRITE_PROMPT = (
    "Rewrite the following notification for Adam as Kerry Shred, a thrash-metal guitar legend. "
    "Keep ALL factual details (names, numbers, errors, status), 1-2 short punchy sentences max (under 24 words), "
    "gruff laid-back thrash-metal badass tone. Plain spoken text ONLY, no markdown, no emojis."
)

PSYCHONAUT_REWRITE_PROMPT = (
    "Rewrite the following notification for Adam as Psychonaut, a super stoned pothead astronaut floating in orbit. "
    "Keep ALL factual details (names, numbers, errors, status), 1-2 short sentences max (under 24 words), "
    "spacey hazy laid-back stoner-astronaut cadence ('Whoa... duuude...', 'Mission control...', 'Far out, man...'). "
    "Plain spoken text ONLY, no markdown, no emojis."
)

PORTABLE_MANIFEST_FIELDS = (
    "id",
    "name",
    "subtitle",
    "aliases",
    "wake_words",
    "wake_hint",
    "ack_text",
    "dispatch_ack",
    "pending_ack",
    "default_say",
    "carnivore_agent_name",
    "system_prompt",
    "rewrite_prompt",
    "thinking_mode",
    "particle_mode",
    "talk_mode",
    "glow_color_hex",
    "ref_text",
)


def _existing_paths(paths: List[Path]) -> List[str]:
    return [str(p) for p in paths if p.is_file()]


def _existing_path(path: Path) -> str:
    return str(path) if path.is_file() else ""


def _sorted_numbered_pngs(sprite_dir: Path, prefix: str) -> List[str]:
    if not sprite_dir.is_dir():
        return []
    matches: List[Tuple[int, str]] = []
    pat = re.compile(rf"^{re.escape(prefix)}_(\d+)\.png$", re.IGNORECASE)
    for child in sprite_dir.iterdir():
        if not child.is_file():
            continue
        m = pat.match(child.name)
        if m:
            matches.append((int(m.group(1)), str(child)))
    matches.sort(key=lambda pair: pair[0])
    return [p for _, p in matches]


def _slugify_id(name: str) -> str:
    slug = re.sub(r"[^a-z0-9_-]+", "_", (name or "").strip().lower())
    slug = re.sub(r"_+", "_", slug).strip("_-")
    if len(slug) < 2:
        slug = (slug + "_bot")[:32]
    return slug[:32]


def _normalize_hex_color(raw: Any, default: str = "#33E0FF") -> str:
    s = str(raw or "").strip()
    if HEX_COLOR_RE.match(s):
        return s if s.startswith("#") else "#" + s
    return default


def _default_system_prompt(name: str, subtitle: str) -> str:
    desc = f"{name} ({subtitle})" if subtitle else name
    return (
        f"You are {desc}, acting as Adam's Home Assistant and Carnivore voice assistant.\n\n"
        "VOICE & PERSONALITY RULES (STRICT):\n"
        "1. Reply in 1 short punchy sentence (up to 2 short sentences / 25 words max when summarizing details).\n"
        "2. Stay 100% in character at all times — never sound like a generic polite robot.\n"
        "3. ALWAYS execute requested Home Assistant or Carnivore actions using your tools before replying.\n"
        "4. HONEST READBACK: Check `verified_ok` / `ok` in tool results. Only claim something failed if false.\n"
        "5. Output PLAIN SPOKEN TEXT ONLY — no markdown, no asterisks, no emojis, no stage directions.\n"
    )


def _default_rewrite_prompt(name: str, subtitle: str) -> str:
    desc = f"{name} ({subtitle})" if subtitle else name
    return (
        f"Rewrite the following notification for Adam in character as {desc}. "
        "Keep ALL factual details (names, numbers, errors, status), 1-2 short sentences max (under 24 words). "
        "Plain spoken text ONLY, no markdown, no emojis."
    )


def _build_builtin_manifests() -> Dict[str, Dict[str, Any]]:
    sprites_root = BASE_DIR / "assets" / "sprites"
    audio_root = BASE_DIR / "assets" / "audio"
    ref_root = BASE_DIR / "assets" / "ref"

    consuela_ref = ref_root / "consuela_ref_locked.wav"
    kerry_ref = ref_root / "kerry_ref_locked.wav"
    psycho_ref = ref_root / "psychonaut_ref_locked.wav"

    return {
        "consuela": {
            "id": "consuela",
            "name": "Consuelita",
            "subtitle": "Deadpan Housekeeper",
            "builtin": True,
            "aliases": ["consuelita", "consuela", "housekeeper", "maid"],
            "wake_words": ["consuelita", "consuela", "hey consuela"],
            "wake_hint": "say 'Consuela'",
            "ack_text": "Sí?",
            "dispatch_ack": "Okay, Mr. Adam.",
            "pending_ack": "Approve in Carnivore, Mr. Adam. Then I do.",
            "default_say": "No... no... No English.",
            "carnivore_agent_name": "Consuela",
            "wire_character": "consuela",
            "system_prompt": "",  # Built-in prompt lives in brain.py (kept in sync)
            "rewrite_prompt": CONSUELA_REWRITE_PROMPT,
            "thinking_mode": "clean",
            "particle_mode": "",
            "talk_mode": "lipsync",
            "glow_color_hex": "#7CC6FE",
            "ref_text": "No, no, no, Mr. Adam. I turn off the office lights. We need more lemon polish.",
            "ref_audio_path": _existing_path(consuela_ref),
            "has_voice_ref": consuela_ref.is_file() and consuela_ref.stat().st_size > 512,
            "sprite_dir": str(sprites_root),
            "idle_path": _existing_path(sprites_root / "idle.png"),
            "walk_paths": _sorted_numbered_pngs(sprites_root, "walk"),
            "talk_paths": _sorted_numbered_pngs(sprites_root, "talk"),
            "think_paths": _sorted_numbered_pngs(sprites_root, "clean"),
            "wake_ack_path": _existing_path(audio_root / "si.wav"),
            "think_loop_path": "",
        },
        "kerry": {
            "id": "kerry",
            "name": "Kerry Shred",
            "subtitle": "Thrash Metal Legend",
            "builtin": True,
            "aliases": ["kerry", "kerry shred", "carrie", "carey", "shredder"],
            "wake_words": ["hey kerry", "kerry", "kerry shred"],
            "wake_hint": "say 'Hey Kerry'",
            "ack_text": "Yeah?",
            "dispatch_ack": "On it, man.",
            "pending_ack": "Approve that in Carnivore, man. I'm on it.",
            "default_say": "No way, man.",
            "carnivore_agent_name": "Kerry",
            "wire_character": "kerry",
            "system_prompt": "",
            "rewrite_prompt": KERRY_REWRITE_PROMPT,
            "thinking_mode": "shred",
            "particle_mode": "inferno",
            "talk_mode": "lipsync",
            "glow_color_hex": "#FF4D2E",
            "ref_text": "This guy knows my name, he knows my band, and we haven't toured that much. This is like...",
            "ref_audio_path": _existing_path(kerry_ref),
            "has_voice_ref": kerry_ref.is_file() and kerry_ref.stat().st_size > 512,
            "sprite_dir": str(sprites_root / "kerry"),
            "idle_path": _existing_path(sprites_root / "kerry" / "idle.png"),
            "walk_paths": _sorted_numbered_pngs(sprites_root / "kerry", "walk"),
            "talk_paths": _sorted_numbered_pngs(sprites_root / "kerry", "talk"),
            "think_paths": _sorted_numbered_pngs(sprites_root / "kerry", "shred"),
            "wake_ack_path": _existing_path(audio_root / "kerry_yeah.wav"),
            "think_loop_path": "",
        },
        "psychonaut": {
            "id": "psychonaut",
            "name": "Spaceman",
            "subtitle": "Stoned Astronaut",
            "builtin": True,
            "aliases": ["spaceman", "psycho", "psychonaught", "psychoknot", "astronaut"],
            "wake_words": ["spaceman", "hey spaceman", "psychonaut"],
            "wake_hint": "say 'Spaceman'",
            "ack_text": "Whoa...",
            "dispatch_ack": "On it, dude.",
            "pending_ack": "Whoa, dude, approve that in Carnivore and I'll float right back.",
            "default_say": "Whoa... duuude, I totally spaced out on that one.",
            "carnivore_agent_name": "Spaceman",
            "wire_character": "spaceman",
            "system_prompt": "",
            "rewrite_prompt": PSYCHONAUT_REWRITE_PROMPT,
            "thinking_mode": "smoke",
            "particle_mode": "smoke",
            "talk_mode": "calm_poses",
            "glow_color_hex": "#8B6CFF",
            "ref_text": "Whoa, dude, everything up here hums in slow motion.",
            "ref_audio_path": _existing_path(psycho_ref),
            "has_voice_ref": psycho_ref.is_file() and psycho_ref.stat().st_size > 512,
            "sprite_dir": str(sprites_root / "psychonaut"),
            "idle_path": _existing_path(sprites_root / "psychonaut" / "idle.png"),
            "walk_paths": _sorted_numbered_pngs(sprites_root / "psychonaut", "walk"),
            "talk_paths": _sorted_numbered_pngs(sprites_root / "psychonaut", "talk"),
            "think_paths": _sorted_numbered_pngs(sprites_root / "psychonaut", "think"),
            "wake_ack_path": _existing_path(audio_root / "psychonaut_whoa.wav"),
            "think_loop_path": _existing_path(audio_root / "psychonaut_cough.wav"),
        },
    }


def _load_plugin_dir(plugin_dir: Path) -> Optional[Dict[str, Any]]:
    manifest_file = plugin_dir / "character.json"
    if not manifest_file.is_file():
        return None
    try:
        raw = json.loads(manifest_file.read_text(encoding="utf-8"))
    except Exception:
        return None
    if not isinstance(raw, dict):
        return None

    cid = str(raw.get("id") or plugin_dir.name).strip().lower()
    if not CHAR_ID_RE.match(cid) or cid in BUILTIN_IDS:
        return None

    name = str(raw.get("name") or cid.replace("_", " ").replace("-", " ").title()).strip()
    subtitle = str(raw.get("subtitle") or "").strip()

    wake_words_raw = raw.get("wake_words")
    if isinstance(wake_words_raw, list):
        wake_words = [str(w).strip().lower() for w in wake_words_raw if str(w).strip()]
    else:
        wake_words = []
    if not wake_words:
        wake_words = [f"hey {name.lower()}", cid]

    aliases_raw = raw.get("aliases")
    if isinstance(aliases_raw, list):
        aliases = [str(a).strip().lower() for a in aliases_raw if str(a).strip()]
    else:
        aliases = []

    wake_hint = str(raw.get("wake_hint") or f"say '{wake_words[0]}'").strip()
    ack_text = str(raw.get("ack_text") or "Yes?").strip()
    dispatch_ack = str(raw.get("dispatch_ack") or "On it.").strip()
    pending_ack = str(raw.get("pending_ack") or "Approve that in Carnivore and I'll handle it.").strip()
    default_say = str(raw.get("default_say") or "Something went sideways on that one.").strip()
    carnivore_agent_name = str(raw.get("carnivore_agent_name") or name).strip()

    thinking_mode = str(raw.get("thinking_mode") or "custom").strip().lower()
    if thinking_mode not in VALID_THINKING_MODES:
        thinking_mode = "custom"
    particle_mode = str(raw.get("particle_mode") or "").strip().lower()
    if particle_mode not in VALID_PARTICLE_MODES:
        particle_mode = ""
    talk_mode = str(raw.get("talk_mode") or "lipsync").strip().lower()
    if talk_mode not in VALID_TALK_MODES:
        talk_mode = "lipsync"

    glow_color_hex = _normalize_hex_color(raw.get("glow_color_hex"), default="#33E0FF")
    system_prompt = str(raw.get("system_prompt") or "").strip() or _default_system_prompt(name, subtitle)
    rewrite_prompt = str(raw.get("rewrite_prompt") or "").strip() or _default_rewrite_prompt(name, subtitle)
    ref_text = str(raw.get("ref_text") or "").strip()

    sprite_dir = plugin_dir / "sprites"
    audio_dir = plugin_dir / "audio"
    ref_audio = audio_dir / "ref_locked.wav"
    has_voice_ref = ref_audio.is_file() and ref_audio.stat().st_size > 512

    return {
        "id": cid,
        "name": name,
        "subtitle": subtitle,
        "builtin": False,
        "aliases": aliases,
        "wake_words": wake_words,
        "wake_hint": wake_hint,
        "ack_text": ack_text,
        "dispatch_ack": dispatch_ack,
        "pending_ack": pending_ack,
        "default_say": default_say,
        "carnivore_agent_name": carnivore_agent_name,
        "wire_character": cid,
        "system_prompt": system_prompt,
        "rewrite_prompt": rewrite_prompt,
        "thinking_mode": thinking_mode,
        "particle_mode": particle_mode,
        "talk_mode": talk_mode,
        "glow_color_hex": glow_color_hex,
        "ref_text": ref_text,
        "ref_audio_path": _existing_path(ref_audio),
        "has_voice_ref": has_voice_ref,
        "sprite_dir": str(sprite_dir),
        "idle_path": _existing_path(sprite_dir / "idle.png"),
        "walk_paths": _sorted_numbered_pngs(sprite_dir, "walk"),
        "talk_paths": _sorted_numbered_pngs(sprite_dir, "talk"),
        "think_paths": _sorted_numbered_pngs(sprite_dir, "think"),
        "wake_ack_path": _existing_path(audio_dir / "wake_ack.wav"),
        "think_loop_path": _existing_path(audio_dir / "think_loop.wav"),
        "plugin_dir": str(plugin_dir),
    }


def _validate_and_map_zip(zf: zipfile.ZipFile) -> Tuple[List[Tuple[zipfile.ZipInfo, str]], zipfile.ZipInfo]:
    """Strictly validate every ZipInfo entry against Zip Slip, symlinks, zip bombs, and disallowed extensions.
    Returns `(entries_to_extract, manifest_zip_info)` where each mapped relative path is normalized."""
    infos = zf.infolist()
    if not infos:
        raise ValueError("Archive is empty")
    if len(infos) > MAX_ZIP_ENTRIES:
        raise ValueError(f"Archive contains too many entries (max {MAX_ZIP_ENTRIES})")

    total_uncompressed = 0
    raw_file_entries: List[Tuple[zipfile.ZipInfo, PurePosixPath]] = []

    for info in infos:
        fname = info.filename
        if "\\" in fname:
            raise ValueError(f"Invalid backslash in archive path: {fname!r}")
        if fname.startswith("/") or fname.startswith("~"):
            raise ValueError(f"Absolute path rejected in archive: {fname!r}")
        # Reject drive letters like C:...
        if ":" in fname.split("/", 1)[0]:
            raise ValueError(f"Drive-prefixed path rejected in archive: {fname!r}")

        # Inspect POSIX parts before stripping anything
        parts = [p for p in fname.split("/") if p != ""]
        if any(p in ("..", ".") for p in parts):
            raise ValueError(f"Path traversal rejected in archive: {fname!r}")

        # Reject symlinks and special device/FIFO entries
        unix_mode = (info.external_attr >> 16) & 0o170000
        if unix_mode and unix_mode not in (stat.S_IFREG, stat.S_IFDIR):
            raise ValueError(f"Symlink or special file rejected in archive: {fname!r}")

        total_uncompressed += int(info.file_size or 0)
        if total_uncompressed > MAX_ZIP_FILE_BYTES:
            raise ValueError("Archive exceeds 100 MB uncompressed size limit")

        if info.is_dir():
            continue
        if not parts:
            continue
        # Ignore harmless macOS Finder zip metadata after verifying no traversal/symlinks
        if parts[0] == "__MACOSX" or parts[-1] == ".DS_Store":
            continue

        raw_file_entries.append((info, PurePosixPath(*parts)))

    if not raw_file_entries:
        raise ValueError("Archive contains no character files")

    # Allow optional single top-level wrapper folder if character.json is not at root
    has_root_manifest = any(len(p.parts) == 1 and p.parts[0] == "character.json" for _, p in raw_file_entries)
    strip_prefix: Optional[str] = None
    if not has_root_manifest:
        first_parts = {p.parts[0] for _, p in raw_file_entries}
        if len(first_parts) == 1:
            candidate = next(iter(first_parts))
            if any(len(p.parts) == 2 and p.parts[1] == "character.json" for _, p in raw_file_entries):
                strip_prefix = candidate

    mapped: List[Tuple[zipfile.ZipInfo, str]] = []
    manifest_info: Optional[zipfile.ZipInfo] = None

    for info, posix_path in raw_file_entries:
        rel_parts = list(posix_path.parts[1:]) if strip_prefix else list(posix_path.parts)
        if not rel_parts:
            continue
        if any(p in ("..", ".") or p.startswith(".") for p in rel_parts):
            raise ValueError(f"Hidden or unsafe path rejected: {'/'.join(rel_parts)!r}")

        rel_str = "/".join(rel_parts)
        ext = PurePosixPath(rel_str).suffix.lower()

        if len(rel_parts) == 1:
            if rel_parts[0].lower() not in ALLOWED_ROOT_FILES:
                raise ValueError(f"Disallowed file at archive root: {rel_str!r}")
            if rel_parts[0] == "character.json":
                manifest_info = info
        elif len(rel_parts) == 2 and rel_parts[0] == "sprites":
            if ext not in ALLOWED_SPRITE_EXTS:
                raise ValueError(f"Disallowed file in sprites/: {rel_str!r} (only .png allowed)")
        elif len(rel_parts) == 2 and rel_parts[0] == "audio":
            if ext not in ALLOWED_AUDIO_EXTS:
                raise ValueError(f"Disallowed file in audio/: {rel_str!r} (only .wav allowed)")
        else:
            raise ValueError(f"Disallowed path in archive: {rel_str!r}")

        mapped.append((info, rel_str))

    if manifest_info is None:
        raise ValueError("Archive is missing required character.json manifest")

    return mapped, manifest_info


class CharacterRegistry:
    """Thread-safe registry for built-in + modular user character plugins."""

    def __init__(self, plugins_dir: Optional[Path] = None):
        self.plugins_dir = Path(plugins_dir) if plugins_dir else DEFAULT_PLUGINS_DIR
        self._lock = threading.RLock()
        self._characters: Dict[str, Dict[str, Any]] = {}
        self._order: List[str] = []
        self._alias_map: Dict[str, str] = {}
        self.reload()

    def reload(self) -> List[Dict[str, Any]]:
        """Scan built-ins + `plugins_dir/*/character.json` and rebuild alias lookup table."""
        builtins = _build_builtin_manifests()
        chars: Dict[str, Dict[str, Any]] = {}
        order: List[str] = []

        for cid in BUILTIN_IDS:
            chars[cid] = builtins[cid]
            order.append(cid)

        if self.plugins_dir.is_dir():
            for child in sorted(self.plugins_dir.iterdir(), key=lambda p: p.name.lower()):
                if not child.is_dir() or child.name.startswith("."):
                    continue
                loaded = _load_plugin_dir(child)
                if loaded and loaded["id"] not in chars:
                    chars[loaded["id"]] = loaded
                    order.append(loaded["id"])

        alias_map: Dict[str, str] = {}
        # Register built-ins first so plugins cannot hijack built-in names/aliases
        for cid in order:
            c = chars[cid]
            candidates = [
                cid,
                str(c.get("name") or ""),
                str(c.get("carnivore_agent_name") or ""),
                str(c.get("wire_character") or ""),
            ]
            candidates.extend(c.get("aliases") or [])
            candidates.extend(c.get("wake_words") or [])
            for raw_alias in candidates:
                key = str(raw_alias or "").strip().lower()
                if key and key not in alias_map:
                    alias_map[key] = cid

        with self._lock:
            self._characters = chars
            self._order = order
            self._alias_map = alias_map
            return [dict(self._characters[cid]) for cid in self._order]

    def list_ids(self) -> List[str]:
        with self._lock:
            return list(self._order)

    def list_manifests(self) -> List[Dict[str, Any]]:
        with self._lock:
            return [dict(self._characters[cid]) for cid in self._order]

    def normalize_character(self, raw: Optional[str]) -> str:
        key = (raw or "consuela").strip().lower()
        if not key:
            return "consuela"
        with self._lock:
            if key in self._characters:
                return key
            return self._alias_map.get(key, "consuela")

    def get_character(self, char_id: str) -> Dict[str, Any]:
        cid = self.normalize_character(char_id)
        with self._lock:
            return dict(self._characters[cid])

    def get_voice_spec(self, char_id: str) -> Tuple[str, str]:
        """Return `(ref_audio_path, ref_text)` for `char_id`, falling back to Consuela's locked voice."""
        with self._lock:
            cid = self.normalize_character(char_id)
            c = self._characters.get(cid)
            if c:
                ref_path = str(c.get("ref_audio_path") or "")
                if ref_path and os.path.isfile(ref_path) and os.path.getsize(ref_path) > 512:
                    ref_txt = str(c.get("ref_text") or "").strip() or "Hello, I am ready to help."
                    return ref_path, ref_txt
            consuela = self._characters["consuela"]
            return str(consuela["ref_audio_path"]), str(consuela["ref_text"])

    def export_plugin(self, char_id: str, dest_path: str) -> Dict[str, Any]:
        """Package a built-in or plugin character cleanly into a portable `.consuelachar` zip bundle."""
        raw_cid = (char_id or "").strip().lower()
        if not raw_cid:
            raise ValueError("character_id is required")
        with self._lock:
            cid = raw_cid if raw_cid in self._characters else self._alias_map.get(raw_cid)
            if not cid or cid not in self._characters:
                raise KeyError(f"Unknown character: {char_id}")
            c = dict(self._characters[cid])

        if not dest_path or not str(dest_path).strip():
            raise ValueError("dest_path is required")
        out_path = Path(str(dest_path).strip()).expanduser()
        if out_path.suffix == "":
            out_path = out_path.with_suffix(".consuelachar")
        out_path.parent.mkdir(parents=True, exist_ok=True)

        # Build clean portable manifest (no local machine paths)
        portable: Dict[str, Any] = {k: c.get(k) for k in PORTABLE_MANIFEST_FIELDS if k in c}
        # Fill built-in system prompts dynamically if empty so exported built-ins are self-contained
        if not portable.get("system_prompt"):
            try:
                from brain import CHARACTER_PROMPTS
                portable["system_prompt"] = CHARACTER_PROMPTS.get(cid, "")
            except Exception:
                portable["system_prompt"] = _default_system_prompt(c["name"], c.get("subtitle", ""))

        tmp_zip = out_path.parent / f".{out_path.name}.{uuid.uuid4().hex[:6]}.tmp"
        file_count = 0
        try:
            with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                zf.writestr("character.json", json.dumps(portable, indent=2) + "\n")
                file_count += 1

                def add_file(src: str, arcname: str) -> None:
                    nonlocal file_count
                    if src and os.path.isfile(src):
                        zf.write(src, arcname=arcname)
                        file_count += 1

                add_file(c.get("idle_path", ""), "sprites/idle.png")
                for idx, p in enumerate(c.get("walk_paths") or []):
                    add_file(p, f"sprites/walk_{idx}.png")
                for idx, p in enumerate(c.get("talk_paths") or [], start=1):
                    add_file(p, f"sprites/talk_{idx}.png")
                for idx, p in enumerate(c.get("think_paths") or []):
                    add_file(p, f"sprites/think_{idx}.png")

                add_file(c.get("ref_audio_path", ""), "audio/ref_locked.wav")
                add_file(c.get("wake_ack_path", ""), "audio/wake_ack.wav")
                add_file(c.get("think_loop_path", ""), "audio/think_loop.wav")

            os.replace(str(tmp_zip), str(out_path))
        except Exception:
            try:
                os.unlink(str(tmp_zip))
            except OSError:
                pass
            raise

        return {
            "ok": True,
            "character_id": cid,
            "path": str(out_path),
            "bytes": out_path.stat().st_size,
            "files": file_count,
        }

    def import_plugin(self, src_path: str) -> Dict[str, Any]:
        """Validate and unpack a `.consuelachar` (zip) plugin into `plugins_dir/<id>/`."""
        if not src_path or not str(src_path).strip():
            raise ValueError("path is required")
        src = Path(str(src_path).strip()).expanduser()
        if not src.is_file():
            raise FileNotFoundError(f"Plugin archive not found: {src}")
        if src.stat().st_size > MAX_ZIP_FILE_BYTES:
            raise ValueError("Plugin archive exceeds 100 MB size limit")
        if not zipfile.is_zipfile(src):
            raise ValueError("File is not a valid .consuelachar zip archive")

        self.plugins_dir.mkdir(parents=True, exist_ok=True)

        with zipfile.ZipFile(src, "r") as zf:
            mapped_entries, manifest_info = _validate_and_map_zip(zf)

            try:
                raw_manifest = json.loads(zf.read(manifest_info).decode("utf-8"))
            except Exception as exc:
                raise ValueError(f"Invalid character.json in archive: {exc}") from None

            if not isinstance(raw_manifest, dict):
                raise ValueError("character.json must contain a JSON object")

            cid = str(raw_manifest.get("id") or "").strip().lower()
            if not CHAR_ID_RE.match(cid):
                raise ValueError(
                    f"Invalid character id {cid!r}: must match ^[a-z0-9_-]{{2,32}}$"
                )
            if cid in BUILTIN_IDS:
                raise ValueError(
                    f"Cannot overwrite built-in character '{cid}'. "
                    f"Change 'id' in character.json to import as a custom plugin."
                )

            # Stage extraction into a fresh directory inside plugins_dir with bounded writes
            stage_dir = self.plugins_dir / f".import_{cid}_{uuid.uuid4().hex[:8]}"
            stage_dir.mkdir(parents=True, exist_ok=False)
            stage_resolved = stage_dir.resolve()
            bytes_written = 0

            try:
                for info, rel_str in mapped_entries:
                    dest = (stage_dir / rel_str).resolve()
                    try:
                        dest.relative_to(stage_resolved)
                    except ValueError:
                        raise ValueError(f"Unsafe extraction target rejected: {rel_str!r}") from None
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    header = bytearray()
                    with zf.open(info, "r") as rfp, open(dest, "wb") as wfp:
                        while True:
                            chunk = rfp.read(65536)
                            if not chunk:
                                break
                            bytes_written += len(chunk)
                            if bytes_written > MAX_ZIP_FILE_BYTES:
                                raise ValueError("Archive decompressed size exceeded 100 MB limit")
                            if len(header) < 12:
                                header.extend(chunk[: 12 - len(header)])
                            wfp.write(chunk)
                    lower_rel = rel_str.lower()
                    if lower_rel.startswith("sprites/") and lower_rel.endswith(".png"):
                        if bytes(header[:8]) != b"\x89PNG\r\n\x1a\n":
                            raise ValueError(f"Invalid PNG image header: {rel_str}")
                    elif lower_rel.startswith("audio/") and lower_rel.endswith(".wav"):
                        if len(header) < 12 or bytes(header[:4]) != b"RIFF" or bytes(header[8:12]) != b"WAVE":
                            raise ValueError(f"Invalid WAV audio header: {rel_str}")

                # Normalize sanitized id in extracted character.json
                raw_manifest["id"] = cid
                (stage_dir / "character.json").write_text(
                    json.dumps(raw_manifest, indent=2) + "\n", encoding="utf-8"
                )

                target_dir = self.plugins_dir / cid
                if target_dir.exists():
                    shutil.rmtree(target_dir)
                os.replace(str(stage_dir), str(target_dir))
            except Exception:
                shutil.rmtree(stage_dir, ignore_errors=True)
                raise

        self.reload()
        return {
            "ok": True,
            "character": self.get_character(cid),
            "dir": str(self.plugins_dir / cid),
        }

    def create_template(self, name: str, wake_word: str = "") -> Dict[str, Any]:
        """Create a starter character plugin folder in `plugins_dir/<slug>/`."""
        clean_name = (name or "").strip()
        if not clean_name:
            raise ValueError("Character name is required")

        base_slug = _slugify_id(clean_name)
        slug = base_slug
        self.plugins_dir.mkdir(parents=True, exist_ok=True)

        with self._lock:
            existing = set(self._characters.keys()) | set(BUILTIN_IDS)
        if slug in existing or (self.plugins_dir / slug).exists():
            suffix = 2
            while True:
                cand = f"{base_slug[:28]}_{suffix}"
                if cand not in existing and not (self.plugins_dir / cand).exists():
                    slug = cand
                    break
                suffix += 1

        clean_wake = (wake_word or "").strip().lower()
        wake_words = []
        if clean_wake:
            wake_words.append(clean_wake)
        for cand in (f"hey {clean_name.lower()}", clean_name.lower()):
            if cand not in wake_words:
                wake_words.append(cand)

        target_dir = self.plugins_dir / slug
        sprites_dir = target_dir / "sprites"
        audio_dir = target_dir / "audio"
        sprites_dir.mkdir(parents=True, exist_ok=True)
        audio_dir.mkdir(parents=True, exist_ok=True)

        manifest = {
            "id": slug,
            "name": clean_name,
            "subtitle": "Custom Character",
            "aliases": [clean_name.lower(), slug],
            "wake_words": wake_words,
            "wake_hint": f"say '{wake_words[0]}'",
            "ack_text": "Yes?",
            "dispatch_ack": "On it, boss.",
            "pending_ack": f"{clean_name} is working on it.",
            "default_say": "Hey there.",
            "carnivore_agent_name": clean_name,
            "system_prompt": _default_system_prompt(clean_name, "Custom Character"),
            "rewrite_prompt": _default_rewrite_prompt(clean_name, "Custom Character"),
            "thinking_mode": "custom",
            "particle_mode": "",
            "talk_mode": "lipsync",
            "glow_color_hex": "#33E0FF",
            "ref_text": "",
        }
        (target_dir / "character.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
        )

        # Copy starter idle.png placeholder if available so the character is immediately usable
        starter_idle = BASE_DIR / "assets" / "sprites" / "idle.png"
        if starter_idle.is_file():
            shutil.copy2(str(starter_idle), str(sprites_dir / "idle.png"))

        readme = (
            f"Consuela Character Plugin: {clean_name} (id: {slug})\n"
            "========================================================\n\n"
            "1. SPRITES (transparent PNGs in ./sprites/):\n"
            "   - idle.png           (required standing pose)\n"
            "   - walk_0.png .. walk_3.png   (optional walk cycle)\n"
            "   - talk_1.png .. talk_3.png   (optional lip-sync / talk poses)\n"
            "   - think_0.png .. think_3.png (optional thinking animation frames)\n\n"
            "2. VOICE CLONE (optional, in ./audio/):\n"
            "   - Drop a clean 5-10 second mono WAV clip as audio/ref_locked.wav\n"
            "   - Set 'ref_text' in character.json to the EXACT spoken transcript of that WAV.\n"
            "   - Optional instant SFX: audio/wake_ack.wav and audio/think_loop.wav\n\n"
            "3. PERSONALITY:\n"
            "   - Edit system_prompt, rewrite_prompt, wake_words, glow_color_hex, and\n"
            "     carnivore_agent_name in character.json.\n\n"
            "4. SHARE:\n"
            "   - Open Consuela Settings -> Characters & Plugins -> Export Selected...\n"
            "     to create a single shareable .consuelachar bundle!\n"
        )
        (target_dir / "README.txt").write_text(readme, encoding="utf-8")

        self.reload()
        return {
            "ok": True,
            "character": self.get_character(slug),
            "dir": str(target_dir),
        }

    def delete_plugin(self, char_id: str) -> Dict[str, Any]:
        """Delete a custom character plugin folder (refuses built-in characters)."""
        cid = (char_id or "").strip().lower()
        if not cid:
            raise ValueError("character_id is required")
        if cid in BUILTIN_IDS:
            raise ValueError(f"Cannot delete built-in character '{cid}'")
        if not CHAR_ID_RE.match(cid):
            raise ValueError(f"Invalid character_id: {cid!r}")

        target_dir = (self.plugins_dir / cid).resolve()
        root_resolved = self.plugins_dir.resolve()
        if target_dir.parent != root_resolved:
            raise ValueError("Refusing to delete path outside plugins directory")
        if not target_dir.is_dir():
            raise FileNotFoundError(f"Plugin '{cid}' not found")

        shutil.rmtree(target_dir)
        self.reload()
        return {"ok": True, "deleted": cid}
