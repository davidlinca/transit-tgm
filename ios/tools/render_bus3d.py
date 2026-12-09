#!/usr/bin/env python3
"""Randează macheta 3D a autobuzului (ca mașinile din Uber): un model simplu din cutii, văzut de o cameră înclinată
FIXĂ (de la sud, 52° deasupra orizontului), cu lumina fixă din stânga-sus. Pentru fiecare din cele 24 de direcții
(din 15 în 15°) scrie două imagini @3x:
  bus3d-base-NN@3x.png – tot ce nu ține de culoarea liniei (alb, geamuri, roți, umbră) + umbrirea zonelor colorate
  bus3d-mask-NN@3x.png – unde vine culoarea liniei (alb opac)
În aplicație: culoarea liniei se pune pe mască, apoi baza deasupra → o imagine pe (culoare, direcție), o singură dată.

    python3 ios/tools/render_bus3d.py   → ios/TransitTGM/BusModel/
"""
import math, pathlib
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

OUT = pathlib.Path(__file__).resolve().parent.parent / "TransitTGM" / "BusModel"
PT = 56            # mărimea imaginii (pt); @3x = 168 px
SS = 4             # supraeșantionare pentru margini netede
PX = PT * 3 * SS
M2PX = 3.55 * 3 * SS   # metri → pixeli (autobuzul de 12 m ≈ 43 pt)
ELEV = math.radians(52)
LIGHT = np.array([-0.45, 0.55, 0.70]); LIGHT /= np.linalg.norm(LIGHT)
VIEW = np.array([0, -math.cos(ELEV), math.sin(ELEV)])   # spre cameră (de la sud, de sus)

WHITE = (244, 246, 248); GLASS = (28, 36, 46); DARK = (30, 32, 36); ROOF = (236, 239, 242); AC = (214, 219, 225)

def box(x0, x1, y0, y1, z0, z1, col, tag="", chamfer=0.0, top_tag=None):
    """Prismă cu baza dreptunghiulară (colțurile din față teșite cu `chamfer`), de la z0 la z1."""
    c = chamfer
    foot = [(x0, y0), (x1, y0), (x1, y1 - c), (x1 - c, y1), (x0 + c, y1), (x0, y1 - c)] if c > 0 else \
           [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    fs = []
    n = len(foot)
    for i in range(n):            # pereții
        a, b = foot[i], foot[(i + 1) % n]
        fs.append(([(a[0], a[1], z0), (b[0], b[1], z0), (b[0], b[1], z1), (a[0], a[1], z1)], col, tag))
    tt = top_tag if top_tag is not None else tag
    fs.append(([(p[0], p[1], z1) for p in foot], None if tt.startswith("color") else col, tt + "top"))   # capacul
    return fs

def model():
    L, W = 12.0, 2.55
    hx, hy = W / 2, L / 2
    F = []
    # roțile (se văd sub caroserie)
    for yy in (3.6, -3.4):
        F += box(-hx + 0.05, hx - 0.05, yy - 0.5, yy + 0.5, 0.0, 0.42, DARK)
    # caroseria de jos – în culoarea liniei
    F += [f for f in box(-hx, hx, -hy, hy, 0.32, 1.10, None, "color", chamfer=0.45) if not f[2].endswith("top")]
    # banda de geamuri (parbrizul coboară mai jos în față)
    F += [f for f in box(-hx, hx, -hy, hy, 1.10, 2.55, GLASS, "glass", chamfer=0.45) if not f[2].endswith("top")]
    # partea de sus a caroseriei albă; ACOPERIȘUL în culoarea liniei (se vede de departe, ca macheta 2D)
    F += box(-hx, hx, -hy, hy, 2.55, 2.95, WHITE, "", chamfer=0.45, top_tag="color")
    # banda colorată de sub acoperiș (doar o linie subțire, pe lateral)
    F += [f for f in box(-hx - 0.01, hx + 0.01, -hy + 0.6, hy - 0.8, 2.55, 2.68, None, "color") if not f[2].endswith("top")]
    # aerul condiționat pe acoperiș
    F += box(-0.8, 0.8, 1.2, 3.6, 2.95, 3.28, AC)
    F += box(-0.8, 0.8, -3.7, -1.9, 2.95, 3.22, AC)
    # semnul cu destinația, deasupra parbrizului (negru)
    F += box(-0.9, 0.9, hy - 0.08, hy + 0.0, 2.30, 2.52, DARK)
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
        return (PX / 2 + u * M2PX, PX / 2 - v * M2PX + 0.9 * M2PX)
    polys = []
    for verts, col, tag in model():
        W = [world(p) for p in verts]
        n = np.cross(W[1] - W[0], W[2] - W[0])
        if np.linalg.norm(n) < 1e-9 and len(W) > 3: n = np.cross(W[2] - W[0], W[3] - W[0])
        nn = np.linalg.norm(n)
        if nn < 1e-9: continue
        n = n / nn
        # orientăm normala spre exterior: capacele în sus; pereții după poziție
        cen = sum(W) / len(W)
        if tag.endswith("top"):
            if n[2] < 0: n = -n
        else:
            if np.dot(n, cen - np.array([0, 0, cen[2]])) < 0 and abs(n[2]) < 0.9: n = -n
        if np.dot(n, VIEW) <= 0.02: continue                   # fața nu se vede
        shade = 0.62 + 0.38 * max(0.0, float(np.dot(n, LIGHT)))
        depth = float(np.dot(cen, VIEW))                        # mai mare = mai aproape de cameră
        polys.append((depth, [screen(w) for w in W], col, tag, shade))
    polys.sort(key=lambda p: p[0])
    base = Image.new("RGBA", (PX, PX), (0, 0, 0, 0))
    mask = Image.new("RGBA", (PX, PX), (0, 0, 0, 0))
    # umbra pe sol (moale), sub autobuz, deplasată de la lumină
    sh_img = Image.new("L", (PX, PX), 0)
    foot = [world((x, y, 0)) for x, y in [(-1.4, -6.2), (1.4, -6.2), (1.4, 6.2), (-1.4, 6.2)]]
    off = np.array([0.55, -0.55, 0])
    ImageDraw.Draw(sh_img).polygon([screen(p + off) for p in foot], fill=110)
    sh_img = sh_img.filter(ImageFilter.GaussianBlur(0.55 * M2PX))
    base.putalpha(sh_img)
    bd, md = ImageDraw.Draw(base), ImageDraw.Draw(mask)
    for _, pts, col, tag, shade in polys:
        if tag.startswith("color"):
            a = int(round(255 * (1 - min(1.0, shade)) * 0.9))
            bd.polygon(pts, fill=(0, 0, 0, a))            # umbrirea peste culoarea liniei
            md.polygon(pts, fill=(255, 255, 255, 255))
        else:
            c = tuple(int(min(255, ch_ * shade)) for ch_ in col)
            if tag.startswith("glass"):                     # reflexie ușoară pe geamuri
                c = tuple(int(min(255, ch_ * shade + 18 * max(0, shade - 0.8) / 0.2)) for ch_ in col)
            bd.polygon(pts, fill=c + (255,))
            md.polygon(pts, fill=(0, 0, 0, 0))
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

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for i in range(24):
        b, m = render(i * 15)
        b.save(OUT / f"bus3d-base-{i:02d}@3x.png", optimize=True)
        m.save(OUT / f"bus3d-mask-{i:02d}@3x.png", optimize=True)
    print("ok", OUT)

if __name__ == "__main__":
    main()
