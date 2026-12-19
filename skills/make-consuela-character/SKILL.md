---
name: make-consuela-character
description: End-to-end all-in-one skill for creating, voicing, packaging, testing, and submitting a brand-new modular `.consuelachar` character plugin for Consuela (the macOS cartoon desktop voice assistant for Home Assistant and Carnivore.ai). Use whenever a user wants to create a new Consuela character, make a `.consuelachar` plugin, turn a cartoon/persona into a desktop assistant character, or submit a community character PR to the Consuela repo.
---

# Make a Consuela Character (`.consuelachar`)

Build a **one-shot, studio-grade, drop-in `.consuelachar` character plugin** — smooth alpha-blended cartoon sprites, zero-jitter locked lip-sync, fluid cyclical thinking animation, clean 24 kHz mono local voice clone + wake ack, personality manifest, automated 24fps playback QA, live import, and optional community PR — in a single pass with zero messy iterations.

## Bundle Anatomy

Every `.consuelachar` file is a standard `.zip` archive (renamed `.consuelachar`, max 100 MB, PNG/WAV/JSON only, no symlinks or `..` paths):

```text
<id>.consuelachar
├── character.json                # Required manifest
├── sprites/                      # ALL 12 PNGs share ONE uniform (canvas_w, 512) RGBA canvas!
│   ├── idle.png                  # Required: neutral closed-mouth standing pose facing 3/4 RIGHT
│   ├── walk_0.png..walk_3.png    # 4-frame alternating stride walk cycle facing RIGHT
│   ├── talk_1.png..talk_3.png    # 3 mouth-only lip-sync frames (slight, medium, wide) on FROZEN idle body
│   └── think_0.png..think_3.png  # 4-frame continuous single-action cyclical thinking loop facing 3/4 RIGHT
└── audio/
    ├── ref_locked.wav            # 5–8.5s clean mono 24kHz 16-bit PCM voice ref for Qwen3-TTS cloning
    ├── wake_ack.wav              # 0.6–1.6s instant greeting clip ("Yeah?", "Whoa...", "Oh boy!")
    └── think_loop.wav            # Optional: looping ambient sound while thinking
```

## Step 1: Lock the Character Brief (Parody / Original Safe)

Before generating assets, define:
- **`id`**: lowercase slug `^[a-z0-9_-]{2,32}$` (cannot collide with built-ins `consuela`, `kerry`, `psychonaut`).
- **Parody / Original Naming Rule (CRITICAL for public packs):** Always use original names or legally-safe sound-alike parody names & catchphrases (e.g. `"Cartkid"`, `"Doc Ricky"`, `"Marty"`, `"Stumpy"`, `"Donnie Deals"`, `"Consuelita"`, `"Kerry Shred"`) — never ship trademarked third-party character, show, band, brand, or real-person names in public `.consuelachar` packs, manifests, or docs.
- **`name`** & **`subtitle`**: e.g. `"Captain Rustbeard"` / `"Salty Space Pirate"`.
- **`wake_words`** & **`aliases`**: 2–4 distinct spoken triggers (e.g. `["rustbeard", "hey rustbeard"]`) + STT phonetic aliases (`["rust beard", "captain"]`). Avoid common single everyday words (`"man"`, `"hey"`, `"okay"`) so offscreen wake detection never false-fires.
- **`ack_text`**, **`dispatch_ack`**, **`pending_ack`**, **`default_say`**: short, punchy in-character lines.
- **`glow_color_hex`**: signature `#RRGGBB` accent color for the Settings gallery stage and desktop aura.
- **`thinking_mode`**: `"custom"` (loops `think_0..3.png`), `"clean"`, `"shred"`, or `"smoke"`.
- **`particle_mode`**: `""` (none), `"inferno"`, `"smoke"`, `"heat"`, or `"cool"`.
- **`talk_mode`**: `"lipsync"` (volume-reactive mouth cycling across `idle` + `talk_1..3`) or `"calm_poses"` (slow pose swaps for masked/helmeted characters).
- **`system_prompt`** & **`rewrite_prompt`**: short, punchy personality rules (1–2 sentences max, under 25 words, plain spoken text only — zero markdown, asterisks, or emojis).

## Step 2: Generate Clean Cartoon Sprite Sheets (Two-Step Reference Method)

Generate **two** sprite sheets on a **pure flat `#FFFFFF` solid white background** — ZERO floor shadows, ZERO gray gradients, ZERO grid lines, ZERO text/labels, and **thick completely closed black ink outlines** around the entire silhouette (closed black outlines let our ink-wall VFX matte removal melt the outer edge cleanly into dark desktops while protecting interior whites like coats, shirts, eyes, and gloves).

### 2A — Generate Sheet A FIRST: Walk, Idle & Talk (`4 columns × 2 rows`, 16:9 landscape)
- **Row 1 (`walk_0`..`walk_3`) — TRUE ALTERNATING 4-FRAME WALK CYCLE FACING RIGHT:**
  - Col 1 (`walk_0`): **Right leg forward, left leg back**, left arm forward, right arm back — facing **RIGHT** (3/4-right or side-right, consistent angle!).
  - Col 2 (`walk_1`): Passing pose — legs crossing cleanly under center, arms near sides — same facing angle.
  - Col 3 (`walk_2`): **OPPOSITE stride — Left leg forward, right leg back**, right arm forward, left arm back — same facing angle (NEVER repeat Col 1's same leg!).
  - Col 4 (`walk_3`): Opposite passing pose — legs crossing under center — same facing angle.
  - Keep **one consistent camera angle** across all 4 frames (never snap between 3/4 view and 90° profile!), identical character height, and generous white padding around every cell.
- **Row 2 (`idle`, `talk_1`, `talk_2`, `talk_3`) — 100% LOCKED BODY / MOUTH-ONLY LIP-SYNC (CRITICAL!):**
  - Col 1 (`idle`): Neutral standing pose facing **3/4 RIGHT**, closed mouth.
  - Col 2 (`talk_1`): **EXACT SAME frozen body, feet, legs, arms, hands, head angle, eyes, and props as Col 1** — ONLY the mouth opens slightly in a crisp black-outlined cartoon shape.
  - Col 3 (`talk_2`): **EXACT SAME frozen body** — ONLY the mouth opens medium wide.
  - Col 4 (`talk_3`): **EXACT SAME frozen body** — ONLY the mouth opens wide speaking.
  - **NEVER** draw different arm gestures or shifting poses across `talk_1..3` — real-time audio lip-sync switches frames at 15–30 Hz, so changing arm/body poses causes violent full-body shaking!

### 2B — Slice `idle.png` First, Then Generate Sheet B Using `idle.png` as Visual Reference (`2×2`, 1:1 square)
- Slice Sheet A (or crop Col 1 Row 2) and pass `sprites/idle.png` as the **exact visual reference image** when generating Sheet B! This guarantees 100% matching colors, line weight, height, and 3/4-right orientation in ONE shot.
- **`think_0..think_3` — ONE SINGLE CONTINUOUS CYCLICAL ANIMATION LOOP (CRITICAL!):**
  - All 4 cells MUST animate **ONE continuous cyclical motion** (`Frame 1 -> Frame 2 -> Frame 3 -> Frame 4 -> loops smoothly back to Frame 1`), like Consuelita wiping glass, Kerry Shred headbanging guitar, Cartkid munching cheese puffs from a bag, Doc Ricky dialing a glowing portal gun, or Donnie Deals doing accordion hands.
  - Lock **feet position, stance, scale, camera angle, prop, and 3/4-RIGHT facing direction** across all 4 cells — ONLY the cyclical action moves smoothly!
  - **NEVER** draw 4 unrelated poses/props or flip the character left/right between frames (unrelated poses look like a broken clipart slideshow).

## Step 3: Slice, VFX-Dehalo & Zero-Jitter Normalize

Run `scripts/slice_sprites.py` to process BOTH sheets together into transparent `RGBA` PNGs:

```bash
/path/to/consuela/.venv/bin/python3 scripts/slice_sprites.py \
  --main-sheet /path/to/sheet_a.png \
  --think-sheet /path/to/sheet_b.png \
  --out-dir /path/to/work/<id>/sprites \
  --height 512 \
  --contact-sheet /path/to/work/<id>_contact.png
```

What `slice_sprites.py` enforces automatically in one shot:
1. **Ink-Wall VFX White-Matte Decontamination (`decontaminate_white_matte`)**: Walks strictly 2px inward from the exterior background and hard-stops at the black ink outline (`lum < 95`), solving Porter-Duff inverse white-matte `C = α·F + (1-α)·255` to replace bright white-bg JPEG/anti-alias fringe with silky dark-ink alpha-blended edges (zero dotted white pixelation on dark windows like WhatsApp/VS Code, while keeping interior whites like lab coats, shirts, eyes, and gloves 100% untouched!).
2. **Uniform Canvas (`canvas_w × 512`) & Uniform Body Scale**: All 12 frames share identical pixel dimensions and body height derived from `idle.png` (raised hands/props never shrink the character).
3. **Smart Anchoring**: `idle`, `talk_1..3`, and `think_0..3` lock on foot-centroid `(anchor_x, foot_y)`; `walk_0..3` lock on **torso centroid (`y=15%..55%`)** so heads never lurch horizontally during strides.
4. **Consensus Mouth-Lock (`--lock-talk-body`, default ON)**: Aligns `talk_1..3` heads onto `idle.png` via 2D NCC, computes ONE consensus mouth center across all 3 talking frames (immune to 1-frame hair/collar outliers), and blends only the mouth/jaw oval onto `idle.png`'s frozen body (`0.00px` body/foot drift). Pass `--no-lock-talk-body` only if Row 2 is already pixel-identical or for helmeted/masked characters using `talk_mode: "calm_poses"`.
5. **Enclosed White Pockets**: Only pass `--punch-enclosed-white` when the character has **no** pure-white clothing, fur, or large white eyes touching dark ink. Otherwise inspect the dark contact sheet and surgically punch only empty arm/leg gaps.
6. **Existing Folder Repair**: Pass `--stabilize-dir /path/to/sprites` to re-anchor, VFX-dehalo, and mouth-lock an already-sliced folder in place.

## Step 4: Mandatory 24fps Playback & Dark-Background QA Gate

**NEVER pack a character without watching its actual loops in motion on a dark background!** Run the bundled 1-command QA script:

```bash
/path/to/consuela/.venv/bin/python3 scripts/qa_preview.py \
  --sprites-dir /path/to/work/<id>/sprites \
  --out /path/to/work/<id>_qa.mp4
```

Verify BOTH the automated metrics AND visual playback (`read_file` on `<id>_qa.mp4` at `FPS=8` or open it):
- `uniform_sizes`: **1 unique `(W, 512)` size** (`PASS`)
- `talk_foot_drift`: **`<= 2.0px`** (`PASS`, typically `0.00px`)
- `think_drift`: **`<= 4.0px`** (`PASS`)
- `max_white_halo`: **`<= 60px`** (`PASS` — zero dotted white cutout ring on the dark `#161717` background)
- **Visual playback checks**:
  - **WALK (left):** Smooth alternating left/right legs, no horizontal head lurch, consistent facing.
  - **THINK (center):** One fluid continuous cyclical action, same 3/4-left facing (mirrored from canonical right), zero unrelated pose jumps.
  - **TALK (right):** Body 100% bolted to the red anchor tick; mouth opens/closes cleanly right on the face (never chest, hair, or smudged cheek).
- If any check fails, fix that specific sheet/frame BEFORE packing.

## Step 5: Voice Reference & Wake Ack (Two Clean Paths)

Consuela clones any character's voice at runtime using local Apple Silicon **Qwen3-TTS** from `audio/ref_locked.wav` (5–8.5s clean `24000 Hz` mono `PCM_16`) + exact word-for-word `ref_text` in `character.json`, plus instant `audio/wake_ack.wav` (`0.6–1.6s`).

- **Path A — User Recordings Folder (Recommended when user provides recorded clips):**
  Use the **`clone-voice`** skill (`skills/clone-voice/scripts/clone_voice.py --input-dir <recordings> --char-dir /path/to/work/<id> --ref-text "..." --ack-text "Yeah?"`). If the user's folder already contains `ref_locked.wav`, `wake_ack.wav`, and `ref_text.txt` in exact `24000 Hz mono PCM_16` format, copy them straight into `audio/` and copy `ref_text.txt` verbatim into `character.json` (`ref_text`).
- **Path B — 100% Original Synthetic Voice (Zero recordings needed):**
  Run local Apple Silicon `Qwen3-TTS-12Hz-1.7B-VoiceDesign-8bit` via `scripts/synth_voice.py`:
  ```bash
  /path/to/consuela/.venv/bin/python3 scripts/synth_voice.py \
    --instruct "Gruff gravelly cartoon space pirate captain, boisterous theatrical cadence, warm raspy baritone" \
    --ref-text "Ahoy there, matey! I shut off the office lights and checked your build. Everything is shipshape!" \
    --ack-text "Ahoy?!" \
    --out-dir /path/to/work/<id>/audio
  ```
  Keep `--ref-text` 15–25 words (~5.5–8.5s spoken) with natural punctuation and `--ack-text` 1–2 punchy words (~0.6–1.5s). Always verify exact `ref_text` match (mismatched transcripts cause TTS artifacts).

## Step 6: Write `character.json`, Pack & Live-Import

Create `/path/to/work/<id>/character.json`:

```json
{
  "id": "rustbeard",
  "name": "Captain Rustbeard",
  "subtitle": "Salty Space Pirate",
  "aliases": ["rustbeard", "rust beard", "pirate", "captain"],
  "wake_words": ["rustbeard", "hey rustbeard"],
  "wake_hint": "say 'Rustbeard'",
  "ack_text": "Ahoy?!",
  "dispatch_ack": "Aye aye, I'm on it, matey!",
  "pending_ack": "Approve that in Carnivore first, cap'n!",
  "default_say": "Blimey, something broke!",
  "carnivore_agent_name": "Captain Rustbeard",
  "system_prompt": "You are Captain Rustbeard, a boisterous cartoon space pirate acting as the user's smart-home and Carnivore voice assistant. Reply in 1-2 short punchy sentences (under 25 words). Execute Home Assistant or Carnivore tools before replying, report tool results honestly, and output plain spoken text ONLY — no markdown or emojis.",
  "rewrite_prompt": "Rewrite the following notification in character as Captain Rustbeard. Keep ALL factual details, 1-2 short sentences max (under 24 words). Plain spoken text ONLY.",
  "thinking_mode": "custom",
  "particle_mode": "",
  "talk_mode": "lipsync",
  "glow_color_hex": "#F59E0B",
  "ref_text": "<EXACT word-for-word transcript spoken in audio/ref_locked.wav>"
}
```

Validate headers, pack, and live-import:

```bash
/path/to/consuela/.venv/bin/python3 scripts/pack_character.py \
  --char-dir /path/to/work/<id> \
  --out /path/to/work/<id>.consuelachar

curl -sS -X POST http://127.0.0.1:5077/characters/import \
  -H "Content-Type: application/json" \
  -d '{"path": "/path/to/work/<id>.consuelachar"}' | python3 -m json.tool
```

Verify `has_voice_ref: true` and open Consuela's menubar -> **Settings -> Characters** to confirm the portrait card & **Voice Demo** button!

## Step 7: Share / Submit to the Community Repo

1. Add `community-characters/<id>/<id>.consuelachar` (validated bundle, keep under ~15 MB) and `community-characters/<id>/preview.png` (copy of `sprites/idle.png`).
2. Add a row in `README.md`'s Community Character Packs table (parody/original name only, zero copyrighted IP terms).
3. Run scoped `gitleaks` scan before committing & opening a PR to `https://github.com/Adoom666/consuela`.
