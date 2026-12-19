#!/usr/bin/env python3
"""Render a 3-second 24fps 3-panel QA video (WALK | THINK | TALK) on a dark #161717 background
with red anchor reference ticks + print automated zero-jitter and zero-white-halo metrics.

Usage:
  python3 scripts/qa_preview.py --sprites-dir /path/to/<id>/sprites --out /path/to/<id>_qa.mp4
"""
import argparse
import subprocess
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFont


def dilate(m: np.ndarray, r: int = 1) -> np.ndarray:
    out = m.copy()
    for _ in range(r):
        p = np.pad(out, 1, mode="constant", constant_values=False)
        out = (
            p[:-2, :-2] | p[:-2, 1:-1] | p[:-2, 2:] |
            p[1:-1, :-2] | p[1:-1, 1:-1] | p[1:-1, 2:] |
            p[2:, :-2] | p[2:, 1:-1] | p[2:, 2:]
        )
    return out


def foot_cx(im: Image.Image) -> float:
    arr = np.array(im.convert("RGBA"))
    ys, xs = np.where(arr[:, :, 3] > 24)
    if not len(xs):
        return im.width / 2.0
    y_cut = int(ys.max()) - max(4, int((ys.max() - ys.min()) * 0.16))
    fxs = xs[ys >= y_cut]
    return float(fxs.mean()) if len(fxs) else float(xs.mean())


def bright_halo_px(im: Image.Image) -> int:
    arr = np.array(im.convert("RGBA"))
    a = arr[:, :, 3]
    trans = a < 12
    ring1 = dilate(trans, 1) & (~trans)
    r, g, b = arr[:, :, 0].astype(int), arr[:, :, 1].astype(int), arr[:, :, 2].astype(int)
    lum = (r + g + b) // 3
    chroma = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)
    return int((ring1 & (lum > 140) & (chroma < 35)).sum())


def main() -> None:
    ap = argparse.ArgumentParser(description="Render 3-panel 24fps QA video + check jitter/halo metrics.")
    ap.add_argument("--sprites-dir", required=True, help="Directory containing idle.png, walk_0..3, talk_1..3, think_0..3")
    ap.add_argument("--out", required=True, help="Output MP4 path (e.g. /tmp/char_qa.mp4)")
    ap.add_argument("--label", default="", help="Optional character label")
    args = ap.parse_args()

    sdir = Path(args.sprites_dir)
    label = args.label or sdir.parent.name

    idle = Image.open(sdir / "idle.png").convert("RGBA")
    walks = [Image.open(sdir / f"walk_{i}.png").convert("RGBA") for i in range(4) if (sdir / f"walk_{i}.png").is_file()]
    talks = [idle] + [Image.open(sdir / f"talk_{i}.png").convert("RGBA") for i in (1, 2, 3) if (sdir / f"talk_{i}.png").is_file()]
    thinks = [Image.open(sdir / f"think_{i}.png").convert("RGBA") for i in range(4) if (sdir / f"think_{i}.png").is_file()]
    if not walks:
        walks = [idle]
    if not thinks:
        thinks = [idle]

    # Automated QA checks
    all_imgs = walks + talks + thinks
    sizes = sorted({im.size for im in all_imgs})
    ref_fcx = foot_cx(idle)
    talk_drift = max((abs(foot_cx(im) - ref_fcx) for im in talks), default=0.0)
    think_drift = max((abs(foot_cx(im) - ref_fcx) for im in thinks), default=0.0)
    max_halo = max((bright_halo_px(im) for im in all_imgs), default=0)

    print(f"QA METRICS [{label}]:")
    print(f"  uniform_sizes  : {sizes} ({'PASS' if len(sizes) == 1 else 'FAIL: variable widths!'})")
    print(f"  talk_foot_drift: {talk_drift:.2f}px ({'PASS' if talk_drift <= 2.0 else 'FAIL'})")
    print(f"  think_drift    : {think_drift:.2f}px ({'PASS' if think_drift <= 4.0 else 'WARN'})")
    print(f"  max_white_halo : {max_halo}px ({'PASS' if max_halo <= 60 else 'WARN: check edges on dark bg'})")

    W, H, FPS = 960, 440, 24
    try:
        font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", 18)
    except Exception:
        font = ImageFont.load_default()

    def prep(im: Image.Image, th: int = 340) -> Image.Image:
        f = im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        sc = th / float(f.height)
        return f.resize((max(1, int(round(f.width * sc))), th), Image.Resampling.LANCZOS)

    w_p = [prep(im) for im in walks]
    t_p = [prep(im) for im in thinks]
    s_p = [prep(im) for im in talks]
    talk_seq = [0, 1, 2, 3, 2, 1, 0, 2, 3, 1, 2, 3, 2, 0]

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    ff = subprocess.Popen(
        ["ffmpeg", "-y", "-f", "rawvideo", "-vcodec", "rawvideo", "-pix_fmt", "rgb24",
         "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
         "-c:v", "libx264", "-preset", "ultrafast", "-crf", "22", "-pix_fmt", "yuv420p", str(out_path)],
        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    for f in range(72):
        bg = Image.new("RGBA", (W, H), (22, 23, 23, 255))  # dark WhatsApp-like bg exposes any white halo!
        d = ImageDraw.Draw(bg)
        d.text((18, 14), f"{label.upper()}  |  LEFT: Walk   ·   CENTER: Think Loop   ·   RIGHT: Talk Lip-Sync", font=font, fill=(238, 242, 255, 255))
        d.line((0, 44, W, 44), fill=(255, 255, 255, 32), width=1)
        d.line((18, 412, W - 18, 412), fill=(90, 178, 255, 90), width=1)
        for cx in (160, 480, 800):
            d.line((cx, 404, cx, 422), fill=(255, 100, 100, 160), width=1)
        for cx, im in (
            (160, w_p[(f // 4) % len(w_p)]),
            (480, t_p[(f // 6) % len(t_p)]),
            (800, s_p[talk_seq[(f // 3) % len(talk_seq)] % len(s_p)]),
        ):
            bg.paste(im, (cx - im.width // 2, 412 - im.height), im)
        ff.stdin.write(bg.convert("RGB").tobytes())
    ff.stdin.close()
    ff.wait()
    print(f"WROTE QA VIDEO: {out_path}")


if __name__ == "__main__":
    main()
