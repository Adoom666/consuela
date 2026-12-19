---
name: clone-voice
description: Convert a folder of your own voice recordings (WAV, M4A, MP3, AIFF, FLAC) into Consuela's exact Qwen3-TTS voice format (`audio/ref_locked.wav` + optional `audio/wake_ack.wav` + `character.json` `ref_text`). Use when the user wants to clone a voice from recorded audio clips or points at a folder of recordings for a character voice.
---

# Clone Voice

Turns a folder of your own recorded audio clips into Consuela's exact locked voice format for local Apple Silicon `Qwen3-TTS` cloning.

## Exact Output Specification

| Property | Required Value |
| :--- | :--- |
| Container | Standard RIFF/WAVE `.wav` (`RIFF....WAVE` header) |
| Codec | Uncompressed 16-bit signed little-endian PCM (`pcm_s16le` / `PCM_16`) |
| Sample Rate | `24000 Hz` (24 kHz) |
| Channels | `1` (Mono) |
| Peak Level | Normalized to `-1 dB` (`0.88` linear peak), rumble-filtered (`highpass=75Hz`), dead air trimmed |
| `audio/ref_locked.wav` | **5–10 seconds** (sweet spot: **6–8.5s**) of clean single-speaker speech, zero background music |
| `audio/wake_ack.wav` | *(Optional)* **0.6–2.0 seconds** instant greeting clip |
| `character.json` `ref_text` | Exact word-for-word transcript spoken in `audio/ref_locked.wav` |

## Usage

Run the bundled `scripts/clone_voice.py` pointed at your recordings folder:

```bash
python3 scripts/clone_voice.py \
  --input-dir /path/to/my-recordings-folder \
  --out-dir "/Users/$USER/Library/Application Support/Consuela/characters/<id>/audio" \
  --ref-text "Exact words spoken in the recording."
```

### Helpful Flags
- `--char-dir /path/to/character`: Writes straight into `<char-dir>/audio/` AND updates `ref_text` in `<char-dir>/character.json` automatically.
- `--ack-text "Yeah?"`: After building `ref_locked.wav`, automatically clones a matching instant `audio/wake_ack.wav` using local `Qwen3-TTS-12Hz-0.6B-Base-8bit` (run with Consuela's `.venv/bin/python3`).
- If the input folder already contains a file named `wake_ack.*` (e.g. `wake_ack.m4a` or `wake_ack.wav`), the script formats and installs it directly as `audio/wake_ack.wav` without including it in `ref_locked.wav`.
- `--max-sec 8.5` (default `8.5`): Caps `ref_locked.wav` duration cleanly at a natural pause or fade-out so Qwen3-TTS stays fast and locked.
- `--no-denoise`: Skip the `75Hz` high-pass filter if your recording is already studio-mastered.

## Quick Verification

The script automatically validates `RIFF/WAVE` magic bytes, `24000 Hz`, mono, `PCM_16`, duration, and RMS energy. Once installed into `~/Library/Application Support/Consuela/characters/<id>/audio/ref_locked.wav`, Consuela's `tts_engine.py` hashes file mtime + size and picks up the new voice immediately with zero restart.
