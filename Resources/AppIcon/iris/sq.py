S0, W0, RAD = 100.0, 824.0, 185.4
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
