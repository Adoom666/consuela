#!/usr/bin/env python3
"""Synthesize original character voice reference (ref_locked.wav) and wake ack (wake_ack.wav)
locally on Apple Silicon using Qwen3-TTS VoiceDesign (no cloud API keys needed).
"""
import argparse
from pathlib import Path
import time

import mlx.core as mx
import numpy as np
import soundfile as sf
from mlx_audio.tts.utils import load_model

VOICE_DESIGN_MODEL = "mlx-community/Qwen3-TTS-12Hz-1.7B-VoiceDesign-8bit"
CLONE_MODEL = "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-8bit"


def trim_and_normalize(wav: np.ndarray, sr: int, target_peak: float = 0.88) -> np.ndarray:
    x = np.asarray(wav, dtype=np.float32).flatten()
    if x.size == 0:
        raise ValueError("Empty audio generated")
    # Trim leading/trailing silence below -42 dB
    peak = float(np.max(np.abs(x)))
    if peak < 1e-4:
        raise ValueError("Generated audio is silent")
    thresh = peak * 0.012
    active = np.where(np.abs(x) > thresh)[0]
    if active.size > 0:
        pad = int(sr * 0.08)
        s = max(0, int(active[0]) - pad)
        e = min(x.size, int(active[-1]) + pad)
        x = x[s:e]
    x = x / max(float(np.max(np.abs(x))), 1e-6) * target_peak
    return x


def collect_audio(gen) -> tuple[np.ndarray, int]:
    chunks = []
    sr = 24000
    for res in gen:
        sr = int(getattr(res, "sample_rate", sr) or sr)
        arr = np.asarray(res.audio, dtype=np.float32).flatten()
        if arr.size > 0:
            chunks.append(arr)
    if not chunks:
        raise RuntimeError("No audio chunks returned by model")
    return np.concatenate(chunks), sr


def main() -> None:
    ap = argparse.ArgumentParser(description="Synthesize ref_locked.wav + wake_ack.wav locally with Qwen3-TTS.")
    ap.add_argument("--instruct", required=True, help="Voice design description (pitch, timbre, cadence, emotion)")
    ap.add_argument("--ref-text", required=True, help="5-8s sample sentence spoken in ref_locked.wav")
    ap.add_argument("--ack-text", default="", help="Optional short wake ack word/phrase (e.g. 'Yeah?', 'Oh joy!')")
    ap.add_argument("--out-dir", required=True, help="Output audio directory (e.g. ./mychar/audio)")
    ap.add_argument("--seed", type=int, default=42, help="Random seed for reproducible generation")
    ap.add_argument("--temp", type=float, default=0.75, help="Sampling temperature (default 0.75)")
    ap.add_argument("--model", default=VOICE_DESIGN_MODEL, help="VoiceDesign MLX model ID")
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    t0 = time.time()
    print(f"Loading VoiceDesign model: {args.model}")
    vd = load_model(args.model)
    mx.random.seed(args.seed)

    print(f"Generating ref_locked.wav ({len(args.ref_text)} chars)...")
    ref_raw, sr = collect_audio(vd.generate_voice_design(
        text=args.ref_text,
        language="English",
        instruct=args.instruct,
        temperature=args.temp,
    ))
    ref_wav = trim_and_normalize(ref_raw, sr)
    ref_path = out_dir / "ref_locked.wav"
    sf.write(str(ref_path), ref_wav, sr, subtype="PCM_16")
    ref_dur = ref_wav.size / float(sr)
    ref_rms = float(np.sqrt(np.mean(ref_wav ** 2)))
    print(f"  saved {ref_path} ({ref_dur:.2f}s, {sr}Hz, rms={ref_rms:.3f})")

    if args.ack_text.strip():
        # Clone the exact voice from ref_locked.wav so wake_ack matches 100%!
        print(f"Loading clone model ({CLONE_MODEL}) to lock wake_ack.wav to ref voice...")
        del vd
        mx.clear_cache()
        cm = load_model(CLONE_MODEL)
        mx.random.seed(args.seed + 1)
        ack_raw, ack_sr = collect_audio(cm.generate(
            text=args.ack_text.strip(),
            ref_audio=str(ref_path),
            ref_text=args.ref_text,
            temperature=0.65,
        ))
        ack_wav = trim_and_normalize(ack_raw, ack_sr)
        ack_path = out_dir / "wake_ack.wav"
        sf.write(str(ack_path), ack_wav, ack_sr, subtype="PCM_16")
        ack_dur = ack_wav.size / float(ack_sr)
        print(f"  saved {ack_path} ({ack_dur:.2f}s, {ack_sr}Hz)")

    print(f"Done in {time.time() - t0:.1f}s")


if __name__ == "__main__":
    main()
