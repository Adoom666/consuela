# Contributing Characters to Consuela

Want your custom cartoon character in the community roster so anyone can import it in one click?

## Fastest Way: Use the Included AI Skill

Drop `skills/make-consuela-character/` into your AI coding agent (Claude Code, Codex, Antigravity, Cursor) and say:

> *"Use the `make-consuela-character` skill to create a `<Character Name>` `.consuelachar` plugin for Consuela."*

The skill handles sprite sheet prompts, transparent 512px baseline slicing (`scripts/slice_sprites.py`), local Apple Silicon voice design (`scripts/synth_voice.py`), bundle validation & packing (`scripts/pack_character.py`), and live import testing.

## Pull Request Checklist

1. Create a branch: `git checkout -b char/<id>`
2. Add two files under `community-characters/<id>/`:
   - `community-characters/<id>/<id>.consuelachar` (packed via `scripts/pack_character.py`, keep under **15 MB**)
   - `community-characters/<id>/preview.png` (copy of your character's transparent `sprites/idle.png`)
3. Add a row to the **Community Character Packs** table in `README.md`.
4. Verify locally before opening your PR:
   - Imports cleanly via **Settings → Characters → Import** (zero validation errors).
   - **Voice Demo** button plays clean audio in the Characters Gallery.
   - Wake phrase summons the character onto the desktop with clean alpha edges.
5. Open a PR with a screenshot of your character card in the gallery!
