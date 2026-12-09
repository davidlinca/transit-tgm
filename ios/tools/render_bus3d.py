#!/usr/bin/env python3
"""Macheta 3D a autobuzului în stilul Uber (v2, 9 dec seara).

Modelul de acum (acoperiș în culoarea liniei, aer condiționat, parbriz, geamuri, oglinzi, faruri), văzut de o cameră
înclinată FIXĂ (de la sud, ELEV deasupra orizontului) cu lumina fixă din stânga-sus – ca mașinile din Uber.
Față de v1 (52°, 24 de cadre): camera mai sus (56°) (laturile se văd, dar autobuzul arată la fel în orice direcție – David:
„unele apar într-un fel și după ce iau curba se schimbă”), 36 de cadre (din 10 în 10°, rotire fină rămasă ±5°),
autobuz mai lat (×1,3, se vede de departe).

Două seturi (9 dec seara, „cea mai bună metodă pentru 3D”): același model, văzut din unghiul hărții pe care e desenat
  bus3d-*   – harta plată (2D): camera la 56°
  bus3dt-*  – harta înclinată (modul 3D, pitch 55°): camera la 35°, exact ca harta → autobuzul stă „în” oraș
Pentru fiecare direcție, două imagini @3x, decupate simetric în jurul centrului autobuzului:
  …-b-NN@3x.png – tot ce nu ține de culoarea liniei (alb, geamuri, roți, umbră, faruri) + umbrirea zonelor colorate
  …-m-NN@3x.png – silueta autobuzului (alb opac). În aplicație e o imagine „template” (SDF): harta o colorează
                   direct cu culoarea liniei → aceleași imagini pentru toate liniile, fără compunere pe telefon.
Plus conturul REAL al fiecărui cadru (poligon convex, pt) → ios/TransitTGM/Map/BusShapes.swift: ocolirea autobuzelor
lucrează cu forma desenată, nu cu un dreptunghi aproximativ.

    python3 ios/tools/render_bus3d.py   → ios/TransitTGM/BusModel/ + Map/BusShapes.swift
"""
import math, pathlib, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

OUT = pathlib.Path(__file__).resolve().parent.parent / "TransitTGM" / "BusModel"
N = 36                       # direcții
CANVAS_PT = 60               # pânza de lucru (pt); la final se decupează
SS = 4                       # supraeșantionare
PX = CANVAS_PT * 3 * SS
M2PX = 3.3 * 3 * SS          # metri → pixeli (12 m ≈ 40 pt)
SETS = [("bus3d", 56), ("bus3dt", 35)]                  # (prefix, unghiul camerei deasupra orizontului)
ELEV = math.radians(56)
LIGHT = np.array([-0.45, 0.55, 0.70]); LIGHT /= np.linalg.norm(LIGHT)
VIEW = np.array([0, -math.cos(ELEV), math.sin(ELEV)])   # spre cameră (de la sud, de sus)


def set_camera(deg):
    global ELEV, VIEW
    ELEV = math.radians(deg)
    VIEW = np.array([0, -math.cos(ELEV), math.sin(ELEV)])

WHITE = (244, 246, 248); GLASS = (30, 39, 50); DARK = (28, 30, 34); AC = (222, 227, 233); LAMP = (255, 246, 214)


def box(x0, x1, y0, y1, z0, z1, col, tag="", chamfer=0.0, top_tag=None, walls=True, top=True):
    """Prismă cu baza dreptunghiulară (colțurile din față teșite cu `chamfer`), de la z0 la z1."""
    c = chamfer
    foot = [(x0, y0), (x1, y0), (x1, y1 - c), (x1 - c, y1), (x0 + c, y1), (x0, y1 - c)] if c > 0 else \
           [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    bc = ((x0 + x1) / 2, (y0 + y1) / 2)              # centrul cutiei: pereții „privesc” dinspre el în afară
    fs = []
    if walls:
        for i in range(len(foot)):
            a, b = foot[i], foot[(i + 1) % len(foot)]
            fs.append(([(a[0], a[1], z0), (b[0], b[1], z0), (b[0], b[1], z1), (a[0], a[1], z1)], col, tag, bc))
    if top:
        tt = top_tag if top_tag is not None else tag
        fs.append(([(p[0], p[1], z1) for p in foot], None if tt.startswith("color") else col, tt + "top", bc))
    return fs


def model():
    L, W = 12.0, 2.55 * 1.3
    hx, hy = W / 2, L / 2
    F = []
    for yy in (3.7, -3.5):                                                     # roțile
        F += box(-hx + 0.05, hx - 0.05, yy - 0.5, yy + 0.5, 0.0, 0.42, DARK)
    F += box(-hx, hx, -hy, hy, 0.32, 1.05, None, "color", chamfer=0.5, top=False)        # caroseria de jos
    F += box(-hx, hx, -hy, hy, 1.05, 2.40, GLASS, "glass", chamfer=0.5, top=False)       # geamurile (și parbrizul)
    F += box(-hx, hx, -hy, hy, 2.40, 2.80, WHITE, "", chamfer=0.5, top=False)            # banda albă de sus
    F += box(-hx, hx, -hy, hy, 2.80, 2.80, None, "color", chamfer=0.5, walls=False)      # acoperișul (culoarea liniei)
    F += box(-hx + 0.22, hx - 0.22, -hy + 0.3, hy - 0.5, 2.80, 2.92, None, "color", chamfer=0.35)   # bombarea
    F += box(-0.85, 0.85, 1.1, 3.6, 2.92, 3.26, AC)                            # aerul condiționat
    F += box(-0.85, 0.85, -3.8, -2.0, 2.92, 3.20, AC)
    F += box(-1.0, 1.0, hy - 0.02, hy + 0.03, 2.12, 2.36, DARK)                 # semnul cu destinația
    for sx in (-1, 1):                                                         # oglinzile, ieșite în lateral
        x0, x1 = (hx, hx + 0.42) if sx > 0 else (-hx - 0.42, -hx)
        F += box(x0, x1, hy - 0.55, hy - 0.3, 1.55, 2.25, DARK)
        F += box(sx * 0.62 - 0.26, sx * 0.62 + 0.26, hy - 0.02, hy + 0.03, 0.50, 0.72, LAMP)   # farurile
    return F


def render(heading_deg):
    h = math.radians(heading_deg)
    ch, sh = math.cos(h), math.sin(h)

    def world(p):
        x, y, z = p
        return np.array([x * ch + y * sh, -x * sh + y * ch, z])

    def screen(w):
        X, Y, Z = w
        u = X; v = Y * math.sin(ELEV) + Z * math.cos(ELEV)
        # centrul vizual al autobuzului (jumătatea înălțimii) în centrul imaginii
        return (PX / 2 + u * M2PX, PX / 2 - (v - 1.4 * math.cos(ELEV)) * M2PX)

    polys = []
    for verts, col, tag, bc in model():
        Wp = [world(p) for p in verts]
        n = np.cross(Wp[1] - Wp[0], Wp[2] - Wp[0])
        if np.linalg.norm(n) < 1e-9 and len(Wp) > 3:
            n = np.cross(Wp[2] - Wp[0], Wp[3] - Wp[0])
        nn = np.linalg.norm(n)
        if nn < 1e-9:
            continue
        n = n / nn
        cen = sum(Wp) / len(Wp)
        if tag.endswith("top"):
            if n[2] < 0: n = -n
        else:
            c0 = world((bc[0], bc[1], cen[2]))
            if np.dot(n[:2], (cen - c0)[:2]) < 0: n = -n
        if np.dot(n, VIEW) <= 0.02:
            continue
        shade = 0.6 + 0.4 * max(0.0, float(np.dot(n, LIGHT)))
        depth = float(np.dot(cen, VIEW))
        polys.append((depth, [screen(w) for w in Wp], col, tag, shade, Wp))

    # umbra pe sol, moale, spre dreapta-jos (lumina din stânga-sus)
    sh_img = Image.new("L", (PX, PX), 0)
    foot = [world((x, y, 0)) for x, y in [(-1.6, -6.1), (1.6, -6.1), (1.6, 6.1), (-1.6, 6.1)]]
    off = np.array([0.6, -0.6, 0])
    ImageDraw.Draw(sh_img).polygon([screen(p + off) for p in foot], fill=105)
    sh_img = sh_img.filter(ImageFilter.GaussianBlur(0.6 * M2PX))

    # Desen cu z-buffer (fiecare pixel ține fața cea mai apropiată de cameră). Înainte: ordinea după centrul fețelor
    # → aerul condiționat din față era ascuns de acoperiș. Proiecția e ortografică, deci adâncimea pe o față plană e
    # o funcție liniară de (u, v) pe ecran.
    zbuf = np.full((PX, PX), -1e9)
    rgba = np.zeros((PX, PX, 4))
    for _, pts, col, tag, shade, wpts in polys:
        P = np.array(pts); D = np.array([float(np.dot(w, VIEW)) for w in wpts])
        coef, *_ = np.linalg.lstsq(np.c_[P, np.ones(len(P))], D, rcond=None)
        x0, y0 = np.floor(P.min(axis=0)).astype(int); x1, y1 = np.ceil(P.max(axis=0)).astype(int) + 1
        x0, y0 = max(x0, 0), max(y0, 0); x1, y1 = min(x1, PX), min(y1, PX)
        if x1 <= x0 or y1 <= y0:
            continue
        m = Image.new("L", (x1 - x0, y1 - y0), 0)
        ImageDraw.Draw(m).polygon([(u - x0, v - y0) for u, v in pts], fill=255)
        inside = np.asarray(m) > 0
        if not inside.any():
            continue
        yy, xx = np.mgrid[y0:y1, x0:x1]
        d = coef[0] * (xx + 0.5) + coef[1] * (yy + 0.5) + coef[2] + 1e-3
        sub = zbuf[y0:y1, x0:x1]
        win = inside & (d > sub)
        sub[win] = d[win]
        if tag.startswith("color"):
            c = (0.0, 0.0, 0.0, (1 - min(1.0, shade)) * 0.95)               # umbrirea peste culoarea liniei
        else:
            if tag.startswith("glass"):                                     # reflexie ușoară pe geamuri
                c3 = [min(1.0, ch_ * shade / 255 + 22 / 255 * max(0, shade - 0.8) / 0.2) for ch_ in col]
            else:
                c3 = [min(1.0, ch_ * shade / 255) for ch_ in col]
            c = (*c3, 1.0)
        blk = rgba[y0:y1, x0:x1]
        blk[win] = c
    body = zbuf > -1e8
    shadow = np.asarray(sh_img).astype(float) / 255
    out = np.zeros((PX, PX, 4))
    out[..., 3] = np.where(body, rgba[..., 3], shadow)
    out[..., :3] = np.where(body[..., None], rgba[..., :3], 0)
    base = Image.fromarray((out * 255 + 0.5).clip(0, 255).astype(np.uint8), "RGBA")
    sil = Image.fromarray((body * 255).astype(np.uint8), "L")
    mask = Image.merge("RGBA", (sil.point(lambda _: 255),) * 3 + (sil,))
    return down(base), down(mask)


def down(img):
    a = np.asarray(img).astype(np.float32) / 255
    rgb = a[..., :3] * a[..., 3:4]
    pm = np.concatenate([rgb, a[..., 3:4]], axis=2)
    s = PX // SS
    pm = pm.reshape(s, SS, s, SS, 4).mean(axis=(1, 3))
    al = pm[..., 3:4]
    rgb = np.where(al > 0, pm[..., :3] / np.maximum(al, 1e-6), 0)
    out = np.concatenate([rgb, al], axis=2)
    return Image.fromarray((out * 255 + 0.5).clip(0, 255).astype(np.uint8), "RGBA")


def crop_sym(imgs):
    """Decupează la fel toate imaginile unei direcții, simetric în jurul centrului (centrul = punctul de rotire)."""
    s = imgs[0].size[0]
    a = np.zeros((s, s), bool)
    for im in imgs:
        a |= np.asarray(im)[..., 3] > 2
    ys, xs = np.nonzero(a)
    c = s / 2
    hw = int(math.ceil(max(c - xs.min(), xs.max() + 1 - c))) + 1
    hh = int(math.ceil(max(c - ys.min(), ys.max() + 1 - c))) + 1
    hw += (-hw) % 3; hh += (-hh) % 3                           # multiplu de 3 px → dimensiuni întregi în pt la @3x
    box = (int(c - hw), int(c - hh), int(c + hw), int(c + hh))
    return [im.crop(box) for im in imgs]


def hull_pt(mask):
    """Conturul convex al siluetei (pt, față de centrul imaginii; x spre dreapta, y în jos), cel mult ~12 puncte."""
    a = np.asarray(mask)[..., 3] > 127
    ys, xs = np.nonzero(a)
    pts = set()
    for x, y in zip(xs.tolist(), ys.tolist()):
        pts.update([(x, y), (x + 1, y), (x, y + 1), (x + 1, y + 1)])
    pts = sorted(pts)
    def cross(o, p, q): return (p[0] - o[0]) * (q[1] - o[1]) - (p[1] - o[1]) * (q[0] - o[0])
    lower, upper = [], []
    for p in pts:
        while len(lower) >= 2 and cross(lower[-2], lower[-1], p) <= 0: lower.pop()
        lower.append(p)
    for p in reversed(pts):
        while len(upper) >= 2 and cross(upper[-2], upper[-1], p) <= 0: upper.pop()
        upper.append(p)
    h = lower[:-1] + upper[:-1]
    # simplificare: scoatem vârfurile care contează cel mai puțin, dar împingem laturile în afară (conturul rămâne
    # cel puțin cât silueta – pentru ocolire e mai sigur puțin mai mare decât puțin mai mic)
    def area3(a_, b_, c_): return abs(cross(a_, b_, c_)) / 2
    while len(h) > 12:
        k = min(range(len(h)), key=lambda i: area3(h[i - 1], h[i], h[(i + 1) % len(h)]))
        h.pop(k)
    w, hh = mask.size
    cx, cy = w / 2, hh / 2
    # +0,5 px în afară față de centru (compensează simplificarea)
    out = []
    for x, y in h:
        dx, dy = x - cx, y - cy
        d = math.hypot(dx, dy) or 1
        out.append(((dx + 0.5 * dx / d) / 3, (dy + 0.5 * dy / d) / 3))
    return out


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    hulls = {}
    for prefix, deg in SETS:
        set_camera(deg)
        total = 0
        hulls[prefix] = []
        for i in range(N):
            # masca exact cât silueta: harta o desenează ca SDF (prag 75%); lărgită cu 1 px lăsa un contur colorat
            # vizibil pe harta întunecată (verificat pe previzualizare)
            b, m = crop_sym(list(render(i * 360 / N)))
            b.save(OUT / f"{prefix}-b-{i:02d}@3x.png", optimize=True)
            m.save(OUT / f"{prefix}-m-{i:02d}@3x.png", optimize=True)
            hulls[prefix].append(hull_pt(m))
            total += 2 * b.size[0] * b.size[1] * 4
        print("ok", prefix, f"{deg}°", f"memorie decodată ≈ {total / 1e6:.2f} MB")
    swift = OUT.parent / "Map" / "BusShapes.swift"
    def arr(hs):
        return ",\n".join("        [" + ", ".join(f"({x:.1f}, {y:.1f})" for x, y in h) + "]" for h in hs)
    swift.write_text(f"""// GENERAT de ios/tools/render_bus3d.py – nu edita de mână.
// Conturul real (poligon convex) al machetei 3D pentru fiecare din cele {N} direcții, în pt la scara 1, față de centrul
// imaginii (x spre dreapta, y în jos). Ocolirea autobuzelor (Declutter) lucrează cu forma desenată.
enum BusShapes {{
    /// Harta plată (2D), camera la 56°.
    static let flat: [[(Double, Double)]] = [
{arr(hulls["bus3d"])}
    ]
    /// Harta înclinată (modul 3D), camera la 35°.
    static let tilted: [[(Double, Double)]] = [
{arr(hulls["bus3dt"])}
    ]
}}
""")
    print("ok", swift)


if __name__ == "__main__":
    main()
