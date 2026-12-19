#!/usr/bin/env python3
"""Convert a folder of local voice recordings into Consuela's exact Qwen3-TTS WAV format.

Output spec:
  - Container : RIFF/WAVE (.wav)
  - Codec     : 16-bit signed PCM (pcm_s16le)
  - SampleRate: 24000 Hz
  - Channels  : 1 (mono)
  - Files     : ref_locked.wav (5-10s clean speech) + optional wake_ack.wav (0.6-2.0s)
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import wave

import numpy as np

AUDIO_EXTS = {".wav", ".m4a", ".mp3", ".aif", ".aiff", ".flac", ".ogg", ".opus", ".caf", ".webm", ".mp4"}
TARGET_SR = 24000
TARGET_PEAK = 0.88


def ensure_ffmpeg() -> str:
    ff = shutil.which("ffmpeg")
    if not ff:
        raise SystemExit("ERROR: ffmpeg is required (brew install ffmpeg)")
    return ff


def decode_to_pcm24k(src: Path, tmp_wav: Path, highpass: bool = True) -> np.ndarray:
    ff = ensure_ffmpeg()
    af = "highpass=f=75" if highpass else "anull"
    cmd = [
        ff, "-y", "-hide_banner", "-loglevel", "error",
        "-i", str(src),
        "-ac", "1",
        "-ar", str(TARGET_SR),
        "-af", af,
        "-c:a", "pcm_s16le",
        str(tmp_wav),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"ffmpeg failed on {src.name}: {res.stderr.strip()}")
    with wave.open(str(tmp_wav), "rb") as wf:
        raw = wf.readframes(wf.getnframes())
    samples = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
    return samples


def trim_edges(x: np.ndarray, sr: int = TARGET_SR, pad_sec: float = 0.07) -> np.ndarray:
    if x.size == 0:
        return x
    peak = float(np.max(np.abs(x)))
    if peak < 1e-4:
        return np.zeros(0, dtype=np.float32)
    thresh = peak * 0.018
    idx = np.where(np.abs(x) > thresh)[0]
    if idx.size == 0:
        return np.zeros(0, dtype=np.float32)
    pad = int(sr * pad_sec)
    s = max(0, int(idx[0]) - pad)
    e = min(x.size, int(idx[-1]) + pad)
    return x[s:e]


def compress_internal_silences(x: np.ndarray, sr: int = TARGET_SR, max_gap_sec: float = 0.25) -> np.ndarray:
    """Shorten dead pauses longer than max_gap_sec to crisp natural breaths."""
    if x.size == 0:
        return x
    frame = int(sr * 0.02)  # 20ms frames
    peak = float(np.max(np.abs(x)))
    thresh = max(peak * 0.016, 1e-4)
    n_frames = x.size // frame
    if n_frames == 0:
        return x
    reshaped = x[: n_frames * frame].reshape(n_frames, frame)
    rms = np.sqrt(np.mean(reshaped ** 2, axis=1))
    silent = rms < thresh
    max_silent_frames = max(1, int(max_gap_sec / 0.02))

    keep = []
    run = 0
    for i in range(n_frames):
        if silent[i]:
            run += 1
            if run <= max_silent_frames:
                keep.append(reshaped[i])
        else:
            run = 0
            keep.append(reshaped[i])
    tail = x[n_frames * frame :]
    if tail.size:
        keep.append(tail)
    return np.concatenate(keep) if keep else x


def normalize_and_write_wav(x: np.ndarray, dest: Path, sr: int = TARGET_SR) -> dict:
    if x.size == 0:
        raise ValueError(f"Empty audio for {dest}")
    # DC offset removal + peak normalize to -1 dB (0.88)
    x = x - float(np.mean(x))
    peak = float(np.max(np.abs(x)))
    if peak < 1e-4:
        raise ValueError(f"Silent audio for {dest}")
    x = (x / peak) * TARGET_PEAK
    # Tiny 10ms fade-in/out to prevent clicks
    fade = min(int(sr * 0.01), x.size // 4)
    if fade > 1:
        ramp = np.linspace(0.0, 1.0, fade, dtype=np.float32)
        x[:fade] *= ramp
        x[-fade:] *= ramp[::-1]

    pcm = np.clip(np.round(x * 32767.0), -32768, 32767).astype(np.int16)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(dest), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)  # 16-bit signed PCM
        wf.setframerate(sr)
        wf.writeframes(pcm.tobytes())

    # Strict validation readback
    head = dest.read_bytes()[:12]
    if not (head[:4] == b"RIFF" and head[8:12] == b"WAVE"):
        raise RuntimeError(f"Invalid RIFF/WAVE header on {dest}")
    with wave.open(str(dest), "rb") as wf:
        assert wf.getnchannels() == 1, "Expected mono"
        assert wf.getsampwidth() == 2, "Expected 16-bit PCM"
        assert wf.getframerate() == sr, f"Expected {sr}Hz"
        dur = wf.getnframes() / float(sr)
    rms = float(np.sqrt(np.mean(x ** 2)))
    return {"path": str(dest), "duration_s": round(dur, 2), "sample_rate": sr, "channels": 1, "codec": "PCM_16", "rms": round(rms, 3)}


def synth_wake_ack(ref_wav: Path, ref_text: str, ack_text: str, dest: Path, seed: int = 42) -> dict:
    import mlx.core as mx
    from mlx_audio.tts.utils import load_model

    cm = load_model("mlx-community/Qwen3-TTS-12Hz-0.6B-Base-8bit")
    mx.random.seed(seed)
    chunks = []
    sr = TARGET_SR
    for res in cm.generate(text=ack_text, ref_audio=str(ref_wav), ref_text=ref_text, temperature=0.55):
        sr = int(getattr(res, "sample_rate", sr) or sr)
        arr = np.asarray(res.audio, dtype=np.float32).flatten()
        if arr.size > 0:
            chunks.append(arr)
    x = trim_edges(np.concatenate(chunks), sr=sr, pad_sec=0.06)
    return normalize_and_write_wav(x, dest, sr=sr)


def main() -> None:
    ap = argparse.ArgumentParser(description="Prepare Consuela ref_locked.wav (+ optional wake_ack.wav) from a folder of recordings.")
    ap.add_argument("--input-dir", required=True, help="Folder (or single file) containing your recorded audio clips")
    ap.add_argument("--out-dir", default="", help="Output audio directory (e.g. .../characters/<id>/audio)")
    ap.add_argument("--char-dir", default="", help="Optional character folder (writes to <char-dir>/audio and updates character.json ref_text)")
    ap.add_argument("--ref-text", default="", help="Exact transcript spoken in the reference recording")
    ap.add_argument("--ack-text", default="", help="Optional short wake phrase to synthesize wake_ack.wav via Qwen3-TTS")
    ap.add_argument("--max-sec", type=float, default=8.5, help="Maximum duration in seconds for ref_locked.wav (default 8.5)")
    ap.add_argument("--no-denoise", action="store_true", help="Skip 75Hz high-pass rumble filter")
    args = ap.parse_args()

    in_path = Path(args.input_dir).expanduser().resolve()
    if not in_path.exists():
        raise SystemExit(f"ERROR: Input path not found: {in_path}")

    if args.char_dir:
        char_dir = Path(args.char_dir).expanduser().resolve()
        out_dir = char_dir / "audio"
    elif args.out_dir:
        char_dir = None
        out_dir = Path(args.out_dir).expanduser().resolve()
    else:
        raise SystemExit("ERROR: Provide either --out-dir or --char-dir")

    out_dir.mkdir(parents=True, exist_ok=True)

    # Collect audio files
    if in_path.is_file():
        files = [in_path]
    else:
        files = sorted(p for p in in_path.iterdir() if p.is_file() and p.suffix.lower() in AUDIO_EXTS)
    if not files:
        raise SystemExit(f"ERROR: No supported audio files found in {in_path}")

    ack_src = None
    ref_files = []
    for f in files:
        if f.stem.lower() in ("wake_ack", "ack", "wake"):
            ack_src = f
        else:
            ref_files.append(f)
    if not ref_files:
        raise SystemExit("ERROR: Only found wake_ack audio; need at least one reference speech clip.")

    highpass = not args.no_denoise
    gap = np.zeros(int(TARGET_SR * 0.14), dtype=np.float32)

    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        segments = []
        for idx, src in enumerate(ref_files):
            pcm = decode_to_pcm24k(src, td_path / f"clip_{idx}.wav", highpass=highpass)
            pcm = compress_internal_silences(trim_edges(pcm))
            if pcm.size > 0:
                segments.append(pcm)
                print(f"  loaded {src.name}: {pcm.size / TARGET_SR:.2f}s")

        if not segments:
            raise SystemExit("ERROR: All input audio clips were silent after trimming.")

        combined = segments[0]
        for seg in segments[1:]:
            combined = np.concatenate([combined, gap, seg])

        max_samples = int(max(3.0, args.max_sec) * TARGET_SR)
        if combined.size > max_samples:
            combined = combined[:max_samples]
            print(f"  trimmed combined audio cleanly to {args.max_sec:.1f}s cap")

        ref_dest = out_dir / "ref_locked.wav"
        ref_info = normalize_and_write_wav(combined, ref_dest)
        print("REF_LOCKED_OK:", json.dumps(ref_info))
        if ref_info["duration_s"] < 4.5:
            print("WARNING: ref_locked.wav is under 4.5s — 5-9s gives the strongest Qwen3-TTS voice lock.", file=sys.stderr)

        # Handle wake_ack.wav (either direct file in folder or synthesized via Qwen3-TTS)
        ack_dest = out_dir / "wake_ack.wav"
        if ack_src is not None:
            ack_pcm = trim_edges(decode_to_pcm24k(ack_src, td_path / "ack.wav", highpass=highpass), pad_sec=0.06)
            ack_info = normalize_and_write_wav(ack_pcm, ack_dest)
            print("WAKE_ACK_OK (from file):", json.dumps(ack_info))
        elif args.ack_text.strip():
            if not args.ref_text.strip():
                raise SystemExit("ERROR: --ref-text is required when synthesizing --ack-text")
            ack_info = synth_wake_ack(ref_dest, args.ref_text.strip(), args.ack_text.strip(), ack_dest)
            print("WAKE_ACK_OK (synthesized):", json.dumps(ack_info))

    # Optionally update character.json ref_text
    if char_dir is not None and args.ref_text.strip():
        manifest = char_dir / "character.json"
        if manifest.is_file():
            data = json.loads(manifest.read_text(encoding="utf-8"))
            data["ref_text"] = args.ref_text.strip()
            manifest.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
            print(f"UPDATED_MANIFEST: {manifest}")


if __name__ == "__main__":
    main()
