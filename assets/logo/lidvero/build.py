#!/usr/bin/env python3
"""LIDVERO production generator.
Geometry: ChatGPT Round 3 spec (reply3-main.txt) on 18x18 grid, y-down.
Production adjustments (documented in DESIGN.md):
 - armed/checking/warning/alarming use the exact union polygon of lid+hinge+base
   (computed intersections I1=(3.283,7.5), I2=(5.5,9.093))
 - checking lid translated (-1.0,+0.4) so it does not touch the 18px canvas edge
 - off = stroked union outline (1.5u) — a hollow 3u slab is geometrically impossible
 - snoozed = armed union with diagonal slash band knocked out (evenodd hole)
 - app-icon hinge accent drawn UNDER lid/base so gold shows only as the hinge pillar
"""

import math, os, subprocess, pathlib

OUT = pathlib.Path(
    "/private/var/folders/1f/fqjmn9zs5hj3b68kkg0bxyvc0000gn/T/opencode/lidvero-logo"
)
SVG = OUT / "svg"
SVG.mkdir(exist_ok=True)
MB = SVG / "menubar"
MB.mkdir(exist_ok=True)

# --- master parts (18-grid) ---
LID = [(3.00, 6.80), (14.10, 2.30), (15.25, 5.14), (4.15, 9.64)]
BASE = [(3.00, 12.50), (15.00, 12.50), (15.00, 15.50), (3.00, 15.50)]
HINGE = [(2.50, 7.50), (5.50, 7.50), (5.50, 13.50), (2.50, 13.50)]
# checking lid: ChatGPT C1..C4 translated (-1.0,+0.4) for canvas margin
CLID = [(7.50, 5.00), (15.83, 1.63), (16.98, 4.47), (8.65, 8.97)]
TAB = [
    (12.00, 9.50),
    (15.00, 9.50),
    (15.00, 12.50),
    (12.00, 12.50),
]  # warning, joins base
XBASE = [
    (0.50, 12.50),
    (17.50, 12.50),
    (17.50, 17.50),
    (0.50, 17.50),
]  # alarming expanded base
SLASH = [
    (2.00, 2.00),
    (4.12, 0.50),
    (17.00, 14.50),
    (14.88, 16.00),
]  # snoozed knockout band


def P(pts):
    return "M" + " L".join(f"{x:.3f},{y:.3f}" for x, y in pts) + " Z"


def poly(pts, fill, extra=""):
    return f'<path d="{P(pts)}" fill="{fill}" {extra}/>'


# union polygons (lid+hinge+base merged, computed intersections)
I1 = (3.283, 7.50)
I2 = (5.50, 9.093)
ARMED = [
    (2.5, 7.5),
    I1,
    LID[0],
    LID[1],
    LID[2],
    I2,
    (5.5, 12.5),
    (15, 12.5),
    (15, 15.5),
    (3, 15.5),
    (3, 13.5),
    (2.5, 13.5),
]
WARNING = [
    (2.5, 7.5),
    I1,
    LID[0],
    LID[1],
    LID[2],
    I2,
    (5.5, 12.5),
    (12, 12.5),
    (12, 9.5),
    (15, 9.5),
    (15, 15.5),
    (3, 15.5),
    (3, 13.5),
    (2.5, 13.5),
]
ALARMING = [
    (2.5, 7.5),
    I1,
    LID[0],
    LID[1],
    LID[2],
    I2,
    (5.5, 12.5),
    (17.5, 12.5),
    (17.5, 17.5),
    (0.5, 17.5),
    (0.5, 12.5),
    (2.5, 12.5),
]
# checking: hinge+base union (no lid) + detached lid
CHK_CORE = [
    (2.5, 7.5),
    (5.5, 7.5),
    (5.5, 12.5),
    (15, 12.5),
    (15, 15.5),
    (3, 15.5),
    (3, 13.5),
    (2.5, 13.5),
]


def menubar_svg(name, inner):
    s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 18" width="18" height="18"><title>Lidvero menu-bar — {name}</title>{inner}</svg>\n'
    (MB / f"{name}.svg").write_text(s)


menubar_svg("armed", poly(ARMED, "#000000"))

# OFF (production iteration 2, after 18px render proof): the Round-3 broken-perimeter
# stroke rendered as mush at 18px (hollow slit <1.5px, ink 52% > armed). Replaced by
# lightweight filled slabs: same construction, 2.0u instead of 3.0u thickness (SF-style
# outline-vs-fill weight difference), clean at 18px.
LID2 = [(3.20, 7.29), (14.30, 2.79), (15.05, 4.65), (3.95, 9.15)]
BASE2 = [(3.0, 13.0), (15.0, 13.0), (15.0, 15.0), (3.0, 15.0)]
HINGE2 = [(2.75, 7.75), (4.75, 7.75), (4.75, 13.25), (2.75, 13.25)]
menubar_svg(
    "off",
    poly(LID2, "#000000") + poly(BASE2, "#000000") + poly(HINGE2, "#000000"),
)


# SNOOZED (production iteration 2): evenodd knockout left solid slash tails outside the
# glyph (rendered as a scribble). True boolean slice instead: component polygons minus
# the slash band, via convex half-plane clipping (same-colour overlaps render opaque).
def _clip_half(poly_pts, a, b, keep_sign):
    def side(p):
        return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])

    def inside(p):
        return side(p) * keep_sign >= -1e-9

    def inter(p1, p2):
        s1, s2 = side(p1), side(p2)
        t = s1 / (s1 - s2) if (s1 - s2) else 0.0
        return (p1[0] + t * (p2[0] - p1[0]), p1[1] + t * (p2[1] - p1[1]))

    out = []
    if not poly_pts:
        return out
    prev, prev_in = poly_pts[-1], inside(poly_pts[-1])
    for cur in poly_pts:
        cur_in = inside(cur)
        if cur_in:
            if not prev_in:
                out.append(inter(prev, cur))
            out.append(cur)
        elif prev_in:
            out.append(inter(prev, cur))
        prev, prev_in = cur, cur_in
    return out


# Snoozed band re-aimed (iteration 2): ChatGPT's band missed the hinge and barely
# nicked the base, so at 18px it read as "broken lid" ~= checking. This band passes
# through the hinge centre (4,10.5) at the same 40deg slope / 2.6u width, slicing
# lid + hinge + base in one continuous diagonal.
SLASH2 = [(-2.83, 6.50), (13.67, 20.20), (15.33, 18.20), (-1.17, 4.50)]


def _minus_band(comp):
    cx = sum(p[0] for p in SLASH2) / 4.0
    cy = sum(p[1] for p in SLASH2) / 4.0
    pieces = []
    for i in range(4):
        a, b = SLASH2[i], SLASH2[(i + 1) % 4]
        s = (b[0] - a[0]) * (cy - a[1]) - (b[1] - a[1]) * (cx - a[0])
        piece = _clip_half(comp, a, b, -1 if s > 0 else 1)  # keep OUTSIDE this edge
        if len(piece) >= 3:
            pieces.append(piece)
    return pieces


snoozed_inner = "".join(
    poly(piece, "#000000") for comp in (LID, HINGE, BASE) for piece in _minus_band(comp)
)
menubar_svg("snoozed", snoozed_inner)
menubar_svg("checking", poly(CHK_CORE, "#000000") + poly(CLID, "#000000"))
menubar_svg("warning", poly(WARNING, "#000000"))
menubar_svg("alarming", poly(ALARMING, "#000000"))


# --- coloured mark group (18-grid coords, to be transformed) ---
def mark_group(primary, accent):
    # hinge first (accent), then base, then lid: gold shows only as hinge pillar in the channel
    return poly(HINGE, accent) + poly(BASE, primary) + poly(LID, primary)


def squircle(rx=230):
    return f'<rect x="0" y="0" width="1024" height="1024" rx="{rx}" fill="#171D25"/>'


def squircle_light():
    return f'<rect x="0" y="0" width="1024" height="1024" rx="230" fill="#E9ECEB"/>'


# app icons: mark bbox x2.5..15.25 y2.3..15.5 ; scale 48 -> centred at 512
def appicon(name, bg, primary, accent):
    inner = (
        bg
        + f'<g transform="translate(86,84) scale(48)">{mark_group(primary, accent)}</g>'
    )
    s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><title>{name}</title>{inner}</svg>\n'
    (SVG / name).write_text(s)


appicon("app-icon-dark.svg", squircle(), "#F2F3F0", "#D5A65B")
appicon("app-icon-light.svg", squircle_light(), "#202830", "#B77E32")
appicon("app-icon-transparent.svg", "", "#171D25", "#B77E32")

# mark-only (transparent, dark) 1024
s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><title>Lidvero mark (transparent)</title><g transform="translate(86,84) scale(48)">{mark_group("#171D25", "#B77E32")}</g></svg>\n'
(SVG / "mark-transparent.svg").write_text(s)
s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><title>Lidvero mark (transparent, light)</title><g transform="translate(86,84) scale(48)">{mark_group("#F2F3F0", "#D5A65B")}</g></svg>\n'
(SVG / "mark-transparent-light.svg").write_text(s)

FONT = '"Manrope","Inter","SF Pro Display","Helvetica Neue",Arial,sans-serif'


def lockup_h(name, primary, accent, textfill):
    # canvas 1240x360; mark scale 16 (288 wide) at left, wordmark right
    inner = (
        f'<g transform="translate(24,36) scale(16)">{mark_group(primary, accent)}</g>'
        f'<text x="352" y="228" font-family={FONT!r} font-size="132" font-weight="600" letter-spacing="-2.6" fill="{textfill}">Lidvero</text>'
    )
    s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1240 360" width="1240" height="360"><title>{name}</title>{inner}</svg>\n'
    (SVG / name).write_text(s)


def lockup_v(name, primary, accent, textfill):
    inner = (
        f'<g transform="translate(256,40) scale(16)">{mark_group(primary, accent)}</g>'
        f'<text x="400" y="470" text-anchor="middle" font-family={FONT!r} font-size="120" font-weight="600" letter-spacing="-2.4" fill="{textfill}">Lidvero</text>'
    )
    s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 560" width="800" height="560"><title>{name}</title>{inner}</svg>\n'
    (SVG / name).write_text(s)


lockup_h(
    "logo-horizontal-light.svg", "#F2F3F0", "#D5A65B", "#F2F3F0"
)  # for dark backgrounds
lockup_h(
    "logo-horizontal-dark.svg", "#202830", "#B77E32", "#202830"
)  # for light backgrounds
lockup_v("logo-stacked-light.svg", "#F2F3F0", "#D5A65B", "#F2F3F0")
lockup_v("logo-stacked-dark.svg", "#202830", "#B77E32", "#202830")

print("SVGs written:", sorted(p.name for p in SVG.rglob("*.svg")))
# sanity: lid angle + thicknesses
ang = math.degrees(math.atan2(6.80 - 2.30, 14.10 - 3.00))
print(f"lid angle {ang:.2f} deg")
# perpendicular gap lid-bottom -> base-top at x=12
y_lidbot_12 = 9.64 - (4.50 / 11.10) * (12 - 4.15)
print(
    f"channel vertical at x12: {12.5 - y_lidbot_12:.2f} u; warning tab gap {9.5 - y_lidbot_12:.2f} u"
)

# --- renders ---
REN = OUT / "renders"
REN.mkdir(exist_ok=True)


def rsvg(src, dst, w=None, h=None):
    cmd = ["rsvg-convert", str(src), "-o", str(dst)]
    if w:
        cmd += ["-w", str(w)]
    if h:
        cmd += ["-h", str(h)]
    subprocess.run(cmd, check=True)


for n in [
    "app-icon-dark",
    "app-icon-light",
    "app-icon-transparent",
    "mark-transparent",
    "mark-transparent-light",
]:
    rsvg(SVG / f"{n}.svg", REN / f"{n}-1024.png", w=1024)
for n in [
    "logo-horizontal-light",
    "logo-horizontal-dark",
    "logo-stacked-light",
    "logo-stacked-dark",
]:
    rsvg(SVG / f"{n}.svg", REN / f"{n}-512.png", w=512)
MBR = REN / "menubar"
MBR.mkdir(exist_ok=True)
for st in ["armed", "off", "snoozed", "checking", "warning", "alarming"]:
    for sz in [18, 36, 54, 128]:
        rsvg(MB / f"{st}.svg", MBR / f"{st}-{sz}.png", w=sz, h=sz)
print("renders done")
