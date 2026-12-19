---
name: clone-voice
description: Convert a folder of your own voice recordings (WAV, M4A, MP3, AIFF, FLAC) into Consuela's exact Qwen3-TTS voice format (`audio/ref_locked.wav` + optional `audio/wake_ack.wav` + `character.json` `ref_text`). Use when the user wants to clone a voice from recorded audio clips or points at a folder of recordings for a character voice.
---

# Clone Voice

Turns a folder of your own recorded audio clips into Consuela's exact locked voice format for local Apple Silicon `Qwen3-TTS` cloning — ready to drop straight into an existing character or chain directly into `make-consuela-character` in one shot.

## Exact Output Specification

| Property | Required Value |
| :--- | :--- |
| Container | Standard RIFF/WAVE `.wav` (`RIFF....WAVE` header) |
| Codec | Uncompressed 16-bit signed little-endian PCM (`pcm_s16le` / `PCM_16`) |
| Sample Rate | `24000 Hz` (24 kHz) |
| Channels | `1` (Mono) |
| Peak Level | Normalized to `-1 dB` (`0.88` linear peak), rumble-filtered (`highpass=75Hz`), leading/trailing dead air trimmed |
| `audio/ref_locked.wav` | **5.0–9.0 seconds** (sweet spot: **6.5–8.5s**) of clean single-speaker speech, zero background music/reverb |
| `audio/wake_ack.wav` | **0.6–1.8 seconds** instant greeting clip (played immediately on wake word) |
| `character.json` `ref_text` | **Exact word-for-word transcript** spoken in `audio/ref_locked.wav` (critical: mismatched `ref_text` causes Qwen3-TTS hallucinations/gibberish!) |

## Usage

Run the bundled `scripts/clone_voice.py` pointed at your recordings folder:

```bash
/path/to/consuela/.venv/bin/python3 scripts/clone_voice.py \
  --input-dir /path/to/my-recordings-folder \
  --out-dir "/Users/$USER/Library/Application Support/Consuela/characters/<id>/audio" \
  --ref-text "Exact words spoken in the recording." \
  --ack-text "Yeah?"
```

### Helpful Flags & Handoff Convention
- `--char-dir /path/to/work/<id>`: Writes straight into `<char-dir>/audio/ref_locked.wav` (+ `wake_ack.wav`) AND updates `ref_text` in `<char-dir>/character.json` automatically — ideal when chaining into `make-consuela-character`.
- `--ack-text "Yeah?"`: After building `ref_locked.wav`, automatically clones a matching instant `audio/wake_ack.wav` locally using `Qwen3-TTS-12Hz-0.6B-Base-8bit` (run with Consuela's `.venv/bin/python3`).
- **Pre-recorded wake ack:** If the input folder already contains a file named `wake_ack.*` (e.g. `wake_ack.m4a` or `wake_ack.wav`), the script formats and installs it directly as `audio/wake_ack.wav` without including it in `ref_locked.wav`.
- **Pre-prepared voice folder handoff:** If a folder already contains `ref_locked.wav`, `wake_ack.wav`, and `ref_text.txt` matching the table above (`24000 Hz`, mono, `PCM_16`), verify headers & durations and copy straight into `<char-dir>/audio/` + load `ref_text.txt` verbatim into `character.json`.
- `--max-sec 8.5` (default `8.5`): Caps `ref_locked.wav` duration cleanly at a natural pause or fade-out so Qwen3-TTS stays fast (~370ms TTFA) and tightly locked.
- `--no-denoise`: Skip the `75Hz` high-pass filter if your recording is already studio-mastered.

## One-Shot Verification Gate

1. `clone_voice.py` automatically validates `RIFF/WAVE` magic bytes, `24000 Hz`, mono, `PCM_16`, duration (`5–10s`), and non-silent RMS energy.
2. Confirm `ref_text` matches the spoken words in `ref_locked.wav` verbatim (including punctuation for natural pacing).
3. Once installed into `~/Library/Application Support/Consuela/characters/<id>/audio/ref_locked.wav` (or imported via `.consuelachar`), Consuela's `tts_engine.py` hashes file mtime + size and picks up the new voice immediately with zero restart. Test synthesis cleanly with:
   ```bash
   curl -sS -X POST http://127.0.0.1:5077/characters/<id>/voice_demo | head -c 16 | xxd
   ```
