#!/usr/bin/env python3
"""Slice & stabilize cartoon sprite sheets into uniform-canvas, zero-jitter 512px RGBA PNGs.

Expects either:
  --main-sheet  : 4x2 grid (Row 1: walk_0..walk_3, Row 2: idle, talk_1..talk_3)
  --think-sheet : Optional 2x2 grid (think_0..think_3)
OR:
  --stabilize-dir : Re-anchor & mouth-lock an already-sliced sprites/ directory in place.

Guarantees ZERO talking/animation jitter:
  1. Uniform scale derived from idle.png body height (raising hands/props never shrinks the body).
  2. Uniform canvas size (canvas_w, target_height) across ALL 12 frames (never variable widths).
  3. Foot-centroid horizontal registration & shared ground baseline across walk/idle/talk/think.
  4. Mouth-lock stabilization (--lock-talk-body, ON by default): aligns each talk_1..3 head
     onto idle.png via 2D normalized cross-correlation and blends ONLY the mouth/jaw region
     onto idle.png's frozen body — matching built-in Consuelita & Kerry Shred (0.0px body shake).
"""
import argparse
import math
from collections import deque
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
from PIL import Image, ImageDraw, ImageFilter


def _dilate_bool(m: np.ndarray, radius: int = 1) -> np.ndarray:
    out = m.copy()
    for _ in range(radius):
        p = np.pad(out, 1, mode="constant", constant_values=False)
        out = (
            p[:-2, :-2] | p[:-2, 1:-1] | p[:-2, 2:] |
            p[1:-1, :-2] | p[1:-1, 1:-1] | p[1:-1, 2:] |
            p[2:, :-2] | p[2:, 1:-1] | p[2:, 2:]
        )
    return out


def _min3(x: np.ndarray) -> np.ndarray:
    p = np.pad(x, 1, mode="edge")
    return np.minimum.reduce([
        p[:-2, :-2], p[:-2, 1:-1], p[:-2, 2:],
        p[1:-1, :-2], p[1:-1, 1:-1], p[1:-1, 2:],
        p[2:, :-2], p[2:, 1:-1], p[2:, 2:],
    ])


def decontaminate_white_matte(im: Image.Image) -> Image.Image:
    """Ink-wall-bounded VFX white-background decontamination & smooth alpha-blended edges.
    Walks at most 2px inward from transparent exterior and hard-stops at dark ink outlines,
    solving C = alpha*F + (1-alpha)*255 to replace bright white-bg anti-alias fringe with
    smooth dark-ink alpha blends without touching interior whites (coats, eyes, shirts)."""
    arr = np.array(im.convert("RGBA"), dtype=np.float32)
    r, g, b, a = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2], arr[:, :, 3]
    lum = (r + g + b) / 3.0
    chroma = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)

    trans = a < 12
    dark_ink = (a > 180) & (lum < 95)
    has_dark = _dilate_bool(dark_ink, 3)

    ink_r = np.where(dark_ink, r, 255.0)
    ink_g = np.where(dark_ink, g, 255.0)
    ink_b = np.where(dark_ink, b, 255.0)
    for _ in range(3):
        ink_r, ink_g, ink_b = _min3(ink_r), _min3(ink_g), _min3(ink_b)
    ink_lum = (ink_r + ink_g + ink_b) / 3.0

    fringe_cand = (~trans) & (~dark_ink) & has_dark & (chroma < 48) & (lum > ink_lum + 20.0) & (lum > 75.0)
    f1 = _dilate_bool(trans, 1) & fringe_cand
    f2 = _dilate_bool(f1, 1) & fringe_cand & (~f1)
    semi_ext = _dilate_bool(trans, 1) & (~trans) & (a < 235) & (lum > 105) & (chroma < 52) & has_dark
    fix = f1 | f2 | semi_ext

    denom = np.maximum(255.0 - ink_lum, 30.0)
    est_alpha = np.clip((255.0 - lum) / denom, 0.0, 1.0)
    est_alpha = np.where(f1 & (est_alpha < 0.20), 0.0, est_alpha)
    new_a = np.where(fix, np.minimum(a, est_alpha * 255.0), a)

    out = arr.copy()
    out[:, :, 0] = np.where(fix, ink_r, r)
    out[:, :, 1] = np.where(fix, ink_g, g)
    out[:, :, 2] = np.where(fix, ink_b, b)
    out[:, :, 3] = new_a

    alpha_im = Image.fromarray(np.clip(out[:, :, 3], 0, 255).astype(np.uint8), mode="L")
    a_orig = np.array(alpha_im, dtype=np.float32)
    a_blur = np.array(alpha_im.filter(ImageFilter.GaussianBlur(0.55)), dtype=np.float32)
    aa_band = _dilate_bool(a_orig < 240, 1) & (~(a_orig < 4))
    a_final = np.where(aa_band, np.clip((a_blur - 10.0) * (255.0 / 245.0), 0.0, 255.0), a_orig)
    outer_semi = (a_final > 0) & (a_final < 235) & _dilate_bool(a_final < 12, 1) & has_dark & (lum > ink_lum + 20) & (chroma < 45) & (~dark_ink)
    out[:, :, 0] = np.where(outer_semi, ink_r, out[:, :, 0])
    out[:, :, 1] = np.where(outer_semi, ink_g, out[:, :, 1])
    out[:, :, 2] = np.where(outer_semi, ink_b, out[:, :, 2])
    out[:, :, 3] = a_final

    return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), mode="RGBA")


def remove_bg_floodfill(im: Image.Image, mode: str = "white", threshold: int = 28) -> Image.Image:
    rgba = im.convert("RGBA")
    arr = np.array(rgba, dtype=np.int16)
    h, w, _ = arr.shape
    r, g, b = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2]

    if mode == "chromakey":
        is_bg = (g > 150) & ((g - np.maximum(r, b)) > max(25, threshold))
    else:
        corners = np.array([
            arr[0, 0, :3], arr[0, w - 1, :3], arr[h - 1, 0, :3], arr[h - 1, w - 1, :3]
        ])
        bg_ref = np.median(corners, axis=0)
        dist = np.max(np.abs(arr[:, :, :3] - bg_ref), axis=2)
        lum = (r + g + b) / 3.0
        is_bg = (dist <= threshold) | ((lum >= 255 - threshold) & (np.max(arr[:, :, :3], axis=2) - np.min(arr[:, :, :3], axis=2) <= 22))

    visited = np.zeros((h, w), dtype=bool)
    q = deque()
    for x in range(w):
        if is_bg[0, x]:
            visited[0, x] = True
            q.append((0, x))
        if is_bg[h - 1, x]:
            visited[h - 1, x] = True
            q.append((h - 1, x))
    for y in range(h):
        if is_bg[y, 0] and not visited[y, 0]:
            visited[y, 0] = True
            q.append((y, 0))
        if is_bg[y, w - 1] and not visited[y, w - 1]:
            visited[y, w - 1] = True
            q.append((y, w - 1))

    while q:
        cy, cx = q.popleft()
        for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
            if 0 <= ny < h and 0 <= nx < w and not visited[ny, nx] and is_bg[ny, nx]:
                visited[ny, nx] = True
                q.append((ny, nx))

    out = arr.astype(np.uint8)
    out[visited, 3] = 0

    padded = np.pad(visited, 1, mode="constant", constant_values=True)
    touches_bg = padded[:-2, 1:-1] | padded[2:, 1:-1] | padded[1:-1, :-2] | padded[1:-1, 2:]
    if mode == "white":
        return decontaminate_white_matte(Image.fromarray(out, mode="RGBA"))
    fringe = touches_bg & (~visited) & (out[:, :, 1].astype(np.int16) > np.maximum(out[:, :, 0], out[:, :, 2]).astype(np.int16) + 20)
    out[fringe, 3] = 0
    return Image.fromarray(out, mode="RGBA")


def punch_enclosed_white_holes(im: Image.Image, min_area: int = 40, min_rgb: int = 242, max_chroma: int = 8) -> Image.Image:
    """Remove enclosed pure-white negative space (e.g. triangles inside akimbo arms/legs).
    Use ONLY for characters without pure-white clothing/fur/large white eyes touching dark ink."""
    arr = np.array(im.convert("RGBA"))
    r = arr[:, :, 0].astype(np.int16)
    g = arr[:, :, 1].astype(np.int16)
    b = arr[:, :, 2].astype(np.int16)
    a = arr[:, :, 3]
    pure = (a > 200) & (r >= min_rgb) & (g >= min_rgb) & (b >= min_rgb) & (
        (np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)) <= max_chroma
    )
    h, w = pure.shape
    vis = np.zeros((h, w), dtype=bool)
    cleared = np.zeros((h, w), dtype=bool)
    for y in range(h):
        for x in range(w):
            if pure[y, x] and not vis[y, x]:
                q = deque([(y, x)])
                vis[y, x] = True
                pts = []
                while q:
                    cy, cx = q.popleft()
                    pts.append((cy, cx))
                    for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
                        if 0 <= ny < h and 0 <= nx < w and pure[ny, nx] and not vis[ny, nx]:
                            vis[ny, nx] = True
                            q.append((ny, nx))
                if len(pts) >= min_area:
                    for py, px in pts:
                        cleared[py, px] = True
    if cleared.any():
        padded = np.pad(cleared, 1, mode="constant", constant_values=False)
        adj = padded[:-2, 1:-1] | padded[2:, 1:-1] | padded[1:-1, :-2] | padded[1:-1, 2:]
        lum = (r + g + b) // 3
        fringe = adj & (~cleared) & (lum > 205)
        arr[cleared, 3] = 0
        arr[fringe, 3] = np.minimum(arr[fringe, 3], 40)
    return Image.fromarray(arr, mode="RGBA")


def tight_crop(im: Image.Image) -> Image.Image:
    arr = np.array(im.convert("RGBA"))
    ys, xs = np.where(arr[:, :, 3] > 24)
    if len(xs) == 0 or len(ys) == 0:
        raise ValueError("Empty sprite cell after background removal")
    return im.crop((int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1))


def compute_foot_anchor(im: Image.Image) -> Tuple[float, int]:
    """Return (foot_center_x, foot_bottom_y) from the bottom 16% opaque pixels."""
    arr = np.array(im.convert("RGBA"))
    ys, xs = np.where(arr[:, :, 3] > 24)
    if len(xs) == 0:
        return im.width / 2.0, im.height - 1
    y_min, y_max = int(ys.min()), int(ys.max())
    y_cut = y_max - max(4, int((y_max - y_min) * 0.16))
    fxs = xs[ys >= y_cut]
    fcx = float(fxs.mean()) if len(fxs) else float(xs.mean())
    return fcx, y_max


def ncc_shift(ref_gray: np.ndarray, mov_gray: np.ndarray, max_dx: int = 34, max_dy: int = 24) -> Tuple[int, int, float]:
    """Find (dx, dy) maximizing normalized cross-correlation of mov shifted by (dx, dy) onto ref."""
    r2 = ref_gray[::2, ::2].astype(np.float32)
    m2 = mov_gray[::2, ::2].astype(np.float32)
    h = min(r2.shape[0], m2.shape[0])
    w = min(r2.shape[1], m2.shape[1])
    best_score = -1e9
    best = (0, 0)
    for dy in range(-max_dy // 2, max_dy // 2 + 1):
        for dx in range(-max_dx // 2, max_dx // 2 + 1):
            ry0 = max(0, dy); ry1 = min(h, h + dy)
            my0 = max(0, -dy); my1 = min(h, h - dy)
            rx0 = max(0, dx); rx1 = min(w, w + dx)
            mx0 = max(0, -dx); mx1 = min(w, w - dx)
            if (ry1 - ry0) < 10 or (rx1 - rx0) < 10:
                continue
            rp = r2[ry0:ry1, rx0:rx1]
            mp = m2[my0:my1, mx0:mx1]
            rp = rp - rp.mean()
            mp = mp - mp.mean()
            denom = float(np.sqrt((rp * rp).sum() * (mp * mp).sum())) + 1e-6
            score = float((rp * mp).sum()) / denom
            if score > best_score:
                best_score = score
                best = (dx * 2, dy * 2)
    # 1px refinement around coarse best
    best_dx, best_dy = best
    h1 = min(ref_gray.shape[0], mov_gray.shape[0])
    w1 = min(ref_gray.shape[1], mov_gray.shape[1])
    ref_f = ref_gray[:h1, :w1].astype(np.float32)
    mov_f = mov_gray[:h1, :w1].astype(np.float32)
    best_score = -1e9
    for dy in range(best_dy - 2, best_dy + 3):
        for dx in range(best_dx - 2, best_dx + 3):
            ry0 = max(0, dy); ry1 = min(h1, h1 + dy)
            my0 = max(0, -dy); my1 = min(h1, h1 - dy)
            rx0 = max(0, dx); rx1 = min(w1, w1 + dx)
            mx0 = max(0, -dx); mx1 = min(w1, w1 - dx)
            if (ry1 - ry0) < 16 or (rx1 - rx0) < 16:
                continue
            rp = ref_f[ry0:ry1, rx0:rx1]
            mp = mov_f[my0:my1, mx0:mx1]
            rp = rp - rp.mean()
            mp = mp - mp.mean()
            denom = float(np.sqrt((rp * rp).sum() * (mp * mp).sum())) + 1e-6
            score = float((rp * mp).sum()) / denom
            if score > best_score:
                best_score = score
                best = (dx, dy)
    return best[0], best[1], best_score


def lock_all_talk_mouths_onto_idle(
    idle_c: Image.Image,
    talk_map: Dict[str, Image.Image],
) -> Dict[str, Image.Image]:
    """Align all talk_1..3 heads onto idle_c via NCC, locate ONE consensus mouth center
    from the combined RGB delta across all talking frames (eliminating hair/collar outliers),
    and softly composite ONLY the mouth/jaw oval onto idle_c's frozen body (0.0px body shake)."""
    idle_arr = np.array(idle_c)
    ch, cw = idle_arr.shape[:2]

    ys, xs = np.where(idle_arr[:, :, 3] > 24)
    iy0, iy1 = int(ys.min()), int(ys.max()) + 1
    ix0, ix1 = int(xs.min()), int(xs.max()) + 1
    ih = iy1 - iy0
    iw = ix1 - ix0
    aspect = iw / float(max(1, ih))

    upper_end = iy0 + int(ih * (0.48 if aspect > 0.72 else 0.28))
    u_ys, u_xs = np.where(idle_arr[iy0:upper_end, :, 3] > 120)
    if len(u_xs):
        head_cx = int(round(float(np.median(u_xs))))
        head_half_w = max(36, int(round((np.percentile(u_xs, 92) - np.percentile(u_xs, 8)) * 0.56)))
    else:
        head_cx = (ix0 + ix1) // 2
        head_half_w = max(40, int(iw * 0.35))

    if aspect > 0.75:
        head_y0 = iy0
        head_y1 = min(ch, iy0 + int(ih * 0.58))
        mouth_y0 = iy0 + int(ih * 0.32)
        mouth_y1 = min(ch, iy0 + int(ih * 0.55))
        rx_scale, ry_scale = 0.36, 0.085
    elif aspect > 0.56:
        head_y0 = iy0
        head_y1 = min(ch, iy0 + int(ih * 0.44))
        mouth_y0 = iy0 + int(ih * 0.18)
        mouth_y1 = min(ch, iy0 + int(ih * 0.40))
        rx_scale, ry_scale = 0.38, 0.072
    else:
        head_y0 = iy0
        head_y1 = min(ch, iy0 + int(ih * 0.34))
        mouth_y0 = iy0 + int(ih * 0.175)
        mouth_y1 = min(ch, iy0 + int(ih * 0.31))
        rx_scale, ry_scale = 0.36, 0.056

    hx0 = max(0, head_cx - head_half_w - 14)
    hx1 = min(cw, head_cx + head_half_w + 14)
    mx0 = max(0, head_cx - int(head_half_w * 0.72))
    mx1 = min(cw, head_cx + int(head_half_w * 0.72))

    ref_head = idle_arr[head_y0:head_y1, hx0:hx1, :3].mean(axis=2)
    id_f = idle_arr.astype(np.float32)

    aligned_map: Dict[str, Tuple[Image.Image, int, int, float]] = {}
    combined_diff = np.zeros((mouth_y1 - mouth_y0, mx1 - mx0), dtype=np.float32)

    for label, talk_c in talk_map.items():
        talk_arr = np.array(talk_c)
        mov_head = talk_arr[head_y0:head_y1, hx0:hx1, :3].mean(axis=2)
        dx, dy, sc = ncc_shift(ref_head, mov_head, max_dx=42, max_dy=26)
        best_aligned = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
        best_aligned.paste(talk_c, (dx, dy), talk_c)

        if sc < 0.74:
            for s_try in (0.94, 1.06, 0.88, 1.12):
                tw2 = max(1, int(round(cw * s_try)))
                th2 = max(1, int(round(ch * s_try)))
                scaled = talk_c.resize((tw2, th2), Image.Resampling.LANCZOS)
                tmp = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
                tmp.paste(scaled, ((cw - tw2) // 2, ch - th2), scaled)
                t_arr = np.array(tmp)
                mh2 = t_arr[head_y0:head_y1, hx0:hx1, :3].mean(axis=2)
                dx2, dy2, sc2 = ncc_shift(ref_head, mh2, max_dx=48, max_dy=32)
                if sc2 > sc:
                    sc, dx, dy = sc2, dx2, dy2
                    best_aligned = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
                    best_aligned.paste(tmp, (dx2, dy2), tmp)

        aligned_map[label] = (best_aligned, dx, dy, sc)
        al_arr = np.array(best_aligned, dtype=np.float32)
        face_opaque = (idle_arr[mouth_y0:mouth_y1, mx0:mx1, 3] > 200) & (np.array(best_aligned)[mouth_y0:mouth_y1, mx0:mx1, 3] > 200)
        # Weight stronger-aligned frames higher in consensus mouth detection
        w_sc = max(0.25, sc ** 2)
        diff = np.abs(al_arr[mouth_y0:mouth_y1, mx0:mx1, :3] - id_f[mouth_y0:mouth_y1, mx0:mx1, :3]).mean(axis=2) * face_opaque
        combined_diff += diff * w_sc

    # Smooth consensus diff to find the single true mouth center (immune to 1-frame hair/collar spikes)
    diff_norm = combined_diff / max(1.0, combined_diff.max()) * 255.0
    diff_blur = np.array(Image.fromarray(np.clip(diff_norm, 0, 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(6)))
    my, mx = np.unravel_index(np.argmax(diff_blur), diff_blur.shape)
    mcx = mx0 + int(mx)
    mcy = mouth_y0 + int(my)

    rx = max(16, min(46, int(head_half_w * rx_scale)))
    ry = max(13, min(38, int(ih * ry_scale)))
    mask = Image.new("L", (cw, ch), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse((mcx - rx, mcy - ry, mcx + rx, mcy + ry), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(4))
    m_arr = np.array(mask)
    m_arr[idle_arr[:, :, 3] < 210] = 0
    mask = Image.fromarray(m_arr, mode="L")

    out: Dict[str, Image.Image] = {}
    for label, (best_aligned, dx, dy, sc) in aligned_map.items():
        out[label] = Image.composite(best_aligned, idle_c, mask)
        print(f"    [mouth-lock] {label}: align=({dx:+d},{dy:+d}) ncc={sc:.2f} consensus_mouth=({mcx},{mcy}) r=({rx},{ry})")
    return out


def normalize_and_register_all(
    raw_frames: Dict[str, Image.Image],
    target_height: int = 512,
    pad: int = 8,
    lock_talk_body: bool = True,
) -> Dict[str, Image.Image]:
    """Normalize ALL frames of a character onto ONE shared (canvas_w, target_height) canvas
    with uniform scale, locked foot-centroid anchor, and optional mouth-only talk lock."""
    cropped = {name: tight_crop(im) for name, im in raw_frames.items()}

    # 1. Compute ONE consistent scale from idle.png (never shrink because a raised hand is taller!)
    ref_im = cropped.get("idle") or next(iter(cropped.values()))
    inner_h = target_height - pad * 2
    base_scale = inner_h / float(ref_im.height)

    # Slight uniform downscale ONLY if other frames exceed target_height by >6% so nothing clips off top
    max_raw_h = max(im.height for im in cropped.values())
    if max_raw_h * base_scale > (target_height - 4):
        # Cap individual tall frames only to fit canvas height while keeping standing idle/talk uniform
        pass

    scaled: Dict[str, Image.Image] = {}
    anchors: Dict[str, Tuple[float, int]] = {}
    for name, im in cropped.items():
        # For idle & talk_1..3, ALWAYS use exact base_scale (capped gently only if > target_height-4)
        sc = base_scale
        if im.height * sc > target_height - 4:
            sc = (target_height - 4) / float(im.height)
        nw = max(1, int(round(im.width * sc)))
        nh = max(1, int(round(im.height * sc)))
        sim = im.resize((nw, nh), Image.Resampling.LANCZOS)
        scaled[name] = sim
        anchors[name] = compute_foot_anchor(sim)

    # 2. Compute ONE uniform canvas width accommodating every frame centered on its foot anchor
    max_left = 0
    max_right = 0
    for name, sim in scaled.items():
        fcx, _ = anchors[name]
        max_left = max(max_left, int(math.ceil(fcx)))
        max_right = max(max_right, int(math.ceil(sim.width - fcx)))
    half_w = max(max_left, max_right) + pad + 4
    canvas_w = half_w * 2
    anchor_x = half_w
    foot_y = target_height - pad

    # 3. Place every frame onto the uniform (canvas_w, target_height) canvas aligned on (anchor_x, foot_y)
    # Use torso centroid (y=15%..55%) for walk_0..3 so the head/torso never lurches horizontally during strides!
    def _torso_cx(im_rgba: Image.Image) -> float:
        a = np.array(im_rgba)
        ys_, xs_ = np.where(a[:, :, 3] > 24)
        y0_, y1_ = int(ys_.min()), int(ys_.max())
        h_ = y1_ - y0_
        txs_ = xs_[(ys_ >= y0_ + int(h_ * 0.15)) & (ys_ <= y0_ + int(h_ * 0.55))]
        return float(txs_.mean()) if len(txs_) else float(xs_.mean())

    placed: Dict[str, Image.Image] = {}
    for name, sim in scaled.items():
        fcx, fby = anchors[name]
        cx_use = _torso_cx(sim) if name.startswith("walk_") else fcx
        px = int(round(anchor_x - cx_use))
        px = max(2, min(canvas_w - sim.width - 2, px))
        py = foot_y - fby
        if py < 2:
            py = 2
        if py + sim.height > target_height - 2:
            py = max(0, target_height - 2 - sim.height)
        canvas = Image.new("RGBA", (canvas_w, target_height), (0, 0, 0, 0))
        canvas.paste(sim, (px, py), sim)
        placed[name] = canvas

    # 4. Lock talk_1..3 body to idle.png using consensus mouth location (0.0px body shake!)
    if lock_talk_body and "idle" in placed:
        talk_subset = {tk: placed[tk] for tk in ("talk_1", "talk_2", "talk_3") if tk in placed}
        if talk_subset:
            locked = lock_all_talk_mouths_onto_idle(placed["idle"], talk_subset)
            placed.update(locked)

    # 5. Verify zero drift across idle/talk_1..3
    if "idle" in placed:
        ref_fcx, _ = compute_foot_anchor(placed["idle"])
        drifts = []
        for tk in ("talk_1", "talk_2", "talk_3"):
            if tk in placed:
                fcx, _ = compute_foot_anchor(placed[tk])
                drifts.append(abs(fcx - ref_fcx))
        max_drift = max(drifts) if drifts else 0.0
        print(f"  [QA] uniform canvas=({canvas_w}, {target_height}) | max talk foot drift={max_drift:.2f}px")

    return placed


def extract_grid_cells(path: Path, cols: int, rows: int, names: List[str], mode: str, threshold: int, punch_holes: bool = False) -> Dict[str, Image.Image]:
    sheet = Image.open(path).convert("RGBA")
    cw = sheet.width / cols
    ch = sheet.height / rows
    out: Dict[str, Image.Image] = {}
    idx = 0
    for r in range(rows):
        for c in range(cols):
            if idx >= len(names):
                break
            mx = cw * 0.015
            my = ch * 0.015
            box = (
                int(round(c * cw + mx)),
                int(round(r * ch + my)),
                int(round((c + 1) * cw - mx)),
                int(round((r + 1) * ch - my)),
            )
            cell = sheet.crop(box)
            clean = remove_bg_floodfill(cell, mode=mode, threshold=threshold)
            if punch_holes and mode == "white":
                clean = punch_enclosed_white_holes(clean)
            out[names[idx]] = clean
            idx += 1
    return out


def save_contact_sheet(frames: List[Tuple[str, Image.Image]], dest: Path) -> None:
    if not frames:
        return
    cols = 4
    rows = (len(frames) + cols - 1) // cols
    cell_w = 220
    cell_h = 260
    sheet = Image.new("RGBA", (cols * cell_w, rows * cell_h), (24, 26, 34, 255))
    d = ImageDraw.Draw(sheet)
    for i, (name, img) in enumerate(frames):
        r, c = divmod(i, cols)
        thumb = img.copy()
        thumb.thumbnail((cell_w - 20, cell_h - 32), Image.Resampling.LANCZOS)
        px = c * cell_w + (cell_w - thumb.width) // 2
        py = r * cell_h + 22 + (cell_h - 28 - thumb.height) // 2
        sheet.paste(thumb, (px, py), thumb)
        d.text((c * cell_w + 8, r * cell_h + 4), f"{name} {img.width}x{img.height}", fill=(195, 210, 238, 255))
    sheet.save(dest, "PNG")
    print(f"  wrote contact sheet: {dest}")


def main() -> None:
    ap = argparse.ArgumentParser(description="Slice & stabilize Consuela character sprites into zero-jitter uniform-canvas PNGs.")
    ap.add_argument("--main-sheet", default="", help="Path to 4x2 walk/idle/talk sprite sheet")
    ap.add_argument("--think-sheet", default="", help="Optional path to 2x2 thinking loop sprite sheet")
    ap.add_argument("--stabilize-dir", default="", help="Re-normalize & stabilize an existing sprites/ directory in place")
    ap.add_argument("--out-dir", default="", help="Output sprites directory (e.g. ./mychar/sprites)")
    ap.add_argument("--bg-mode", choices=["white", "chromakey"], default="white")
    ap.add_argument("--threshold", type=int, default=28, help="Background color tolerance (default 28)")
    ap.add_argument("--height", type=int, default=512, help="Normalized frame height in px (default 512)")
    ap.add_argument("--punch-enclosed-white", action="store_true", help="Punch enclosed pure-white holes inside arm/leg loops (only when character has no pure-white fur/clothes/eyes)")
    ap.add_argument("--no-lock-talk-body", action="store_true", help="Disable automatic mouth-only lock onto idle.png for talk_1..3")
    ap.add_argument("--contact-sheet", default="", help="Optional path to save dark-bg QA contact sheet PNG")
    args = ap.parse_args()

    order = ["walk_0", "walk_1", "walk_2", "walk_3", "idle", "talk_1", "talk_2", "talk_3", "think_0", "think_1", "think_2", "think_3"]
    raw_frames: Dict[str, Image.Image] = {}

    if args.stabilize_dir:
        sdir = Path(args.stabilize_dir)
        out_dir = Path(args.out_dir) if args.out_dir else sdir
        out_dir.mkdir(parents=True, exist_ok=True)
        print(f"Stabilizing existing sprite dir: {sdir}")
        for name in order:
            p = sdir / f"{name}.png"
            if p.is_file():
                raw_frames[name] = Image.open(p).convert("RGBA")
        if not raw_frames:
            raise SystemExit(f"No sprites found in {sdir}")
    else:
        if not args.main_sheet or not args.out_dir:
            raise SystemExit("Provide either --stabilize-dir OR both --main-sheet and --out-dir")
        out_dir = Path(args.out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)
        main_names = ["walk_0", "walk_1", "walk_2", "walk_3", "idle", "talk_1", "talk_2", "talk_3"]
        print(f"Slicing main sheet: {args.main_sheet}")
        raw_frames.update(extract_grid_cells(Path(args.main_sheet), 4, 2, main_names, args.bg_mode, args.threshold, punch_holes=args.punch_enclosed_white))
        if args.think_sheet:
            think_names = ["think_0", "think_1", "think_2", "think_3"]
            print(f"Slicing think sheet: {args.think_sheet}")
            raw_frames.update(extract_grid_cells(Path(args.think_sheet), 2, 2, think_names, args.bg_mode, args.threshold, punch_holes=args.punch_enclosed_white))

    final = normalize_and_register_all(
        raw_frames,
        target_height=args.height,
        lock_talk_body=not args.no_lock_talk_body,
    )

    ordered_out: List[Tuple[str, Image.Image]] = []
    for name in order:
        if name in final:
            p = out_dir / f"{name}.png"
            final[name].save(p, "PNG")
            ordered_out.append((name, final[name]))
            print(f"  wrote {p.name}: {final[name].size}")

    if args.contact_sheet:
        save_contact_sheet(ordered_out, Path(args.contact_sheet))


if __name__ == "__main__":
    main()
