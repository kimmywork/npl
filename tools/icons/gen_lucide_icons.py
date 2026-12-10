#!/usr/bin/env python3
"""Generate lib/npl/ui/native/ui_lucide_icons.h from selected Lucide SVGs.

Developer tool, not part of the build.  Run from the repository root:

    python3 tools/icons/gen_lucide_icons.py

The generated header stores the 24x24 path command stream consumed by
ui_path.c (same encoding as the Scheme path builder).  Icons are ISC/MIT;
see lib/npl/ui/native/icons/LICENSE.lucide.
"""

import math
import re
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ICON_DIR = ROOT / "lib/npl/ui/native/icons"
OUT = ROOT / "lib/npl/ui/native/ui_lucide_icons.h"

# Icon ids must match the NplUiIconId ids used by draw-icon!.
ICONS = [
    "chevron-left",
    "chevron-right",
    "chevron-up",
    "chevron-down",
    "chevrons-up-down",
    "check",
    "minus",
    "plus",
    "x",
    "search",
    "sliders-horizontal",
    "folder",
    "folder-open",
    "file",
    "file-plus",
    "sun",
    "moon",
    "undo-2",
    "redo-2",
    "save",
    "info",
    "triangle-exclamation-point",
    "circle-exclamation-point",
    "circle-check",
]

NUM = r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?"
TOKEN = re.compile(r"[MmLlHhVvCcSsQqTtAaZz]|" + NUM)


def bits(x):
    return struct.unpack("<I", struct.pack("<f", float(x)))[0]


class Path:
    def __init__(self):
        self.ops = []

    def move(self, x, y):
        self.ops.extend([0, bits(x), bits(y)])

    def line(self, x, y):
        self.ops.extend([1, bits(x), bits(y)])

    def cubic(self, c1x, c1y, c2x, c2y, x, y):
        self.ops.extend([3, bits(c1x), bits(c1y), bits(c2x), bits(c2y),
                         bits(x), bits(y)])

    def close(self):
        self.ops.append(4)

    def arc(self, cx, cy, r, a0, a1):
        self.ops.extend([5, bits(cx), bits(cy), bits(r), bits(a0), bits(a1)])


def arc_to_cubics(x1, y1, rx, ry, phi_deg, large, sweep, x2, y2):
    """Convert one SVG elliptical arc to cubic segments (SVG 1.1 F.6)."""
    if rx == 0.0 or ry == 0.0:
        return [("line", x2, y2)]
    rx, ry = abs(rx), abs(ry)
    phi = math.radians(phi_deg)
    cphi, sphi = math.cos(phi), math.sin(phi)
    dx2, dy2 = (x1 - x2) / 2.0, (y1 - y2) / 2.0
    x1p = cphi * dx2 + sphi * dy2
    y1p = -sphi * dx2 + cphi * dy2
    lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lam > 1.0:
        s = math.sqrt(lam)
        rx *= s
        ry *= s
    num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    coef = math.sqrt(max(0.0, num / den)) if den else 0.0
    if large == sweep:
        coef = -coef
    cxp = coef * rx * y1p / ry
    cyp = -coef * ry * x1p / rx
    cx = cphi * cxp - sphi * cyp + (x1 + x2) / 2.0
    cy = sphi * cxp + cphi * cyp + (y1 + y2) / 2.0

    def angle(ux, uy, vx, vy):
        dot = ux * vx + uy * vy
        cross = ux * vy - uy * vx
        return math.atan2(cross, dot)

    theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    dtheta = angle((x1p - cxp) / rx, (y1p - cyp) / ry,
                   (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if not sweep and dtheta > 0:
        dtheta -= 2 * math.pi
    elif sweep and dtheta < 0:
        dtheta += 2 * math.pi

    segments = max(1, int(math.ceil(abs(dtheta) / (math.pi / 2.0))))
    out = []
    for i in range(segments):
        t0 = theta1 + dtheta * i / segments
        t1 = theta1 + dtheta * (i + 1) / segments
        dt = t1 - t0
        k = 4.0 / 3.0 * math.tan(dt / 4.0)

        def point(t):
            return (cx + rx * math.cos(t) * cphi - ry * math.sin(t) * sphi,
                    cy + rx * math.cos(t) * sphi + ry * math.sin(t) * cphi)

        def deriv(t):
            return (-rx * math.sin(t) * cphi - ry * math.cos(t) * sphi,
                    -rx * math.sin(t) * sphi + ry * math.cos(t) * cphi)

        p0 = point(t0)
        p1 = point(t1)
        d0 = deriv(t0)
        d1 = deriv(t1)
        out.append(("cubic", p0[0] + k * d0[0], p0[1] + k * d0[1],
                    p1[0] - k * d1[0], p1[1] - k * d1[1], p1[0], p1[1]))
    return out


def parse_path(d, path):
    toks = TOKEN.findall(d)
    i = 0
    cur = (0.0, 0.0)
    start = (0.0, 0.0)
    cmd = None
    last_cubic_ctrl = None
    last_quad_ctrl = None

    def nums(count):
        nonlocal i
        vals = [float(toks[i + k]) for k in range(count)]
        i += count
        return vals

    while i < len(toks):
        t = toks[i]
        if t.isalpha():
            cmd = t
            i += 1
            if cmd in "Zz":
                path.close()
                cur = start
                last_cubic_ctrl = None
                last_quad_ctrl = None
                continue
        if cmd is None:
            raise ValueError("path data starts without a command: %r" % d)
        rel = cmd.islower()
        c = cmd.upper()
        ox, oy = cur if rel else (0.0, 0.0)
        if c == "M":
            x, y = nums(2)
            cur = (x + ox, y + oy)
            start = cur
            path.move(*cur)
            cmd = "l" if rel else "L"
            last_cubic_ctrl = last_quad_ctrl = None
        elif c == "L":
            x, y = nums(2)
            cur = (x + ox, y + oy)
            path.line(*cur)
            last_cubic_ctrl = last_quad_ctrl = None
        elif c == "H":
            (x,) = nums(1)
            cur = (x + ox, cur[1])
            path.line(*cur)
            last_cubic_ctrl = last_quad_ctrl = None
        elif c == "V":
            (y,) = nums(1)
            cur = (cur[0], y + oy)
            path.line(*cur)
            last_cubic_ctrl = last_quad_ctrl = None
        elif c == "C":
            c1x, c1y, c2x, c2y, x, y = nums(6)
            c1 = (c1x + ox, c1y + oy)
            c2 = (c2x + ox, c2y + oy)
            cur = (x + ox, y + oy)
            path.cubic(c1[0], c1[1], c2[0], c2[1], cur[0], cur[1])
            last_cubic_ctrl = c2
            last_quad_ctrl = None
        elif c == "S":
            c2x, c2y, x, y = nums(4)
            if last_cubic_ctrl is not None:
                c1 = (2 * cur[0] - last_cubic_ctrl[0],
                      2 * cur[1] - last_cubic_ctrl[1])
            else:
                c1 = cur
            c2 = (c2x + ox, c2y + oy)
            cur = (x + ox, y + oy)
            path.cubic(c1[0], c1[1], c2[0], c2[1], cur[0], cur[1])
            last_cubic_ctrl = c2
            last_quad_ctrl = None
        elif c == "Q":
            c1x, c1y, x, y = nums(4)
            c1 = (c1x + ox, c1y + oy)
            nxt = (x + ox, y + oy)
            c1p = (cur[0] + (c1[0] - cur[0]) * 2.0 / 3.0,
                   cur[1] + (c1[1] - cur[1]) * 2.0 / 3.0)
            c2p = (nxt[0] + (c1[0] - nxt[0]) * 2.0 / 3.0,
                   nxt[1] + (c1[1] - nxt[1]) * 2.0 / 3.0)
            cur = nxt
            path.cubic(c1p[0], c1p[1], c2p[0], c2p[1], cur[0], cur[1])
            last_quad_ctrl = c1
            last_cubic_ctrl = None
        elif c == "T":
            x, y = nums(2)
            if last_quad_ctrl is not None:
                c1 = (2 * cur[0] - last_quad_ctrl[0],
                      2 * cur[1] - last_quad_ctrl[1])
            else:
                c1 = cur
            nxt = (x + ox, y + oy)
            c1p = (cur[0] + (c1[0] - cur[0]) * 2.0 / 3.0,
                   cur[1] + (c1[1] - cur[1]) * 2.0 / 3.0)
            c2p = (nxt[0] + (c1[0] - nxt[0]) * 2.0 / 3.0,
                   nxt[1] + (c1[1] - nxt[1]) * 2.0 / 3.0)
            cur = nxt
            path.cubic(c1p[0], c1p[1], c2p[0], c2p[1], cur[0], cur[1])
            last_quad_ctrl = c1
            last_cubic_ctrl = None
        elif c == "A":
            rx, ry, rot, large, sweep, x, y = nums(7)
            x2 = x + ox
            y2 = y + oy
            for seg in arc_to_cubics(cur[0], cur[1], rx, ry, rot,
                                     int(large), int(sweep), x2, y2):
                if seg[0] == "line":
                    path.line(seg[1], seg[2])
                else:
                    path.cubic(*seg[1:])
            cur = (x2, y2)
            last_cubic_ctrl = last_quad_ctrl = None
        else:
            raise ValueError("unsupported SVG command %r" % cmd)


def parse_svg(text):
    path = Path()

    for m in re.finditer(r"<path\b([^>]*)>", text):
        d = re.search(r'd="([^"]*)"', m.group(1))
        if d:
            parse_path(d.group(1), path)

    for m in re.finditer(r"<circle\b([^>]*)/?>", text):
        attrs = m.group(1)
        cx = float(re.search(r'cx="([^"]*)"', attrs).group(1))
        cy = float(re.search(r'cy="([^"]*)"', attrs).group(1))
        r = float(re.search(r'r="([^"]*)"', attrs).group(1))
        path.move(cx + r, cy)
        path.arc(cx, cy, r, 0.0, 2.0 * math.pi)
        path.close()

    for m in re.finditer(r"<line\b([^>]*)/?>", text):
        attrs = m.group(1)
        x1 = float(re.search(r'x1="([^"]*)"', attrs).group(1))
        y1 = float(re.search(r'y1="([^"]*)"', attrs).group(1))
        x2 = float(re.search(r'x2="([^"]*)"', attrs).group(1))
        y2 = float(re.search(r'y2="([^"]*)"', attrs).group(1))
        path.move(x1, y1)
        path.line(x2, y2)

    for tag in ("polyline", "polygon"):
        for m in re.finditer(r"<" + tag + r"\b([^>]*)/?>", text):
            points = re.search(r'points="([^"]*)"', m.group(1)).group(1)
            vals = [float(v) for v in re.findall(NUM, points)]
            pts = list(zip(vals[0::2], vals[1::2]))
            if pts:
                path.move(*pts[0])
                for p in pts[1:]:
                    path.line(*p)
                if tag == "polygon":
                    path.close()

    for m in re.finditer(r"<rect\b([^>]*)/?>", text):
        a = m.group(1)
        x = float(re.search(r'x="([^"]*)"', a).group(1))
        y = float(re.search(r'y="([^"]*)"', a).group(1))
        w = float(re.search(r'width="([^"]*)"', a).group(1))
        h = float(re.search(r'height="([^"]*)"', a).group(1))
        path.move(x, y)
        path.line(x + w, y)
        path.line(x + w, y + h)
        path.line(x, y + h)
        path.close()

    return path


def main():
    lines = [
        "/* Generated by tools/icons/gen_lucide_icons.py. Do not edit. */",
        "/* Icons: Lucide 1.89.0, ISC/MIT; see icons/LICENSE.lucide. */",
        "#ifndef NPL_UI_LUCIDE_ICONS_H",
        "#define NPL_UI_LUCIDE_ICONS_H",
        "",
        "typedef struct {",
        "    const uint32_t *cmds;",
        "    uint32_t count;",
        "    const char *name;",
        "} NplUiIconPath;",
        "",
    ]
    entries = []
    for idx, name in enumerate(ICONS):
        svg = (ICON_DIR / (name + ".svg")).read_text()
        path = parse_svg(svg)
        if not path.ops:
            raise SystemExit("no geometry parsed for %s" % name)
        vals = ", ".join("0x%08Xu" % v for v in path.ops)
        lines.append("static const uint32_t icon_%d[] = { %s };" % (idx, vals))
        entries.append((idx, len(path.ops), name))
    lines.append("")
    lines.append("static const NplUiIconPath npl_ui_icon_table[] = {")
    for idx, count, name in entries:
        lines.append('    { icon_%d, %du, "%s" },' % (idx, count, name))
    lines.append("};")
    lines.append("#define NPL_UI_ICON_COUNT %d" % len(entries))
    lines.append("")
    lines.append("#endif /* NPL_UI_LUCIDE_ICONS_H */")
    lines.append("")
    OUT.write_text("\n".join(lines))
    print("wrote %s (%d icons)" % (OUT, len(entries)))


if __name__ == "__main__":
    main()
