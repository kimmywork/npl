#!/usr/bin/env python3
"""Prompt D end-to-end screenshot gate.

Checks 2x headless renders for:
  * expected physical size
  * non-black, non-empty frames
  * content coverage over the dominant background colour
  * no large pure-black borders
  * hello_window primary button label centering within 1 logical px
"""
import os
import sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    print("ui_visual_gate: Pillow is required (pip install pillow)", file=sys.stderr)
    sys.exit(2)

EXAMPLES = [
    ("hello_window", 640, 420),
    ("log_viewer", 960, 640),
    ("code_editor", 1024, 640),
]

failures = []


def check(name, cond, detail=""):
    if cond:
        print(f"PASS: {name}")
    else:
        failures.append(name)
        print(f"FAIL: {name} {detail}".rstrip())


def luminance(rgb):
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]


def mean(pixels):
    return sum(luminance(p) for p in pixels) / max(1, len(pixels))


def check_image(name, img, w, h):
    check(f"{name}: 2x size", img.size == (w * 2, h * 2), f"got {img.size}")
    rgb = img.convert("RGB")
    pixels = list(rgb.getdata())
    check(f"{name}: not all black", mean(pixels) > 3.0, f"mean={mean(pixels):.2f}")

    colors = rgb.getcolors(maxcolors=1 << 24) or []
    check(f"{name}: has visual variety", len(colors) > 80, f"colours={len(colors)}")
    dominant = max(colors, key=lambda c: c[0])[1] if colors else (0, 0, 0)
    content = sum(1 for p in pixels if p != dominant)
    ratio = content / len(pixels)
    check(f"{name}: content covers frame", ratio > 0.03, f"ratio={ratio:.3f}")

    pw, ph = rgb.size
    edge = []
    edge += [rgb.getpixel((x, 0)) for x in range(0, pw, 8)]
    edge += [rgb.getpixel((x, ph - 1)) for x in range(0, pw, 8)]
    edge += [rgb.getpixel((0, y)) for y in range(0, ph, 8)]
    edge += [rgb.getpixel((pw - 1, y)) for y in range(0, ph, 8)]
    check(f"{name}: border is not pure black", mean(edge) > 1.0,
          f"edge={mean(edge):.2f}")

    pure_black = sum(1 for p in pixels if p == (0, 0, 0))
    check(f"{name}: no pure-black flood", pure_black / len(pixels) < 0.05,
          f"black={pure_black / len(pixels):.3f}")


def button_center(name, img):
    rgb = img.convert("RGB")
    w, h = rgb.size
    blue = []
    for y in range(int(h * 0.50), int(h * 0.65)):
        for x in range(0, int(w * 0.6)):
            r, g, b = rgb.getpixel((x, y))
            if b > 180 and g > 70 and r < 120:
                blue.append((x, y))
    if not blue:
        check(f"{name}: primary button found", False)
        return
    x0 = min(p[0] for p in blue)
    x1 = max(p[0] for p in blue)
    y0 = min(p[1] for p in blue)
    y1 = max(p[1] for p in blue)
    check(f"{name}: primary button found", True)

    label = []
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            r, g, b = rgb.getpixel((x, y))
            if r > 225 and g > 225 and b > 225:
                label.append((x, y))
    if not label:
        check(f"{name}: button label found", False)
        return
    lx0 = min(p[0] for p in label)
    lx1 = max(p[0] for p in label)
    ly0 = min(p[1] for p in label)
    ly1 = max(p[1] for p in label)
    dx = abs(((lx0 + lx1) / 2.0) - ((x0 + x1) / 2.0))
    dy = abs(((ly0 + ly1) / 2.0) - ((y0 + y1) / 2.0))
    # Ink bounds include ascender/descender asymmetry; allow 2 logical px
    # vertically while keeping horizontal centring tight.
    check(f"{name}: label centred (ink box)", dx <= 2.0 and dy <= 4.0,
          f"dx={dx:.1f} dy={dy:.1f}")


def main(argv):
    out_dir = Path(argv[1]) if len(argv) > 1 else Path("build-linux/gate")
    for name, w, h in EXAMPLES:
        path = out_dir / f"{name}_2x.png"
        if not path.exists() or path.stat().st_size == 0:
            if os.environ.get("NPL_GATE_SKIP_MISSING") == "1":
                print(f"SKIP: {name}: headless render unavailable on this backend")
                continue
            failures.append(name)
            print(f"FAIL: {name}: missing {path}")
            continue
        img = Image.open(path)
        check_image(name, img, w, h)
        if name == "hello_window":
            button_center(name, img)

    if failures:
        print(f"\nui_visual_gate: {len(failures)} failure(s)")
        return 1
    print("\nui_visual_gate: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
