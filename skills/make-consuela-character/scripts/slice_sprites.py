#!/usr/bin/env python3
"""Slice cartoon sprite sheets into transparent, baseline-aligned 512px RGBA PNGs.

Expects:
  --main-sheet  : 4x2 grid (Row 1: walk_0..walk_3, Row 2: idle, talk_1..talk_3)
  --think-sheet : Optional 2x2 grid (think_0..think_3)

Removes flat white (or chroma-green) background via edge flood-fill with soft
anti-aliased fringe cleanup so interior whites (eyes, shirts, teeth) stay intact.
"""
import argparse
from collections import deque
from pathlib import Path
from typing import List, Tuple

import numpy as np
from PIL import Image


def remove_bg_floodfill(im: Image.Image, mode: str = "white", threshold: int = 28) -> Image.Image:
    rgba = im.convert("RGBA")
    arr = np.array(rgba, dtype=np.int16)
    h, w, _ = arr.shape
    r, g, b = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2]

    if mode == "chromakey":
        # Bright green screen: green much higher than red and blue
        is_bg = (g > 150) & ((g - np.maximum(r, b)) > max(25, threshold))
    else:
        # Near-white background (adaptive to corner sample too)
        corners = np.array([
            arr[0, 0, :3], arr[0, w - 1, :3], arr[h - 1, 0, :3], arr[h - 1, w - 1, :3]
        ])
        bg_ref = np.median(corners, axis=0)
        dist = np.max(np.abs(arr[:, :, :3] - bg_ref), axis=2)
        lum = (r + g + b) / 3.0
        is_bg = (dist <= threshold) | ((lum >= 255 - threshold) & (np.max(arr[:, :, :3], axis=2) - np.min(arr[:, :, :3], axis=2) <= 22))

    visited = np.zeros((h, w), dtype=bool)
    q = deque()

    # Seed flood fill from all 4 border edges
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

    # Soften 1px bright fringe bordering removed background
    alpha = out[:, :, 3]
    padded = np.pad(visited, 1, mode="constant", constant_values=True)
    touches_bg = (
        padded[:-2, 1:-1] | padded[2:, 1:-1] | padded[1:-1, :-2] | padded[1:-1, 2:]
    )
    lum = (out[:, :, 0].astype(np.int16) + out[:, :, 1].astype(np.int16) + out[:, :, 2].astype(np.int16)) // 3
    if mode == "white":
        fringe = touches_bg & (~visited) & (lum > 215)
        out[fringe, 3] = np.minimum(out[fringe, 3], 70)
    else:
        fringe = touches_bg & (~visited) & (out[:, :, 1].astype(np.int16) > np.maximum(out[:, :, 0], out[:, :, 2]).astype(np.int16) + 20)
        out[fringe, 3] = 0

    return Image.fromarray(out, mode="RGBA")


def crop_and_normalize(im: Image.Image, target_height: int = 512, pad: int = 8) -> Image.Image:
    # Trim stray near-invisible pixels before computing tight bbox
    arr = np.array(im)
    mask = arr[:, :, 3] > 24
    ys, xs = np.where(mask)
    if len(xs) == 0 or len(ys) == 0:
        raise ValueError("Empty sprite cell after background removal")
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    cropped = im.crop((x0, y0, x1, y1))

    inner_h = target_height - (pad * 2)
    scale = inner_h / float(cropped.height)
    new_w = max(1, int(round(cropped.width * scale)))
    new_h = max(1, int(round(cropped.height * scale)))
    resized = cropped.resize((new_w, new_h), Image.Resampling.LANCZOS)

    canvas = Image.new("RGBA", (new_w + pad * 2, target_height), (0, 0, 0, 0))
    # Align feet consistently at bottom (target_height - pad)
    paste_y = target_height - pad - new_h
    canvas.paste(resized, (pad, paste_y), resized)
    return canvas


def punch_enclosed_white_holes(im: Image.Image, min_area: int = 40, min_rgb: int = 242, max_chroma: int = 8) -> Image.Image:
    """Remove enclosed pure-white negative space (e.g. triangles inside akimbo arms/legs).
    Use ONLY for characters without large pure-white clothing/fur touching dark ink."""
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
        # Expand 1px into bright anti-aliased fringe bordering the punched hole
        padded = np.pad(cleared, 1, mode="constant", constant_values=False)
        adj = padded[:-2, 1:-1] | padded[2:, 1:-1] | padded[1:-1, :-2] | padded[1:-1, 2:]
        lum = (r + g + b) // 3
        fringe = adj & (~cleared) & (lum > 205)
        arr[cleared, 3] = 0
        arr[fringe, 3] = np.minimum(arr[fringe, 3], 40)
    return Image.fromarray(arr, mode="RGBA")


def slice_grid(path: Path, cols: int, rows: int, names: List[str], out_dir: Path, mode: str, threshold: int, height: int, punch_holes: bool = False) -> List[Tuple[str, Image.Image]]:
    sheet = Image.open(path).convert("RGBA")
    cw = sheet.width / cols
    ch = sheet.height / rows
    results = []
    idx = 0
    for r in range(rows):
        for c in range(cols):
            if idx >= len(names):
                break
            # Inset 1.5% on each cell edge to avoid adjacent-cell bleed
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
            norm = crop_and_normalize(clean, target_height=height)
            out_path = out_dir / f"{names[idx]}.png"
            norm.save(out_path, "PNG")
            results.append((names[idx], norm))
            print(f"  wrote {out_path.name}: {norm.size}")
            idx += 1
    return results


def save_contact_sheet(frames: List[Tuple[str, Image.Image]], dest: Path) -> None:
    if not frames:
        return
    cols = 4
    rows = (len(frames) + cols - 1) // cols
    cell_w = 220
    cell_h = 260
    sheet = Image.new("RGBA", (cols * cell_w, rows * cell_h), (24, 26, 34, 255))
    for i, (name, img) in enumerate(frames):
        r, c = divmod(i, cols)
        thumb = img.copy()
        thumb.thumbnail((cell_w - 20, cell_h - 28), Image.Resampling.LANCZOS)
        px = c * cell_w + (cell_w - thumb.width) // 2
        py = r * cell_h + (cell_h - thumb.height) // 2
        sheet.paste(thumb, (px, py), thumb)
    sheet.save(dest, "PNG")
    print(f"  wrote contact sheet: {dest}")


def main() -> None:
    ap = argparse.ArgumentParser(description="Slice Consuela character sprite sheets into transparent normalized PNGs.")
    ap.add_argument("--main-sheet", required=True, help="Path to 4x2 walk/idle/talk sprite sheet")
    ap.add_argument("--think-sheet", default="", help="Optional path to 2x2 thinking loop sprite sheet")
    ap.add_argument("--out-dir", required=True, help="Output sprites directory (e.g. ./mychar/sprites)")
    ap.add_argument("--bg-mode", choices=["white", "chromakey"], default="white")
    ap.add_argument("--threshold", type=int, default=28, help="Background color tolerance (default 28)")
    ap.add_argument("--height", type=int, default=512, help="Normalized frame height in px (default 512)")
    ap.add_argument("--punch-enclosed-white", action="store_true", help="Also punch enclosed pure-white holes inside arm/leg loops (use when character has no pure-white fur/clothes)")
    ap.add_argument("--contact-sheet", default="", help="Optional path to save dark-bg QA contact sheet PNG")
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    main_names = ["walk_0", "walk_1", "walk_2", "walk_3", "idle", "talk_1", "talk_2", "talk_3"]
    print(f"Slicing main sheet: {args.main_sheet}")
    frames = slice_grid(Path(args.main_sheet), 4, 2, main_names, out_dir, args.bg_mode, args.threshold, args.height, punch_holes=args.punch_enclosed_white)

    if args.think_sheet:
        think_names = ["think_0", "think_1", "think_2", "think_3"]
        print(f"Slicing think sheet: {args.think_sheet}")
        frames += slice_grid(Path(args.think_sheet), 2, 2, think_names, out_dir, args.bg_mode, args.threshold, args.height, punch_holes=args.punch_enclosed_white)

    if args.contact_sheet:
        save_contact_sheet(frames, Path(args.contact_sheet))


if __name__ == "__main__":
    main()
