#!/usr/bin/env python3
"""Validate and pack a Consuela character directory into a portable `.consuelachar` zip bundle."""
import argparse
import json
from pathlib import Path
import re
import zipfile

CHAR_ID_RE = re.compile(r"^[a-z0-9_-]{2,32}$")
BUILTIN_IDS = {"consuela", "kerry", "psychonaut"}
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def validate_png(path: Path) -> None:
    head = path.read_bytes()[:8]
    if head != PNG_MAGIC:
        raise ValueError(f"{path} is not a valid PNG (bad magic header)")


def validate_wav(path: Path) -> None:
    head = path.read_bytes()[:12]
    if not (head[:4] == b"RIFF" and head[8:12] == b"WAVE"):
        raise ValueError(f"{path} is not a valid WAV (bad RIFF/WAVE header)")


def main() -> None:
    ap = argparse.ArgumentParser(description="Validate and pack a .consuelachar character bundle.")
    ap.add_argument("--char-dir", required=True, help="Folder containing character.json, sprites/, audio/")
    ap.add_argument("--out", required=True, help="Output .consuelachar file path")
    args = ap.parse_args()

    char_dir = Path(args.char_dir).resolve()
    manifest_path = char_dir / "character.json"
    if not manifest_path.is_file():
        raise SystemExit(f"ERROR: Missing {manifest_path}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    cid = str(manifest.get("id") or "").strip().lower()
    if not CHAR_ID_RE.match(cid):
        raise SystemExit(f"ERROR: Invalid id '{cid}' (must match ^[a-z0-9_-]{{2,32}}$)")
    if cid in BUILTIN_IDS:
        raise SystemExit(f"ERROR: id '{cid}' collides with a built-in character")
    if not str(manifest.get("name") or "").strip():
        raise SystemExit("ERROR: Missing 'name' in character.json")
    wake_words = manifest.get("wake_words") or []
    if not isinstance(wake_words, list) or not wake_words:
        raise SystemExit("ERROR: 'wake_words' must be a non-empty list")

    idle_png = char_dir / "sprites" / "idle.png"
    if not idle_png.is_file():
        raise SystemExit(f"ERROR: Missing required sprite {idle_png}")

    files_to_pack: list[tuple[Path, str]] = [(manifest_path, "character.json")]

    sprites_dir = char_dir / "sprites"
    if sprites_dir.is_dir():
        for p in sorted(sprites_dir.iterdir()):
            if p.is_file() and p.suffix.lower() == ".png":
                if "contact_sheet" in p.name.lower():
                    continue
                validate_png(p)
                files_to_pack.append((p, f"sprites/{p.name}"))

    audio_dir = char_dir / "audio"
    if audio_dir.is_dir():
        for p in sorted(audio_dir.iterdir()):
            if p.is_file() and p.suffix.lower() == ".wav":
                validate_wav(p)
                files_to_pack.append((p, f"audio/{p.name}"))

    out_path = Path(args.out).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for src, arcname in files_to_pack:
            zf.write(src, arcname=arcname)

    size_kb = out_path.stat().st_size / 1024.0
    print(f"PACKED {out_path} ({len(files_to_pack)} files, {size_kb:.1f} KB)")
    for _, arcname in files_to_pack:
        print(f"  + {arcname}")


if __name__ == "__main__":
    main()
