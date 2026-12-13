#!/usr/bin/env python3
"""BAT custom logo generator: one hand-authored 18-unit shield geometry,
scaled to logo/appicon canvases. Re-running rewrites every SVG in this dir.
No traced SF Symbol paths: all shapes are polygons/circles defined here.
"""

import math
from pathlib import Path

OUT = Path(__file__).parent


def F(v):
    return f"{v:.2f}".rstrip("0").rstrip(".")


def pts_path(pts):
    return "M" + "L".join(f"{F(x)},{F(y)}" for x, y in pts) + "Z"


def circle_path(cx, cy, r):
    return (
        f"M{F(cx - r)},{F(cy)}A{F(r)},{F(r)} 0 1,0 {F(cx + r)},{F(cy)}"
        f"A{F(r)},{F(r)} 0 1,0 {F(cx - r)},{F(cy)}Z"
    )


def rrect_path(x, y, w, h, r):
    return (
        f"M{F(x + r)},{F(y)}H{F(x + w - r)}A{F(r)},{F(r)} 0 0 1 {F(x + w)},{F(y + r)}"
        f"V{F(y + h - r)}A{F(r)},{F(r)} 0 0 1 {F(x + w - r)},{F(y + h)}H{F(x + r)}"
        f"A{F(r)},{F(r)} 0 0 1 {F(x)},{F(y + h - r)}V{F(y + r)}"
        f"A{F(r)},{F(r)} 0 0 1 {F(x + r)},{F(y)}Z"
    )


def xform(pts, s, ox, oy):
    return [(ox + x * s, oy + y * s) for x, y in pts]


# --- Base geometry on an 18x18 grid -------------------------------------------
# Machined-crest shield: flat top, small 45deg shoulder chamfers, long vertical
# sides, straight diagonals to a sharp bottom point. Convex, symmetric.
# BBox x 2.3..15.7 (w 13.4), y 1.2..16.8 (h 15.6).
SHIELD = [
    (3.6, 1.2),
    (14.4, 1.2),
    (15.7, 2.5),
    (15.7, 8.6),
    (9.0, 16.8),
    (2.3, 8.6),
    (2.3, 2.5),
]
OCTAGON = [
    (6.8, 1.6),
    (11.2, 1.6),
    (15.6, 6.0),
    (15.6, 12.0),
    (11.2, 16.4),
    (6.8, 16.4),
    (2.4, 12.0),
    (2.4, 6.0),
]
TRIANGLE = [
    (7.7, 1.8),
    (10.3, 1.8),
    (15.0, 14.6),
    (13.8, 16.2),
    (4.2, 16.2),
    (3.0, 14.6),
]  # truncated apex, chamfered feet


def bang_bar(cx, top, bot):
    return [
        (cx - 0.68, top),
        (cx + 0.68, top),
        (cx + 0.98, top + 0.7),
        (cx + 0.98, bot),
        (cx - 0.98, bot),
        (cx - 0.98, top + 0.7),
    ]


def bang_dot(cx, top, w=1.6, h=1.4):
    hw, c = w / 2, 0.3
    return [
        (cx - hw + c, top),
        (cx + hw - c, top),
        (cx + hw, top + c),
        (cx + hw, top + h - c),
        (cx + hw - c, top + h),
        (cx - hw + c, top + h),
        (cx - hw, top + h - c),
        (cx - hw, top + c),
    ]


# Phone cutout (logo/icon sizes only), in shield-grid units, centred x=9.
PHONE = (6.8, 5.4, 4.4, 7.6, 1.1)  # x, y, w, h, r
SPEAKER = (8.25, 5.94, 1.5, 0.42, 0.21)  # island inside phone hole (top dash)

# Magnifier: bold ring + 45deg handle bar.
LENS_C, LENS_R, LENS_RI = 7.5, 5.6, 3.35
HANDLE = [(9.68, 11.72), (11.72, 9.68), (16.52, 14.48), (14.48, 16.52)]


# --- Slash = ribbon clipped to the (convex) shield ----------------------------
def clip_poly(subject, clip):
    area = sum(
        clip[i][0] * clip[(i + 1) % len(clip)][1]
        - clip[(i + 1) % len(clip)][0] * clip[i][1]
        for i in range(len(clip))
    )
    sgn = 1 if area > 0 else -1

    def inside(p, a, b):
        return (
            sgn * ((b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]))
            >= -1e-9
        )

    def inter(p1, p2, a, b):
        d1 = (b[0] - a[0]) * (p1[1] - a[1]) - (b[1] - a[1]) * (p1[0] - a[0])
        d2 = (b[0] - a[0]) * (p2[1] - a[1]) - (b[1] - a[1]) * (p2[0] - a[0])
        t = d1 / (d1 - d2)
        return (p1[0] + t * (p2[0] - p1[0]), p1[1] + t * (p2[1] - p1[1]))

    out = subject
    for i in range(len(clip)):
        a, b = clip[i], clip[(i + 1) % len(clip)]
        inp, outp = out, []
        for j in range(len(inp)):
            cur, prv = inp[j], inp[j - 1]
            if inside(cur, a, b):
                if not inside(prv, a, b):
                    outp.append(inter(prv, cur, a, b))
                outp.append(cur)
            elif inside(prv, a, b):
                outp.append(inter(prv, cur, a, b))
        out = outp
    return out


DX, DY, HW = 0.64, -0.769, 1.3  # slash axis (NE-SW) + half width
PX, PY = -DY * HW, DX * HW
P1 = (9 - DX * 11, 9 - DY * 11)
P2 = (9 + DX * 11, 9 + DY * 11)
RIBBON = [
    (P1[0] - PX, P1[1] - PY),
    (P1[0] + PX, P1[1] + PY),
    (P2[0] + PX, P2[1] + PY),
    (P2[0] - PX, P2[1] - PY),
]
SLASH = clip_poly(RIBBON, SHIELD)
print("slash polygon:", [(round(x, 2), round(y, 2)) for x, y in SLASH])


def inset_poly(pts, d):
    """Offset a convex polygon inward by d (edge lines shifted, rejoined)."""
    cx = sum(p[0] for p in pts) / len(pts)
    cy = sum(p[1] for p in pts) / len(pts)
    lines = []
    for i in range(len(pts)):
        ax, ay = pts[i]
        bx, by = pts[(i + 1) % len(pts)]
        dx, dy = bx - ax, by - ay
        ln = math.hypot(dx, dy)
        nx, ny = -dy / ln, dx / ln
        if (cx - ax) * nx + (cy - ay) * ny < 0:
            nx, ny = -nx, -ny
        lines.append((nx, ny, nx * ax + ny * ay + d))
    out = []
    for i in range(len(lines)):
        n1x, n1y, c1 = lines[i - 1]
        n2x, n2y, c2 = lines[i]
        det = n1x * n2y - n2x * n1y
        out.append(((c1 * n2y - c2 * n1y) / det, (n1x * c2 - n2x * c1) / det))
    return out


# --- SVG builders ---------------------------------------------------------------
HDR = '<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">'


def menubar(name, body):
    (OUT / name).write_text(HDR.format(w=18, h=18) + body + "</svg>\n")
    print("wrote", name)


menubar("menubar-armed.svg", f'<path d="{pts_path(SHIELD)}" fill="#000000"/>')
# Off: symmetrically inset path so the 1.9-wide stroke's OUTER extent matches
# the armed solid exactly (shared bounding box, per UI-IDENTITY.md SS4).
menubar(
    "menubar-off.svg",
    f'<path d="{pts_path(inset_poly(SHIELD, 0.95))}" fill="none" stroke="#000000" '
    f'stroke-width="1.9" stroke-linejoin="miter"/>',
)
menubar(
    "menubar-snoozed.svg",
    f'<path fill-rule="evenodd" fill="#000000" '
    f'd="{pts_path(SHIELD)}{pts_path(SLASH)}"/>',
)
menubar(
    "menubar-checking.svg",
    f'<path fill-rule="evenodd" fill="#000000" '
    f'd="{circle_path(LENS_C, LENS_C, LENS_R)}{circle_path(LENS_C, LENS_C, LENS_RI)}"/>'
    f'<path d="{pts_path(HANDLE)}" fill="#000000"/>',
)
menubar(
    "menubar-warning.svg",
    f'<path fill-rule="evenodd" fill="#000000" '
    f'd="{pts_path(TRIANGLE)}{pts_path(bang_bar(9, 6.1, 10.2))}{pts_path(bang_dot(9, 12.6))}"/>',
)
menubar(
    "menubar-alarming.svg",
    f'<path fill-rule="evenodd" fill="#000000" '
    f'd="{pts_path(OCTAGON)}{pts_path(bang_bar(9, 5.0, 9.6))}{pts_path(bang_dot(9, 12.0))}"/>',
)


def shield_mark(canvas, shield_h, fill):
    """Shield + phone cutout, scaled from grid, centred on square canvas."""
    xs = [p[0] for p in SHIELD]
    ys = [p[1] for p in SHIELD]
    bw, bh = max(xs) - min(xs), max(ys) - min(ys)
    s = shield_h / bh
    ox = (canvas - bw * s) / 2 - min(xs) * s
    oy = (canvas - shield_h) / 2 - min(ys) * s
    px, py, pw, ph, pr = PHONE
    sx, sy, sw, sh, sr = SPEAKER
    d = (
        pts_path(xform(SHIELD, s, ox, oy))
        + rrect_path(ox + px * s, oy + py * s, pw * s, ph * s, pr * s)
        + rrect_path(ox + sx * s, oy + sy * s, sw * s, sh * s, sr * s)
    )
    return f'<path fill-rule="evenodd" fill="{fill}" d="{d}"/>'


DARK = "#17191c"
(OUT / "bat-logo.svg").write_text(
    HDR.format(w=240, h=240) + shield_mark(240, 200, "currentColor") + "</svg>\n"
)
(OUT / "bat-logo-dark-bg.svg").write_text(
    HDR.format(w=240, h=240)
    + f'<path fill="{DARK}" d="{rrect_path(14, 14, 212, 212, 40)}"/>'
    + shield_mark(240, 168, "#ffffff")
    + "</svg>\n"
)
(OUT / "bat-appicon.svg").write_text(
    HDR.format(w=1024, h=1024)
    + f'<path fill="{DARK}" d="{rrect_path(0, 0, 1024, 1024, 229)}"/>'
    + shield_mark(1024, 660, "#ffffff")
    + "</svg>\n"
)
(OUT / "bat-appicon-transparent.svg").write_text(
    HDR.format(w=1024, h=1024) + shield_mark(1024, 660, DARK) + "</svg>\n"
)
print(
    "wrote bat-logo.svg, bat-logo-dark-bg.svg, bat-appicon.svg, bat-appicon-transparent.svg"
)
