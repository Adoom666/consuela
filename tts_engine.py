#!/usr/bin/env python3
"""Multi-character TTS engine with streaming PCM + SHA256 phrase cache:
  - Characters: `consuela` (Consuelita housekeeper), `kerry` (Kerry Shred), and `psychonaut` (stoned astronaut)
  - Shares ONE warm `Qwen3-TTS-12Hz-0.6B-Base-8bit` model (~365ms TTFA, 0ms switch cost)
"""
import hashlib
import os
from pathlib import Path
import subprocess
import threading
import time
import uuid
from typing import Any, Dict, Iterator, Optional, Tuple
import numpy as np
import soundfile as sf

BASE_DIR = Path(__file__).resolve().parent

VOICES: Dict[str, Tuple[str, str]] = {
    "consuela": (
        str(BASE_DIR / "assets" / "ref" / "consuela_ref_locked.wav"),
        "No, no, no, Mr. Adam. I turn off the office lights. We need more lemon polish.",
    ),
    "kerry": (
        str(BASE_DIR / "assets" / "ref" / "kerry_ref_locked.wav"),
        "This guy knows my name, he knows my band, and we haven't toured that much. This is like...",
    ),
    "psychonaut": (
        str(BASE_DIR / "assets" / "ref" / "psychonaut_ref_locked.wav"),
        "Whoa, dude, everything up here hums in slow motion.",
    ),
}

OUT_DIR = "/tmp/consuela_tts"
CACHE_DIR = "/tmp/consuela_tts/cache"
SAMPLE_RATE = 24000
QWEN3_SEED = 42
QWEN3_GEN_KWARGS = {
    "lang_code": "english",
    "temperature": 0.35,
    "top_p": 0.8,
    "top_k": 20,
}


def normalize_character(character: Optional[str]) -> str:
    c = (character or "consuela").strip().lower()
    if c in ("kerry", "kerry shred", "carrie", "carey", "shredder"):
        return "kerry"
    if c in ("psychonaut", "psycho", "psychonaught", "psychoknot", "astronaut", "spaceman"):
        return "psychonaut"
    return "consuela"


class ConsuelaTTS:
    def __init__(self, backend: str = "qwen3", registry: Optional[Any] = None):
        os.makedirs(OUT_DIR, exist_ok=True)
        os.makedirs(CACHE_DIR, exist_ok=True)
        self.backend = backend
        self.registry = registry
        self._cb_model = None
        self._el_client = None
        self._el_voice_id = os.environ.get("CONSUELA_ELEVENLABS_VOICE_ID", "")
        self._gpu_lock = threading.Lock()
        self.warmup()

    def set_registry(self, registry: Optional[Any]) -> None:
        self.registry = registry

    def _normalize(self, character: Optional[str]) -> str:
        if self.registry is not None:
            return self.registry.normalize_character(character)
        return normalize_character(character)

    def _voice_ref(self, character: str) -> Tuple[str, str]:
        if self.registry is not None:
            return self.registry.get_voice_spec(character)
        ch = normalize_character(character)
        return VOICES.get(ch, VOICES["consuela"])

    def _cache_key(self, text: str, character: str = "consuela") -> str:
        ch = self._normalize(character)
        ref_wav, ref_txt = self._voice_ref(ch)
        try:
            st = os.stat(ref_wav)
            ref_sig = f"{st.st_mtime_ns}:{st.st_size}"
        except OSError:
            ref_sig = "0:0"
        norm = f"{self.backend}|{ch}|{ref_wav}|{ref_sig}|{ref_txt}|{text.strip()}"
        return hashlib.sha256(norm.encode("utf-8")).hexdigest()[:24]

    def cached_path(self, text: str, character: str = "consuela") -> Optional[str]:
        ch = self._normalize(character)
        ext = ".mp3" if self.backend == "elevenlabs" else ".wav"
        p = os.path.join(CACHE_DIR, f"{self._cache_key(text, ch)}{ext}")
        return p if os.path.exists(p) and os.path.getsize(p) > 512 else None

    def supports_streaming(self) -> bool:
        return self.backend == "qwen3"

    def warmup(self):
        t0 = time.time()
        ref_wav, ref_txt = self._voice_ref("consuela")
        if self.backend == "chatterbox":
            from mlx_audio.tts.utils import load_model
            self._cb_model = load_model("mlx-community/chatterbox-turbo-8bit")
            print(f"[TTS] Loaded chatterbox-turbo-8bit in {time.time() - t0:.2f}s", flush=True)
        elif self.backend == "qwen3":
            import mlx.core as mx
            from mlx_audio.tts.utils import load_model
            self._cb_model = load_model("mlx-community/Qwen3-TTS-12Hz-0.6B-Base-8bit")
            with self._gpu_lock:
                mx.random.seed(QWEN3_SEED)
                for _ in self._cb_model.generate(
                    text="No.",
                    ref_audio=ref_wav,
                    ref_text=ref_txt,
                    stream=True,
                    streaming_interval=0.5,
                    **QWEN3_GEN_KWARGS,
                ):
                    pass
            print(f"[TTS] Loaded + warmed Qwen3-TTS multi-character streaming in {time.time() - t0:.2f}s", flush=True)
        elif self.backend == "elevenlabs":
            from elevenlabs.client import ElevenLabs
            key = subprocess.check_output(
                ["security", "find-generic-password", "-s", "consuela-elevenlabs", "-w"],
                text=True,
            ).strip()
            self._el_client = ElevenLabs(api_key=key)
            print(f"[TTS] Ready elevenlabs in {time.time() - t0:.2f}s", flush=True)
        else:
            raise ValueError(f"Unknown TTS backend: {self.backend}")

    def synthesize_stream(self, text: str, character: str = "consuela") -> Iterator[bytes]:
        ch = self._normalize(character)
        ref_wav, ref_txt = self._voice_ref(ch)
        if self.backend != "qwen3":
            wav_path, _ = self.synthesize(text, character=ch)
            audio, _ = sf.read(wav_path, dtype="float32")
            yield (np.clip(audio, -1.0, 1.0) * 32767.0).astype("<i2").tobytes()
            return

        cached = self.cached_path(text, ch)
        if cached:
            audio, _ = sf.read(cached, dtype="float32")
            if audio.ndim > 1:
                audio = audio.mean(axis=1)
            yield (np.clip(audio, -1.0, 1.0) * 32767.0).astype("<i2").tobytes()
            return

        import mlx.core as mx
        all_chunks = []
        sr = SAMPLE_RATE
        t0 = time.time()
        first_ms = None
        with self._gpu_lock:
            mx.random.seed(QWEN3_SEED)
            for res in self._cb_model.generate(
                text=text,
                ref_audio=ref_wav,
                ref_text=ref_txt,
                stream=True,
                streaming_interval=0.5,
                **QWEN3_GEN_KWARGS,
            ):
                arr = np.array(res.audio, dtype=np.float32).reshape(-1)
                if arr.size == 0:
                    continue
                sr = getattr(res, "sample_rate", sr)
                all_chunks.append(arr)
                if first_ms is None:
                    first_ms = int((time.time() - t0) * 1000)
                yield (np.clip(arr, -1.0, 1.0) * 32767.0).astype("<i2").tobytes()

        if all_chunks:
            full = np.concatenate(all_chunks)
            cache_dst = os.path.join(CACHE_DIR, f"{self._cache_key(text, ch)}.wav")
            tmp_dst = cache_dst + f".{uuid.uuid4().hex[:6]}.tmp"
            try:
                sf.write(tmp_dst, full, sr, format="WAV")
                os.replace(tmp_dst, cache_dst)
            except Exception:
                pass
            tot_ms = int((time.time() - t0) * 1000)
            print(f"[TTS_STREAM] char={ch} ttfa={first_ms}ms total={tot_ms}ms dur={len(full)/sr:.2f}s", flush=True)

    def synthesize(self, text: str, character: str = "consuela") -> tuple[str, int]:
        ch = self._normalize(character)
        cached = self.cached_path(text, ch)
        if cached:
            return cached, 0

        ref_wav, ref_txt = self._voice_ref(ch)
        t0 = time.time()
        ext = ".mp3" if self.backend == "elevenlabs" else ".wav"
        cache_dst = os.path.join(CACHE_DIR, f"{self._cache_key(text, ch)}{ext}")
        tmp_dst = cache_dst + f".{uuid.uuid4().hex[:6]}.tmp"

        if self.backend == "chatterbox":
            with self._gpu_lock:
                chunks = []
                sr = SAMPLE_RATE
                for res in self._cb_model.generate(text=text, ref_audio=ref_wav):
                    chunks.append(np.array(res.audio))
                    sr = res.sample_rate
                audio = np.concatenate(chunks) if len(chunks) > 1 else chunks[0]
            sf.write(tmp_dst, audio, sr, format="WAV")
        elif self.backend == "qwen3":
            import mlx.core as mx
            with self._gpu_lock:
                mx.random.seed(QWEN3_SEED)
                chunks = []
                sr = getattr(self._cb_model, "sample_rate", SAMPLE_RATE)
                for res in self._cb_model.generate(
                    text=text,
                    ref_audio=ref_wav,
                    ref_text=ref_txt,
                    **QWEN3_GEN_KWARGS,
                ):
                    chunks.append(np.array(res.audio, dtype=np.float32))
                    sr = getattr(res, "sample_rate", sr)
                audio = np.concatenate(chunks) if len(chunks) > 1 else chunks[0]
            sf.write(tmp_dst, audio, sr, format="WAV")
        elif self.backend == "elevenlabs":
            stream = self._el_client.text_to_speech.convert(
                voice_id=self._el_voice_id,
                text=text,
                model_id="eleven_flash_v2_5",
                output_format="mp3_44100_128",
            )
            with open(tmp_dst, "wb") as fp:
                for chunk in stream:
                    fp.write(chunk)

        os.replace(tmp_dst, cache_dst)
        ms = int((time.time() - t0) * 1000)
        return cache_dst, ms
