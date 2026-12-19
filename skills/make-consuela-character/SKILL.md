---
name: make-consuela-character
description: End-to-end all-in-one skill for creating, voicing, packaging, testing, and submitting a brand-new modular `.consuelachar` character plugin for Consuela (the macOS cartoon desktop voice assistant for Home Assistant and Carnivore.ai). Use whenever a user wants to create a new Consuela character, make a `.consuelachar` plugin, turn a cartoon/persona into a desktop assistant character, or submit a community character PR to the Consuela repo.
---

# Make a Consuela Character (`.consuelachar`)

Build a complete, drop-in `.consuelachar` character plugin — transparent cartoon sprites, original voice reference WAV + wake ack clip, personality manifest, live import test, and optional community PR — in one pass.

## Bundle Anatomy

Every `.consuelachar` file is a standard `.zip` archive (renamed `.consuelachar`, max 100 MB, PNG/WAV/JSON only, no symlinks or `..` paths):

```text
<id>.consuelachar
├── character.json          # Required manifest
├── sprites/
│   ├── idle.png            # Required: neutral standing pose (transparent RGBA PNG, 512px tall)
│   ├── walk_0.png..walk_3.png   # Optional (recommended): 4-frame walk cycle facing left/center
│   ├── talk_1.png..talk_3.png   # Optional (recommended): 3 mouth-open intensities (slight, medium, wide)
│   └── think_0.png..think_3.png # Optional (recommended): 4-frame signature thinking/waiting loop
└── audio/
    ├── ref_locked.wav      # Optional (recommended): 5-8s clean mono 24kHz voice sample for Qwen3-TTS cloning
    ├── wake_ack.wav        # Optional (recommended): 0.6-1.5s instant greeting clip ("Yeah?", "Whoa...", "Oh joy!")
    └── think_loop.wav      # Optional: looping ambient sound while thinking (e.g. cough, guitar hum, laugh)
```

## Step 1: Lock the Character Brief

Before generating assets, define:
- **`id`**: lowercase slug `^[a-z0-9_-]{2,32}$` (cannot collide with built-ins `consuela`, `kerry`, `psychonaut`).
- **`name`** & **`subtitle`**: e.g. `"Ren Höek"` / `"High-Strung Chihuahua"`.
- **`wake_words`** & **`aliases`**: 2–4 distinct spoken triggers (e.g. `["hey ren", "ren"]`) + STT phonetic aliases (`["wren", "ran"]`). Avoid common everyday words alone (`"man"`, `"hey"`) so offscreen wake detection never false-fires.
- **`ack_text`**, **`dispatch_ack`**, **`pending_ack`**, **`default_say`**: short, punchy in-character lines.
- **`glow_color_hex`**: signature `#RRGGBB` accent color for the Settings gallery stage and desktop aura.
- **`thinking_mode`**: `"custom"` (loops `think_0..3.png`), `"clean"`, `"shred"`, or `"smoke"`.
- **`particle_mode`**: `""` (none), `"inferno"`, `"smoke"`, `"heat"`, or `"cool"`.
- **`talk_mode`**: `"lipsync"` (volume-reactive mouth cycling across `idle` + `talk_1..3`) or `"calm_poses"` (slow pose swaps for masked/helmeted characters).
- **`system_prompt`** & **`rewrite_prompt`**: short, punchy personality rules (1–2 sentences max, under 25 words, plain spoken text only — zero markdown, asterisks, or emojis).

## Step 2: Generate Clean Cartoon Sprite Sheets

Generate **two** sprite sheets on a **pure flat `#FFFFFF` solid white background** (no shadows on floor, no gray gradients, no text labels, no borders or grid lines, bold black cartoon ink outlines so background removal is razor-clean):

1. **Sheet A — Walk, Idle & Talk (`4 columns × 2 rows`, 16:9 or 2:1 landscape):**
   - **Row 1 (left to right):** `walk_0`, `walk_1`, `walk_2`, `walk_3` — full-body 4-frame side/3-quarter walking cycle **facing RIGHT** (canonical Consuela orientation so `walkIn`/`walkOut` mirror cleanly from either screen edge), identical character height and style, plenty of white margin around each figure so figures never touch.
   - **Row 2 (left to right) — LOCKED BODY / MOUTH-ONLY LIP-SYNC (CRITICAL!):** `idle` (neutral closed-mouth standing pose **facing 3/4 RIGHT**), `talk_1` (mouth slightly open), `talk_2` (mouth medium open), `talk_3` (mouth wide open speaking). **ALL FOUR ROW-2 FRAMES MUST HAVE THE EXACT SAME STANDING BODY, FEET, ARMS, HANDS, HEAD ANGLE, AND PROPS — ONLY THE MOUTH OPENS PROGRESSIVELY** (just like built-in Consuela and Kerry King). **NEVER** give `talk_1..3` different wild arm gestures or shifting poses — audio lip-sync switches frames at 15–30 Hz, so different arm/body poses cause violent full-body shaking!
2. **Sheet B — Signature Thinking Loop (`2 columns × 2 rows`, 1:1 square) — ONE CONTINUOUS CYCLICAL ANIMATION (CRITICAL!):**
   - `think_0`, `think_1`, `think_2`, `think_3` MUST be **ONE single continuous, fluid 4-frame looping cartoon action** (`Frame 1 -> Frame 2 -> Frame 3 -> Frame 4 -> loops smoothly back to Frame 1`), like Consuela wiping glass, Kerry headbanging/shredding guitar, or Spaceman hitting a space bong.
   - Pass `sprites/idle.png` as the visual reference and lock **feet position, scale, camera angle, prop, and 3/4-RIGHT facing direction** across all 4 cells — ONLY the cyclical action moves smoothly!
   - **NEVER** draw 4 unrelated poses/props or turn the character left/right between frames (unrelated poses look like a broken clipart slideshow instead of real animation).
   - **Mandatory Animation Playback QA:** Before packing, watch the sliced `walk`, `think`, and `talk` loops in motion (e.g., side-by-side 24fps MP4/GIF) and verify every loop feels genuinely fluid with zero jitter, zero facing flips, and clear lip-sync mouth movement. Redo any sequence that doesn't read like a real cartoon animation.

### Visual Consistency Rules
- Keep thick black ink outlines completely closed around the silhouette — open white highlights at the outer edge can bleed during flood-fill background removal.
- Never put ground shadows, floor lines, speech bubbles, or frame numbers on the sheet.
- Visually inspect both sheets before slicing. If any frame overlaps its neighbor or cuts off hands/feet, regenerate that sheet.

## Step 3: Slice, Strip Backgrounds & Zero-Jitter Stabilization

Run the bundled `scripts/slice_sprites.py` to slice both sheets into transparent `RGBA` PNGs normalized onto **ONE uniform `(canvas_w, 512)` canvas** with shared body scale, foot-centroid anchoring, and automatic **mouth-lock stabilization** (ON by default):

```bash
python3 scripts/slice_sprites.py \
  --main-sheet /path/to/sheet_a.png \
  --think-sheet /path/to/sheet_b.png \
  --out-dir /path/to/work/<id>/sprites \
  --height 512 \
  --contact-sheet /path/to/work/<id>_contact.png
```

What `slice_sprites.py` enforces automatically (preventing any talking shake or horizontal teleporting):
- **Uniform Canvas (`canvas_w × 512`)**: All 12 frames share the exact same pixel dimensions and foot-centroid anchor (`anchor_x, foot_y`) so transitioning between walk, think, and talk never shifts the character sideways.
- **Uniform Body Scale**: Scale is derived from `idle.png` so raised arms/props never shrink the character's body vertically.
- **Consensus Mouth-Lock (`--lock-talk-body`, default ON)**: Aligns `talk_1..3` heads onto `idle.png` via 2D normalized cross-correlation, locates the single consensus mouth center across all 3 talking frames, and softly composites **only** the mouth/jaw oval onto `idle.png`'s frozen body (`0.00px` body/foot drift). Pass `--no-lock-talk-body` only if you hand-painted pixel-identical talk frames already.
- **Existing Folder Repair**: Pass `--stabilize-dir /path/to/sprites` to re-anchor and mouth-lock an already-sliced character folder in place.
- **Mandatory Zero-Jitter QA Gate**: Before packing, inspect `<id>_contact.png` (saved outside `sprites/`) and verify stdout reports `max talk foot drift=0.00px`, identical `(canvas_w, 512)` across all 12 frames, clean alpha, and natural mouth opening across `idle -> talk_1 -> talk_2 -> talk_3`.
- If a character has bright white clothing/eyes touching the outer border, pass `--threshold 18` or `--bg-mode chromakey`. Only pass `--punch-enclosed-white` when the character has **no** pure-white clothing, fur, or large white eyes.

## Step 4: Synthesize Voice Reference & Wake Ack (100% Local)

Consuela clones any character's voice at runtime using **Qwen3-TTS** from a single 5–8 second clean reference WAV (`audio/ref_locked.wav`) plus its exact transcript (`ref_text` in `character.json`).

Use the bundled `scripts/synth_voice.py` (powered by local Apple Silicon `mlx-community/Qwen3-TTS-12Hz-1.7B-VoiceDesign-8bit` — zero paid API keys, original synthetic voice designed from a text description):

```bash
/path/to/consuela/.venv/bin/python3 scripts/synth_voice.py \
  --instruct "High-strung neurotic cartoon chihuahua, raspy nasal frantic energy, exaggerated Eastern European cadence" \
  --ref-text "You eediot! Don't touch my thermostat! Turn off those office lights right now before I lose my mind!" \
  --ack-text "WHAT?!" \
  --out-dir /path/to/work/<id>/audio
```

Tips for great voices:
- Always write an **original vocal style description** (`--instruct`) describing pitch, rasp, cadence, tempo, and energy.
- Keep `--ref-text` 15–25 words (~5–8 seconds spoken) with natural punctuation so Qwen3-TTS locks onto the rhythm and timbre.
- Keep `--ack-text` 1–2 punchy words (~0.6–1.4s) for zero-latency wake response.
- Always **listen** to `ref_locked.wav` and `wake_ack.wav` (or inspect duration/RMS output from the script) before packing; re-run with tweaked `--instruct` or `--seed` until it nails the vibe.

## Step 5: Write `character.json`, Pack & Live-Test

Create `/path/to/work/<id>/character.json`:

```json
{
  "id": "my_char",
  "name": "Display Name",
  "subtitle": "Short Tagline",
  "aliases": ["phonetic_alias_1", "phonetic_alias_2"],
  "wake_words": ["hey my char", "my char"],
  "wake_hint": "say 'Hey My Char'",
  "ack_text": "Yeah?!",
  "dispatch_ack": "On it!",
  "pending_ack": "Approve that in Carnivore first!",
  "default_say": "Something broke, pal.",
  "carnivore_agent_name": "Display Name",
  "system_prompt": "You are Display Name... Reply in 1-2 short punchy sentences (under 25 words). Plain spoken text ONLY — no markdown, no emojis.",
  "rewrite_prompt": "Rewrite the following notification in character as Display Name. Keep ALL factual details, 1-2 short sentences max (under 24 words). Plain spoken text ONLY.",
  "thinking_mode": "custom",
  "particle_mode": "",
  "talk_mode": "lipsync",
  "glow_color_hex": "#FF9F1C",
  "ref_text": "<EXACT transcript spoken in audio/ref_locked.wav>"
}
```

Validate and pack into `<id>.consuelachar`:

```bash
python3 scripts/pack_character.py \
  --char-dir /path/to/work/<id> \
  --out /path/to/work/<id>.consuelachar
```

Live-import into running Consuela and verify:

```bash
# Import live (immediately adds to menubar, wake words, Qwen3-TTS, and Settings Gallery)
curl -s -X POST http://127.0.0.1:5077/characters/import \
  -H "Content-Type: application/json" \
  -d '{"path": "/path/to/work/<id>.consuelachar"}' | python3 -m json.tool

# Test TTS synthesis with the cloned voice (non-intrusive, does not walk out)
curl -s -X POST http://127.0.0.1:5077/speak \
  -H "Content-Type: application/json" \
  -d '{"character": "<id>", "text": "Testing my brand new voice!", "stream": false}' | python3 -m json.tool
```

Then open Consuela's menubar -> **Settings -> Characters**, check the portrait card, and click **Voice Demo**!

## Step 6: Share / Submit to the Community Repo

To submit your character to `https://github.com/Adoom666/consuela` so anyone can download and import it:
1. Fork `Adoom666/consuela` and create a branch `char/<id>`.
2. Add:
   - `community-characters/<id>/<id>.consuelachar` (validated bundle, keep under ~15 MB for clean git hygiene)
   - `community-characters/<id>/preview.png` (copy of `sprites/idle.png`)
3. Add a row for your character in the **Community Characters** table in `README.md` (name, wake phrase, tagline, preview thumbnail, download link).
4. Open a Pull Request describing the character and confirming you tested live import + Voice Demo!
