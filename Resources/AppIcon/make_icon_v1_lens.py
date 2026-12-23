#!/usr/bin/env python3
"""Lucid app icon: a glass lens over a process constellation.

Outside the lens the constellation is soft and dim; inside it is magnified, crisp and bright, with one amber
node glowing (the process Lucid explains). Lucid = seeing your Mac clearly.

Three detail levels, each drawn as SVG on the macOS 1024 grid (squircle 824 x 824 at 100,100, continuous corners)
and rendered by headless Chrome (no window), then downscaled with Lanczos:
  full  -> 128 px and up      mid -> 64 px      small -> 16 and 32 px
Usage: make_icon.py <outdir>   writes <outdir>/icon-<level>.svg, <outdir>/AppIcon.iconset/*.png, <outdir>/AppIcon.icns
"""
import math, os, subprocess, sys
from PIL import Image

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
S0, W0, RAD = 100.0, 824.0, 185.4          # squircle origin, size, corner radius (macOS icon grid)


def squircle(x, y, w, h, r):
    """Continuous-corner rounded rect (the iOS/macOS icon curve), as an SVG path."""
    k = [1.52866483, 1.08849323, 0.86840689, 0.66993427, 0.06549600, 0.63149399, 0.07491100,
         0.37282392, 0.16905899, 0.16906013, 0.37282401, 0.07491176, 0.86840701, 1.08849299]
    def TR(a, b): return (x + w - a * r, y + b * r)
    def BR(a, b): return (x + w - b * r, y + h - a * r)
    def BL(a, b): return (x + a * r, y + h - b * r)
    def TL(a, b): return (x + b * r, y + a * r)
    def corner(f):
        # one corner, expressed in the top-right frame and mapped by f
        return [("L", f(1.52866471, 0)),
                ("C", f(1.08849323, 0), f(0.86840689, 0), f(0.66993427, 0.06549600)),
                ("L", f(0.63149399, 0.07491100)),
                ("C", f(0.37282392, 0.16905899), f(0.16906013, 0.37282401), f(0.07491176, 0.63149399)),
                ("C", f(0, 0.86840701), f(0, 1.08849299), f(0, 1.52866483))]
    segs = corner(TR)
    segs += corner(lambda a, b: BR(b, a)) if False else corner(lambda a, b: (x + w - b * r, y + h - a * r))
    segs += corner(lambda a, b: (x + a * r, y + h - b * r))
    segs += corner(lambda a, b: (x + b * r, y + a * r))
    p = "M%.2f,%.2f " % (x + 1.52866483 * r, y)
    for s in segs:
        p += s[0] + " ".join("%.2f,%.2f" % pt for pt in s[1:]) + " "
    return p + "Z"


SQ = squircle(S0, S0, W0, W0, RAD)
C = (512.0, 490.0)

AMBER, CYAN, TEAL, LAV, VIO, PINK, WHITE = "#FFB547", "#5BE3F5", "#2DD4BF", "#C9B8FF", "#A78BFA", "#F0A6E8", "#FFFFFF"

# base field: (x, y, radius, colour)
NODES = {
    "n0": (521, 502, 17, AMBER),
    "n1": (440, 430, 8, CYAN), "n2": (598, 424, 7, LAV), "n3": (606, 566, 9, TEAL), "n4": (446, 590, 7.5, VIO),
    "n5": (536, 360, 4.5, WHITE), "n6": (380, 500, 4.5, CYAN), "n7": (662, 482, 4.5, LAV), "n8": (502, 642, 4, WHITE),
    "o1": (238, 276, 9, LAV), "o2": (330, 172, 5, WHITE), "o3": (792, 236, 8, CYAN), "o4": (852, 468, 6, LAV),
    "o5": (800, 762, 10, PINK), "o6": (640, 848, 6, WHITE), "o7": (420, 842, 8, TEAL), "o8": (222, 700, 9, CYAN),
    "o9": (176, 486, 5, WHITE), "o10": (700, 150, 4.5, LAV),
}
EDGES = ["n0-n1", "n0-n2", "n0-n3", "n0-n4", "n1-n5", "n2-n5", "n1-n6", "n2-n7", "n3-n7", "n4-n8", "n3-n8", "n4-n6",
         "n1-o1", "n2-o3", "n3-o5", "n4-o8", "n8-o7", "n7-o4", "o1-o2", "o3-o10", "o5-o6", "o8-o9", "o7-o6", "n6-o9"]
STARS = [(160, 360, 1.6), (270, 520, 1.3), (300, 620, 1.8), (360, 260, 1.2), (590, 210, 1.5), (880, 340, 1.4),
         (760, 610, 1.6), (860, 620, 1.2), (560, 760, 1.5), (300, 860, 1.3), (720, 900, 1.2), (180, 820, 1.4),
         (470, 140, 1.2), (900, 820, 1.3), (640, 300, 1.1), (420, 300, 1.1), (700, 700, 1.2), (350, 730, 1.1)]


def defs(level):
    d = ["<defs>"]
    d.append('<clipPath id="sq"><path d="%s"/></clipPath>' % SQ)
    d.append('''<linearGradient id="bg" x1="0.1" y1="0" x2="0.9" y2="1">
      <stop offset="0" stop-color="#3B2D97"/><stop offset="0.48" stop-color="#1D1958"/><stop offset="1" stop-color="#0A0922"/></linearGradient>
    <radialGradient id="neb1" cx="290" cy="790" r="460" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#8B5CF6" stop-opacity="0.55"/><stop offset="1" stop-color="#8B5CF6" stop-opacity="0"/></radialGradient>
    <radialGradient id="neb2" cx="820" cy="250" r="380" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#22D3EE" stop-opacity="0.30"/><stop offset="1" stop-color="#22D3EE" stop-opacity="0"/></radialGradient>
    <radialGradient id="neb3" cx="860" cy="880" r="320" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#D946EF" stop-opacity="0.22"/><stop offset="1" stop-color="#D946EF" stop-opacity="0"/></radialGradient>
    <linearGradient id="sheen" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fff" stop-opacity="0.13"/><stop offset="0.42" stop-color="#fff" stop-opacity="0"/></linearGradient>
    <linearGradient id="edge" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#fff" stop-opacity="0.34"/><stop offset="0.5" stop-color="#fff" stop-opacity="0.06"/><stop offset="1" stop-color="#fff" stop-opacity="0.16"/></linearGradient>
    <linearGradient id="rim" x1="0.15" y1="0.1" x2="0.85" y2="0.95">
      <stop offset="0" stop-color="#fff" stop-opacity="1"/><stop offset="0.30" stop-color="#EDE7FF" stop-opacity="0.55"/>
      <stop offset="0.60" stop-color="#C4B5FD" stop-opacity="0.16"/><stop offset="1" stop-color="#BAF3FF" stop-opacity="0.85"/></linearGradient>
    <radialGradient id="lensTint" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="#fff" stop-opacity="0.04"/><stop offset="0.80" stop-color="#0B0930" stop-opacity="0"/><stop offset="0.97" stop-color="#0B0930" stop-opacity="0.38"/><stop offset="1" stop-color="#0B0930" stop-opacity="0.5"/></radialGradient>
    <linearGradient id="chromaA" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#7DF3FF" stop-opacity="0.9"/><stop offset="0.45" stop-color="#7DF3FF" stop-opacity="0"/></linearGradient>
    <linearGradient id="chromaB" x1="1" y1="1" x2="0" y2="0"><stop offset="0" stop-color="#FF8AD8" stop-opacity="0.8"/><stop offset="0.45" stop-color="#FF8AD8" stop-opacity="0"/></linearGradient>
    <linearGradient id="spec" x1="0" y1="0" x2="0.6" y2="0.7">
      <stop offset="0" stop-color="#fff" stop-opacity="0.55"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>
    <radialGradient id="amberGlow"><stop offset="0" stop-color="#FFE2A8" stop-opacity="0.95"/><stop offset="0.25" stop-color="#FFB547" stop-opacity="0.55"/>
      <stop offset="0.6" stop-color="#FF7A3D" stop-opacity="0.16"/><stop offset="1" stop-color="#FF7A3D" stop-opacity="0"/></radialGradient>
    <filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="4.2"/></filter>
    <filter id="shadow" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="20"/></filter>
    <filter id="glint" x="-100%" y="-100%" width="300%" height="300%"><feGaussianBlur stdDeviation="2"/></filter>''')
    for name, col in [("cyan", CYAN), ("teal", TEAL), ("lav", LAV), ("vio", VIO), ("pink", PINK), ("white", WHITE)]:
        d.append('<radialGradient id="g_%s"><stop offset="0" stop-color="%s" stop-opacity="0.75"/><stop offset="0.35" stop-color="%s" stop-opacity="0.22"/>'
                 '<stop offset="1" stop-color="%s" stop-opacity="0"/></radialGradient>' % (name, col, col, col))
    d.append("</defs>")
    return "\n".join(d)


GLOW = {CYAN: "cyan", TEAL: "teal", LAV: "lav", VIO: "vio", PINK: "pink", WHITE: "white"}


def field(level, crisp):
    """The constellation (in base coordinates). crisp=False is the out-of-focus version outside the lens."""
    out = []
    keep = NODES if level == "full" else {k: v for k, v in NODES.items() if k.startswith("n")}
    if level == "full":
        for x, y, r in STARS:
            out.append('<circle cx="%g" cy="%g" r="%g" fill="#fff" opacity="%.2f"/>' % (x, y, r * (1.0 if crisp else 1.6), 0.55 if crisp else 0.4))
    if level != "small":
        for e in EDGES:
            a, b = e.split("-")
            if a not in keep or b not in keep:
                continue
            (x1, y1, *_), (x2, y2, *_) = keep[a], keep[b]
            out.append('<line x1="%g" y1="%g" x2="%g" y2="%g" stroke="#fff" stroke-opacity="%.2f" stroke-width="%.1f" stroke-linecap="round"/>'
                       % (x1, y1, x2, y2, 0.46 if crisp else 0.20, 1.7 if level == "full" else 3.0))
    for k, (x, y, r, col) in keep.items():
        if level == "small" and k not in ("n0", "n1", "n3"):
            continue
        if level == "mid" and k in ("n5", "n6", "n7", "n8"):
            r *= 1.25
        if level == "small":
            r = {"n0": 78, "n1": 36, "n3": 36}[k]
        if col == AMBER:
            out.append('<circle cx="%g" cy="%g" r="%g" fill="url(#amberGlow)"/>' % (x, y, r * (7.5 if level != "small" else 4.2)))
            out.append('<circle cx="%g" cy="%g" r="%g" fill="#FFC864"/>' % (x, y, r))
            out.append('<circle cx="%g" cy="%g" r="%g" fill="#FFF6E0"/>' % (x - r * 0.12, y - r * 0.12, r * 0.52))
        else:
            out.append('<circle cx="%g" cy="%g" r="%g" fill="url(#g_%s)"/>' % (x, y, r * 3.6, GLOW[col]))
            out.append('<circle cx="%g" cy="%g" r="%g" fill="%s"/>' % (x, y, r, col))
            out.append('<circle cx="%g" cy="%g" r="%g" fill="#fff" opacity="0.85"/>' % (x - r * 0.15, y - r * 0.15, r * 0.42))
    g = "\n".join(out)
    return g if crisp else '<g filter="url(#soft)" opacity="0.72">%s</g>' % g


def svg(level):
    R = {"full": 262.0, "mid": 280.0, "small": 300.0}[level]
    m = {"full": 1.30, "mid": 1.22, "small": 1.0}[level]
    rimw = {"full": 9.0, "mid": 20.0, "small": 64.0}[level]
    cx, cy = C
    scale = "translate(%g %g) scale(%g) translate(%g %g)" % (cx, cy, m, -cx, -cy)
    bg = ('<rect x="0" y="0" width="1024" height="1024" fill="url(#bg)"/><rect width="1024" height="1024" fill="url(#neb1)"/>'
          '<rect width="1024" height="1024" fill="url(#neb2)"/><rect width="1024" height="1024" fill="url(#neb3)"/>')
    p = ['<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">', defs(level)]
    p.append('<g clip-path="url(#sq)">')
    p.append(bg)
    # outside world: out of focus, masked out where the lens sits
    p.append('<mask id="outside"><rect width="1024" height="1024" fill="#fff"/><circle cx="%g" cy="%g" r="%g" fill="#000"/></mask>' % (cx, cy, R))
    if level != "small":
        p.append('<g mask="url(#outside)">%s</g>' % field(level, crisp=False))
    # lens drop shadow
    p.append('<circle cx="%g" cy="%g" r="%g" fill="#05041A" opacity="0.55" filter="url(#shadow)" mask="url(#outside)"/>' % (cx, cy + 16, R + 6))
    # inside the lens: the same world, magnified and sharp, a little brighter
    p.append('<clipPath id="lens"><circle cx="%g" cy="%g" r="%g"/></clipPath>' % (cx, cy, R))
    p.append('<g clip-path="url(#lens)"><g transform="%s">%s%s</g>' % (scale, bg, field(level, crisp=True)))
    p.append('<circle cx="%g" cy="%g" r="%g" fill="url(#lensTint)"/></g>' % (cx, cy, R))
    # glass rim
    p.append('<circle cx="%g" cy="%g" r="%g" fill="none" stroke="#06051C" stroke-opacity="0.45" stroke-width="%g"/>' % (cx, cy, R + rimw / 2 + 2.5, 4 if level == "full" else 8))
    p.append('<circle cx="%g" cy="%g" r="%g" fill="none" stroke="url(#rim)" stroke-width="%g"/>' % (cx, cy, R, rimw))
    if level != "small":
        ri = R - rimw / 2 - 2.5
        p.append('<circle cx="%g" cy="%g" r="%g" fill="none" stroke="url(#chromaA)" stroke-width="%g"/>' % (cx, cy, ri, 3 if level == "full" else 5))
        p.append('<circle cx="%g" cy="%g" r="%g" fill="none" stroke="url(#chromaB)" stroke-width="%g"/>' % (cx, cy, ri, 3 if level == "full" else 5))
    # specular crescent (top-left) and two glints
    if level != "small":
        p.append('<mask id="cres"><circle cx="%g" cy="%g" r="%g" fill="#fff"/><circle cx="%g" cy="%g" r="%g" fill="#000"/></mask>'
                 % (cx, cy, R - rimw / 2 - 6, cx + R * 0.13, cy + R * 0.15, R * 0.97))
        p.append('<circle cx="%g" cy="%g" r="%g" fill="url(#spec)" mask="url(#cres)" opacity="0.9"/>' % (cx, cy, R - rimw / 2 - 6))
        a = math.radians(222)
        gx, gy = cx + R * math.cos(a), cy + R * math.sin(a)
        p.append('<ellipse cx="%g" cy="%g" rx="%g" ry="%g" fill="#fff" filter="url(#glint)" transform="rotate(-48 %g %g)"/>' % (gx, gy, rimw * 1.4, rimw * 0.55, gx, gy))
        b = math.radians(42)
        hx, hy = cx + R * math.cos(b), cy + R * math.sin(b)
        p.append('<ellipse cx="%g" cy="%g" rx="%g" ry="%g" fill="#C8F6FF" opacity="0.75" filter="url(#glint)" transform="rotate(-48 %g %g)"/>' % (hx, hy, rimw * 0.9, rimw * 0.4, hx, hy))
    # glass sheen + edge light on the tile
    p.append('<rect width="1024" height="1024" fill="url(#sheen)"/>')
    p.append('</g>')
    p.append('<path d="%s" fill="none" stroke="url(#edge)" stroke-width="%g"/>' % (SQ, 2.5 if level == "full" else 5))
    p.append("</svg>")
    return "\n".join(p)


def render(svgpath, png):
    html = svgpath.replace(".svg", ".html")
    open(html, "w").write('<html><body style="margin:0;background:transparent"><img src="%s" width="1024" height="1024"></body></html>' % os.path.basename(svgpath))
    prof = os.path.join(os.path.dirname(svgpath), ".chrome-profile")
    subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--user-data-dir=" + prof, "--force-device-scale-factor=1",
                    "--default-background-color=00000000", "--window-size=1024,1024", "--screenshot=" + png, "file://" + html],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main(out):
    os.makedirs(out, exist_ok=True)
    big = {}
    for level in ("full", "mid", "small"):
        sp = os.path.join(out, "icon-%s.svg" % level)
        open(sp, "w").write(svg(level))
        png = os.path.join(out, "icon-%s-1024.png" % level)
        render(sp, png)
        big[level] = Image.open(png).convert("RGBA")
    iconset = os.path.join(out, "AppIcon.iconset")
    os.makedirs(iconset, exist_ok=True)
    for name, px in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                     ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]:
        level = "small" if px <= 32 else ("mid" if px <= 64 else "full")
        im = big[level] if px == 1024 else big[level].resize((px, px), Image.LANCZOS)
        im.save(os.path.join(iconset, "icon_%s.png" % name))
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", os.path.join(out, "AppIcon.icns")], check=True)
    print("wrote", os.path.join(out, "AppIcon.icns"))


if __name__ == "__main__":
    main(sys.argv[1])
