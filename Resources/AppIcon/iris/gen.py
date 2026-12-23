#!/usr/bin/env python3
"""Lucid icon v2 concept generator. Usage: gen.py <outdir> [concept ...]
Writes <outdir>/svg/<name>-<level>.svg and <outdir>/png/<name>-<level>.png (1024, transparent). Levels: full, small."""
import math, os, subprocess, sys
from sq import SQ
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
AMBER, CYAN, TEAL, LAV, VIO, PINK = "#FFB547", "#5BE3F5", "#2DD4BF", "#C9B8FF", "#A78BFA", "#F0A6E8"

COMMON = f'''<defs><clipPath id="sq"><path d="{SQ}"/></clipPath>
<linearGradient id="sheen" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity="0.16"/><stop offset="0.4" stop-color="#fff" stop-opacity="0"/></linearGradient>
<linearGradient id="edge" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fff" stop-opacity="0.55"/><stop offset="0.5" stop-color="#fff" stop-opacity="0.05"/><stop offset="1" stop-color="#fff" stop-opacity="0.25"/></linearGradient>
<linearGradient id="vig" x1="0" y1="0" x2="0" y2="1"><stop offset="0.65" stop-color="#000" stop-opacity="0"/><stop offset="1" stop-color="#000" stop-opacity="0.28"/></linearGradient>
<radialGradient id="amberGlow"><stop offset="0" stop-color="#FFE2A8" stop-opacity="0.95"/><stop offset="0.25" stop-color="#FFB547" stop-opacity="0.55"/><stop offset="0.6" stop-color="#FF7A3D" stop-opacity="0.16"/><stop offset="1" stop-color="#FF7A3D" stop-opacity="0"/></radialGradient>
<filter id="b4" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="4"/></filter>
<filter id="b12" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="12"/></filter>
<filter id="b30" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="30"/></filter>
<filter id="b60" x="-80%" y="-80%" width="260%" height="260%"><feGaussianBlur stdDeviation="60"/></filter>
'''
def wrap(defs, bg, body, small):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{COMMON}{defs}</defs>'
            f'<g clip-path="url(#sq)">{bg}{body}<rect width="1024" height="1024" fill="url(#vig)"/><rect width="1024" height="1024" fill="url(#sheen)"/></g>'
            f'<path d="{SQ}" fill="none" stroke="url(#edge)" stroke-width="{5 if small else 3}"/></svg>')

def bgrect(grad_id): return f'<rect width="1024" height="1024" fill="url(#{grad_id})"/>'
def orb(x, y, r, glow=7):
    return (f'<circle cx="{x}" cy="{y}" r="{r*glow}" fill="url(#amberGlow)"/><circle cx="{x}" cy="{y}" r="{r}" fill="#FFC864"/>'
            f'<circle cx="{x-r*.15}" cy="{y-r*.18}" r="{r*.55}" fill="#FFF6E0"/>')
def polar(cx, cy, r, deg): a = math.radians(deg); return cx + r*math.cos(a), cy + r*math.sin(a)
def arc(cx, cy, r, a0, a1):
    x0, y0 = polar(cx, cy, r, a0); x1, y1 = polar(cx, cy, r, a1)
    return f'M{x0:.1f},{y0:.1f} A{r},{r} 0 {1 if a1-a0>180 else 0} 1 {x1:.1f},{y1:.1f}'

# ---------------------------------------------------------------- A  PRISM
def prism(small):
    d = '''<linearGradient id="bg" x1="0.1" y1="0" x2="0.9" y2="1"><stop offset="0" stop-color="#2E2390"/><stop offset="0.5" stop-color="#150F55"/><stop offset="1" stop-color="#070620"/></linearGradient>
<linearGradient id="glass" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fff" stop-opacity="0.62"/><stop offset="0.5" stop-color="#C9B8FF" stop-opacity="0.16"/><stop offset="1" stop-color="#7DF3FF" stop-opacity="0.40"/></linearGradient>
<linearGradient id="beam" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#fff" stop-opacity="0"/><stop offset="1" stop-color="#fff" stop-opacity="1"/></linearGradient>'''
    A, B, C = (490, 235), (270, 615), (710, 615)
    ex, ey = 600, 425                      # exit point on right face
    cols = ["#FF4D8D", "#FF8A3D", "#FFD23F", "#3DDC97", "#22D3EE", "#5B8CFF", "#A78BFA"]
    n = 5 if small else 7
    cols = ["#FF4D8D", "#FFB547", "#3DDC97", "#22D3EE", "#8B7BFF"] if small else cols
    y0, y1 = (150, 880) if small else (180, 840)
    bands = ""
    for i, c in enumerate(cols):
        ya, yb = y0 + (y1-y0)*i/n, y0 + (y1-y0)*(i+1)/n
        bands += f'<polygon points="{ex},{ey} 960,{ya:.0f} 960,{yb:.0f}" fill="{c}"/>'
    body = f'<g filter="url(#b30)" opacity="0.8">{bands}</g><g>{bands}</g>'
    body += f'<polygon points="{ex},{ey} 960,{y0} 960,{y0+(y1-y0)*.05}" fill="#fff" opacity="0"/>'
    bw = 80 if small else 52
    body += f'<polygon points="30,{500} 380,{425-bw/2+6} 380,{425+bw/2+6}" fill="url(#beam)" filter="url(#b12)" opacity="0.8"/>'
    body += f'<polygon points="30,{500} 380,{425-bw/2*.6+6} 380,{425+bw/2*.6+6}" fill="url(#beam)"/>'
    tri = f"M{A[0]},{A[1]} L{C[0]},{C[1]} L{B[0]},{B[1]} Z"
    body += f'<path d="{tri}" fill="#0B0930" opacity="0.5" transform="translate(0 22)" filter="url(#b30)"/>'
    body += f'<path d="{tri}" fill="url(#glass)" stroke="#fff" stroke-opacity="0.9" stroke-width="{18 if small else 7}" stroke-linejoin="round"/>'
    if not small:
        body += f'<path d="M{A[0]},{A[1]+30} L{B[0]+44},{B[1]-26}" stroke="#fff" stroke-opacity="0.7" stroke-width="5" stroke-linecap="round" fill="none"/>'
        body += f'<path d="M{B[0]+50},{B[1]-30} L{C[0]-50},{C[1]-30}" stroke="#9FF3FF" stroke-opacity="0.5" stroke-width="4" stroke-linecap="round" fill="none"/>'
        body += f'<circle cx="{ex}" cy="{ey}" r="26" fill="#fff" opacity="0.9" filter="url(#b12)"/>'
    return wrap(d, bgrect("bg"), body, small)

# ---------------------------------------------------------------- B  IRIS
def iris(small):
    d = '''<radialGradient id="bg" cx="0.5" cy="0.45" r="0.75"><stop offset="0" stop-color="#34279E"/><stop offset="0.55" stop-color="#17115A"/><stop offset="1" stop-color="#06051C"/></radialGradient>
<radialGradient id="pupil" cx="0.4" cy="0.35" r="0.8"><stop offset="0" stop-color="#2B2370"/><stop offset="0.6" stop-color="#0B0930"/><stop offset="1" stop-color="#030212"/></radialGradient>
<radialGradient id="disc" cx="0.5" cy="0.5" r="0.5"><stop offset="0.55" stop-color="#3B2FA8" stop-opacity="0"/><stop offset="1" stop-color="#7C6CFF" stop-opacity="0.45"/></radialGradient>'''
    cx = cy = 512
    R = 318 if not small else 330
    w = 104 if not small else 150
    segs = [(-88, -6, CYAN), (4, 62, "#8B7BFF"), (72, 124, "#FF8AD8"), (134, 186, TEAL), (196, 232, LAV)]
    amber = (240, 262+0, AMBER)
    if small: segs = [(-90, 0, CYAN), (10, 110, "#8B7BFF"), (120, 200, TEAL)]
    body = f'<circle cx="{cx}" cy="{cy}" r="{R+w/2+20}" fill="url(#disc)"/>'
    ring = ""
    for a0, a1, c in segs:
        ring += f'<path d="{arc(cx,cy,R,a0,a1)}" stroke="{c}" stroke-width="{w}" stroke-linecap="round" fill="none"/>'
    hot = (242, 268) if not small else (210, 262)
    hotc = '#FFB547'
    ring += f'<path d="{arc(cx,cy,R,*hot)}" stroke="{hotc}" stroke-width="{w}" stroke-linecap="round" fill="none"/>'
    body += f'<g filter="url(#b30)" opacity="0.7">{ring}</g>' + ring
    if not small:
        # glass highlight on ring: thin white arc on outer top edge
        for a0, a1, c in segs+[(hot[0], hot[1], "#fff")]:
            body += f'<path d="{arc(cx,cy,R-w/2+20,a0+4,a1-4)}" stroke="#fff" stroke-opacity="0.38" stroke-width="7" stroke-linecap="round" fill="none"/>'
            body += f'<path d="{arc(cx,cy,R+w/2-9,a0+8,a1-8)}" stroke="#000" stroke-opacity="0.18" stroke-width="8" stroke-linecap="round" fill="none"/>'
        body += f'<path d="{arc(cx,cy,R+w/2-14,-170,-60)}" stroke="#fff" stroke-opacity="0.65" stroke-width="7" stroke-linecap="round" fill="none"/>'
        body += f'<circle cx="{cx}" cy="{cy}" r="{R-w/2-26}" fill="none" stroke="#fff" stroke-opacity="0.18" stroke-width="3"/>'
    pr = 178 if not small else 150
    body += f'<circle cx="{cx}" cy="{cy+14}" r="{pr+12}" fill="#000" opacity="0.5" filter="url(#b12)"/>'
    body += f'<circle cx="{cx}" cy="{cy}" r="{pr}" fill="url(#pupil)"/>'
    body += f'<circle cx="{cx}" cy="{cy}" r="{pr}" fill="none" stroke="#fff" stroke-opacity="0.3" stroke-width="{3 if not small else 6}"/>'
    # catchlight = the "lucid" spark, amber-white
    body += f'<ellipse cx="{cx-pr*.38}" cy="{cy-pr*.42}" rx="{pr*.30}" ry="{pr*.2}" fill="#fff" opacity="0.92" transform="rotate(-35 {cx-pr*.38} {cy-pr*.42})"/>'
    body += f'<circle cx="{cx+pr*.34}" cy="{cy+pr*.38}" r="{pr*.09}" fill="{AMBER}"/>'
    if not small:
        for (dx, dy, rr, c) in [(-.1, .35, 6, CYAN), (.4, -.05, 5, LAV), (.12, .12, 4, "#fff"), (-.45, .08, 4, TEAL), (.28, .55, 5, PINK)]:
            body += f'<circle cx="{cx+pr*dx}" cy="{cy+pr*dy}" r="{rr*3}" fill="{c}" opacity="0.3" filter="url(#b4)"/><circle cx="{cx+pr*dx}" cy="{cy+pr*dy}" r="{rr}" fill="{c}"/>'
        body += f'<g stroke="#fff" stroke-opacity="0.22" stroke-width="2"><line x1="{cx-pr*.1}" y1="{cy+pr*.35}" x2="{cx+pr*.12}" y2="{cy+pr*.12}"/><line x1="{cx+pr*.12}" y1="{cy+pr*.12}" x2="{cx+pr*.4}" y2="{cy-pr*.05}"/><line x1="{cx+pr*.12}" y1="{cy+pr*.12}" x2="{cx+pr*.34}" y2="{cy+pr*.38}"/><line x1="{cx-pr*.1}" y1="{cy+pr*.35}" x2="{cx-pr*.45}" y2="{cy+pr*.08}"/></g>'
    return wrap(d, bgrect("bg"), body, small)

# ---------------------------------------------------------------- C  DROP
def drop(small):
    d = '''<linearGradient id="bg" x1="0.1" y1="0" x2="0.8" y2="1"><stop offset="0" stop-color="#2FE0F0"/><stop offset="0.38" stop-color="#4A6BF0"/><stop offset="0.75" stop-color="#4B2AC4"/><stop offset="1" stop-color="#26106E"/></linearGradient>
<radialGradient id="dfill" cx="0.38" cy="0.3" r="0.9"><stop offset="0" stop-color="#fff" stop-opacity="0.55"/><stop offset="0.5" stop-color="#CFE9FF" stop-opacity="0.16"/><stop offset="1" stop-color="#1B0F6B" stop-opacity="0.55"/></radialGradient>
<linearGradient id="caustic" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFE2A8" stop-opacity="0"/><stop offset="1" stop-color="#FFC864" stop-opacity="0.95"/></linearGradient>'''
    cx, cy, r = 512, 612, 232 if not small else 250
    T = (512, 170 if not small else 150)
    dd = math.hypot(cx-T[0], cy-T[1]); ang = math.asin(r/dd); base = math.atan2(cy-T[1], cx-T[0])
    def tp(sign):
        th = base + sign*ang; L = math.sqrt(dd*dd-r*r)
        px, py = T[0]+L*math.cos(th), T[1]+L*math.sin(th)
        return px, py
    p1, p2 = tp(-1), tp(+1)
    path = f"M{T[0]},{T[1]} L{p1[0]:.1f},{p1[1]:.1f} A{r},{r} 0 1 1 {p2[0]:.1f},{p2[1]:.1f} Z"
    # smooth tip: use quadratic-ish via round join
    body = f'<path d="{path}" fill="#0A0640" opacity="0.5" transform="translate(0 34)" filter="url(#b30)"/>'
    body += f'<clipPath id="dc"><path d="{path}" stroke-linejoin="round"/></clipPath>'
    body += f'<path d="{path}" fill="url(#dfill)" stroke="#fff" stroke-opacity="0.9" stroke-width="{16 if small else 6}" stroke-linejoin="round"/>'
    body += f'<g clip-path="url(#dc)"><ellipse cx="{cx}" cy="{cy+r*.62}" rx="{r*.85}" ry="{r*.5}" fill="url(#caustic)" filter="url(#b12)" opacity="0.7"/></g>'
    body += orb(cx, cy+30, 62 if not small else 78, 6)
    if not small:
        # inner nodes, tiny constellation
        for (x, y, rr, c) in [(440, 560, 12, CYAN), (590, 540, 9, LAV), (600, 690, 10, TEAL), (430, 680, 8, "#fff")]:
            body += f'<circle cx="{x}" cy="{y}" r="{rr*3}" fill="{c}" opacity="0.25" filter="url(#b4)"/><circle cx="{x}" cy="{y}" r="{rr}" fill="{c}"/>'
        body += f'<path d="M{cx-168},{cy-60} C{cx-176},{cy-170} {cx-110},{cy-250} {cx-40},{cy-330}" stroke="#fff" stroke-width="16" stroke-linecap="round" fill="none" opacity="0.8" filter="url(#b4)"/>'
        body += f'<circle cx="{cx-150}" cy="{cy-40}" r="14" fill="#fff" opacity="0.9"/>'
    else:
        body += f'<path d="M{cx-150},{cy-40} C{cx-160},{cy-150} {cx-100},{cy-230} {cx-40},{cy-290}" stroke="#fff" stroke-width="26" stroke-linecap="round" fill="none" opacity="0.8"/>'
    return wrap(d, bgrect("bg"), body, small)

# ---------------------------------------------------------------- D  GLASS L
def glassL(small):
    d = '''<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#7B3AED"/><stop offset="0.45" stop-color="#3A1C9E"/><stop offset="1" stop-color="#150A4A"/></linearGradient>
<radialGradient id="bgp" cx="0.85" cy="0.95" r="0.6"><stop offset="0" stop-color="#FF4FB5" stop-opacity="0.5"/><stop offset="1" stop-color="#FF4FB5" stop-opacity="0"/></radialGradient>
<linearGradient id="lf" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="0.5" stop-color="#F2ECFF"/><stop offset="1" stop-color="#CDBFFF"/></linearGradient>
<radialGradient id="warm" gradientUnits="userSpaceOnUse" cx="640" cy="600" r="260"><stop offset="0" stop-color="#FFB547" stop-opacity="0.95"/><stop offset="0.5" stop-color="#FF8A5B" stop-opacity="0.45"/><stop offset="1" stop-color="#FF8A5B" stop-opacity="0"/></radialGradient>
<linearGradient id="lo" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity="0"/><stop offset="1" stop-color="#6A3BD8" stop-opacity="0.28"/></linearGradient>'''
    x0, y0, bw = 300, 200, 180 if not small else 200
    xr, yb = 742, 800
    L = f"M{x0},{y0} L{x0+bw},{y0} L{x0+bw},{yb-bw} L{xr},{yb-bw} L{xr},{yb} L{x0},{yb} Z"
    ox, oy, orr = x0+bw+82, yb-bw-78, (74 if not small else 92)
    body = f'<path d="{L}" fill="#09052A" opacity="0.6" transform="translate(0 34)" filter="url(#b30)" stroke="#09052A" stroke-width="44" stroke-linejoin="round"/>'
    # warm light of the orb behind the glass
    body += f'<circle cx="{ox}" cy="{oy}" r="{orr*5}" fill="url(#amberGlow)" opacity="0.85"/>'
    body += f'<clipPath id="lc"><path d="{L}" stroke-linejoin="round"/></clipPath>'
    body += f'<path id="Lp" d="{L}" fill="url(#lf)" stroke="url(#lf)" stroke-width="46" stroke-linejoin="round"/>'
    body += f'<path d="{L}" fill="url(#warm)" stroke="url(#warm)" stroke-width="46" stroke-linejoin="round" style="mix-blend-mode:multiply"/>'
    body += f'<path d="{L}" fill="url(#lo)" stroke="url(#lo)" stroke-width="46" stroke-linejoin="round"/>'
    if not small:
        # bevel: inner light edge (top/left) and inner dark edge (bottom/right)
        body += f'<g clip-path="url(#lc)"><path d="{L}" fill="none" stroke="#fff" stroke-width="30" stroke-opacity="0.55" filter="url(#b12)" transform="translate(16 16)"/>'
        body += f'<path d="{L}" fill="none" stroke="#5B33C8" stroke-width="28" stroke-opacity="0.35" filter="url(#b12)" transform="translate(-14 -14)"/></g>'
        body += f'<path d="M{x0-18},{y0+60} L{x0-18},{yb-40}" stroke="#7DF3FF" stroke-opacity="0.9" stroke-width="5" stroke-linecap="round" filter="url(#b4)"/>'
        body += f'<path d="M{x0+40},{y0-18} L{x0+bw-30},{y0-18}" stroke="#fff" stroke-width="7" stroke-linecap="round" filter="url(#b4)"/>'
        body += f'<path d="M{xr+18},{yb-bw+40} L{xr+18},{yb-30}" stroke="#FF8AD8" stroke-opacity="0.85" stroke-width="5" stroke-linecap="round" filter="url(#b4)"/>'
    body += orb(ox, oy, orr, 4.5)
    return wrap(d, bgrect("bg")+'<rect width="1024" height="1024" fill="url(#bgp)"/>', body, small)

# ---------------------------------------------------------------- E  BEACON
def beacon(small):
    d = '''<linearGradient id="bg" x1="0" y1="1" x2="1" y2="0"><stop offset="0" stop-color="#1B1262"/><stop offset="0.6" stop-color="#0C0A33"/><stop offset="1" stop-color="#050416"/></linearGradient>
<linearGradient id="cone" gradientUnits="userSpaceOnUse" x1="230" y1="800" x2="900" y2="230"><stop offset="0" stop-color="#FFFFFF" stop-opacity="1"/><stop offset="0.4" stop-color="#7DF3FF" stop-opacity="0.75"/><stop offset="1" stop-color="#22D3EE" stop-opacity="0.22"/></linearGradient>'''
    sx, sy = 240, 790
    cone = f'M{sx},{sy} L{960 if small else 940},{180 if small else 330} L{930},{720 if small else 600} Z'
    cone = f'M{sx},{sy} L{950},{150} L{990},{560} Z' if not small else f'M{sx},{sy} L{960},{110} L{1010},{650} Z'
    body = f'<path d="{cone}" fill="url(#cone)" filter="url(#b12)"/><path d="{cone}" fill="url(#cone)" opacity="0.8"/>'
    nodes = [(480, 560, 14, "#fff"), (640, 470, 18, CYAN), (700, 330, 11, LAV), (790, 560, 15, TEAL), (560, 420, 10, "#fff"), (860, 380, 20, "#FFB547"), (760, 250, 9, "#fff")]
    if small: nodes = [(640, 520, 36, "#fff"), (800, 320, 44, "#FFB547"), (820, 600, 34, CYAN)]
    for x, y, r, c in nodes:
        if c == "#FFB547": body += orb(x, y, r, 6); continue
        body += f'<circle cx="{x}" cy="{y}" r="{r*3}" fill="{c}" opacity="0.35" filter="url(#b4)"/><circle cx="{x}" cy="{y}" r="{r}" fill="{c}"/><circle cx="{x-r*.2}" cy="{y-r*.2}" r="{r*.4}" fill="#fff"/>'
    if not small:
        for x, y, r in [(180, 240, 5), (300, 160, 4), (150, 480, 4), (420, 260, 4), (330, 380, 3), (880, 800, 4), (600, 860, 4)]:
            body += f'<circle cx="{x}" cy="{y}" r="{r}" fill="#fff" opacity="0.4"/>'
    sr = 70 if small else 52
    body += f'<circle cx="{sx}" cy="{sy}" r="{sr*3.2}" fill="#9FF3FF" opacity="0.55" filter="url(#b30)"/>'
    body += f'<circle cx="{sx}" cy="{sy}" r="{sr+18}" fill="none" stroke="#fff" stroke-opacity="0.8" stroke-width="{12 if small else 5}"/><circle cx="{sx}" cy="{sy}" r="{sr}" fill="#fff"/>'
    body += f'<circle cx="{sx-sr*.2}" cy="{sy-sr*.2}" r="{sr*.5}" fill="#E8FBFF"/>'
    return wrap(d, bgrect("bg"), body, small)

# ---------------------------------------------------------------- F  LOTUS
def lotus(small):
    d = '''<radialGradient id="bg" cx="0.5" cy="0.5" r="0.8"><stop offset="0" stop-color="#1D7FA0"/><stop offset="0.45" stop-color="#1B2E8A"/><stop offset="1" stop-color="#0A0830"/></radialGradient>
<linearGradient id="pb" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FF7AD0"/><stop offset="1" stop-color="#5B3FE8"/></linearGradient>
<linearGradient id="pf" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#19C8F0"/><stop offset="0.6" stop-color="#8DF0FF"/><stop offset="1" stop-color="#FFFFFF"/></linearGradient>'''
    cx = cy = 512
    petal = "M0,0 C 70,-70 82,-210 0,-300 C -82,-210 -70,-70 0,0 Z"
    nb = 8 if not small else 6
    nf = 8 if not small else 6
    body = ""
    sc = 1.0 if not small else 1.05
    for i in range(nb):
        body += f'<path d="{petal}" transform="translate({cx} {cy}) rotate({i*360/nb}) scale({sc})" fill="url(#pb)" opacity="0.8" stroke="#fff" stroke-opacity="0.5" stroke-width="{3 if not small else 8}"/>'
    body = f'<g filter="url(#b30)" opacity="0.55">{body}</g>' + body
    for i in range(nf):
        body += f'<path d="{petal}" transform="translate({cx} {cy}) rotate({(i+.5)*360/nf}) scale({.66*sc})" fill="url(#pf)" opacity="0.95" stroke="#fff" stroke-opacity="0.9" stroke-width="{4 if not small else 10}"/>'
    body += orb(cx, cy, 58 if not small else 80, 5.5)
    return wrap(d, bgrect("bg"), body, small)

CONCEPTS = {"A-prism": prism, "B-iris": iris, "C-drop": drop, "D-glassL": glassL, "E-beacon": beacon, "F-lotus": lotus}

def render(svgpath, png):
    html = svgpath.replace(".svg", ".html")
    open(html, "w").write('<html><body style="margin:0;background:transparent"><img src="%s" width="1024" height="1024"></body></html>' % os.path.basename(svgpath))
    prof = os.path.join(os.path.dirname(os.path.abspath(svgpath)), ".chrome-profile")
    subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--user-data-dir=" + prof, "--force-device-scale-factor=1",
                    "--default-background-color=00000000", "--window-size=1024,1024", "--screenshot=" + png, "file://" + os.path.abspath(html)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

if __name__ == "__main__":
    out = sys.argv[1]; names = sys.argv[2:] or list(CONCEPTS)
    os.makedirs(out + "/svg", exist_ok=True); os.makedirs(out + "/png", exist_ok=True)
    for n in names:
        for lv in ("full", "small"):
            sp = f"{out}/svg/{n}-{lv}.svg"; open(sp, "w").write(CONCEPTS[n](lv == "small"))
            render(sp, f"{out}/png/{n}-{lv}.png")
    print("ok")
