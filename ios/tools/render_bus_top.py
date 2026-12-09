#!/usr/bin/env python3
"""Macheta autobuzului văzută de sus – UN SINGUR model (9 dec seara, cererea lui David: „un singur tip de autobuz”;
cele 24 de cadre din render_bus3d.py se schimbau vizibil la fiecare curbă).

Arată 3D (acoperiș rotunjit, parbriz, geamuri laterale pe muchii, aer condiționat ridicat, umbră moale), dar lumina
vine de SUS și e simetrică, deci imaginea se poate roti în orice direcție și arată la fel. Desenat ca un „câmp de
înălțimi”: din înălțime calculăm normala fiecărui pixel și umbrirea.

Scrie două imagini @3x (18 × 46 pt; autobuzul are 40 pt lungime la scara 1, cu fața în SUS = spre nord):
  bus-top-base@3x.png – umbra, geamurile, aerul condiționat + umbrirea și luminile de deasupra culorii liniei
  bus-top-mask@3x.png – unde vine culoarea liniei
În aplicație: culoarea liniei pe mască, apoi baza deasupra → o imagine pe culoare (12 culori ≈ 0,3 MB în total).

    python3 ios/tools/render_bus_top.py   → ios/TransitTGM/BusModel/
"""
import pathlib
import numpy as np
from PIL import Image

OUT = pathlib.Path(__file__).resolve().parent.parent / "TransitTGM" / "BusModel"
W_PT, H_PT = 18, 46
SS = 4                               # supraeșantionare
S = 3 * SS                           # pixeli pe punct (@3x × SS)
PT_PER_M = 40 / 12.0                 # 12 m → 40 pt
LEN = 12.0
WID = 2.55 * 1.4                     # mai lat decât în realitate (×1,4): se vede și de departe (ca macheta 2D veche)

GLASS = np.array([34, 46, 60], float) / 255
AC = np.array([226, 230, 235], float) / 255


def rounded_rect_sdf(x, y, hx, hy, r_front, r_back):
    """Distanța semnată (negativă înăuntru) la un dreptunghi cu colțuri rotunjite (fața în +y)."""
    r = np.where(y > 0, r_front, r_back)
    qx = np.abs(x) - (hx - r)
    qy = np.abs(y) - (hy - r)
    out = np.hypot(np.maximum(qx, 0), np.maximum(qy, 0))
    inside = np.minimum(np.maximum(qx, qy), 0)
    return out + inside - r


def bevel(d, b, height):
    """Profil rotunjit pe o lățime `b` de la margine: 0 la margine, `height` la interior."""
    t = np.clip(-d / b, 0, 1)
    return height * np.sqrt(1 - (1 - t) ** 2)


def render():
    w, h = W_PT * S, H_PT * S
    ys, xs = np.mgrid[0:h, 0:w].astype(np.float64)
    m_per_px = 1 / (PT_PER_M * S)
    x = (xs + 0.5 - w / 2) * m_per_px
    y = (h / 2 - (ys + 0.5)) * m_per_px                  # fața autobuzului în sus

    hx, hy = WID / 2, LEN / 2
    d_body = rounded_rect_sdf(x, y, hx, hy, 0.85, 0.45)
    body = d_body < 0
    height = bevel(d_body, 0.85, 0.7)                     # acoperișul: muchii rotunjite pe 0,85 m (bombat)

    # aerul condiționat: două cutii rotunjite ridicate pe acoperiș
    ac_mask = np.zeros_like(body)
    ac_h = np.zeros_like(height)
    for cy, ly in ((1.9, 2.4), (-2.9, 1.8)):
        d = rounded_rect_sdf(x, y - cy, 0.62 * 1.25, ly / 2, 0.25, 0.25)
        ac_mask |= d < 0
        ac_h = np.maximum(ac_h, bevel(d, 0.16, 0.38))
    height = height + ac_h

    # normale din înălțime → lumina de sus (simetrică) + umbră ambientală lângă aerul condiționat
    gy, gx = np.gradient(height, m_per_px)
    gy = -gy                                             # rândurile cresc în jos, y în sus
    nz = 1 / np.sqrt(1 + gx ** 2 + gy ** 2)
    diffuse = (0.40 + 0.60 * nz ** 1.4) * (1 - 0.16 * np.clip(np.abs(x) / hx, 0, 1) ** 2)
    # o linie de lumină pe unde muchia rotunjită devine plată (luciu simetric)
    rim = np.exp(-(((-d_body) - 0.42) / 0.1) ** 2) * 0.28 * body
    # umbră ambientală pe acoperiș în jurul aerului condiționat
    ao = np.zeros_like(height)
    for cy, ly in ((1.9, 2.4), (-2.9, 1.8)):
        d = rounded_rect_sdf(x, y - cy, 0.62 * 1.25, ly / 2, 0.25, 0.25)
        ao = np.maximum(ao, np.exp(-np.maximum(d, 0) / 0.26) * (d >= 0) * 0.42)

    # zonele: parbrizul (față), geamul din spate, geamurile laterale (pe muchii)
    inner = -d_body                                      # distanța de la margine spre interior (m)
    windshield = body & (y > hy - 1.05)
    rear = body & (y < -hy + 0.38)
    side = body & (inner < 0.24) & (y > -hy + 0.6) & (y < hy - 1.1) & ~windshield
    glass = (windshield | rear | side) & ~ac_mask
    colored = body & ~glass & ~ac_mask

    # oglinzile retrovizoare, ieșite în lateral lângă parbriz (arată imediat încotro merge autobuzul)
    mirrors = np.zeros_like(body)
    for sx in (-1, 1):
        dm = rounded_rect_sdf(x - sx * (hx + 0.16), y - (hy - 0.55), 0.2, 0.17, 0.12, 0.12)
        mirrors |= dm < 0

    # baza: RGBA (premultiplicat la final)
    rgb = np.zeros((h, w, 3))
    alpha = np.zeros((h, w))

    # umbra moale sub autobuz, centrată (fără direcție → la fel în orice rotire)
    d_sh = rounded_rect_sdf(x, y, hx + 0.2, hy + 0.2, 1.0, 0.6)
    shadow = np.clip(1 - (d_sh + 0.35) / 0.9, 0, 1) ** 2 * 0.42
    alpha = np.maximum(alpha, shadow * ~body)

    rgb[mirrors & ~body] = GLASS * 0.8
    alpha[mirrors & ~body] = 1

    # geamurile: întunecate, cu o dungă de reflexie orizontală pe parbriz (simetrică)
    g = GLASS[None, None, :] * diffuse[..., None]
    streak = np.exp(-((y - (hy - 0.55)) / 0.16) ** 2) * 0.22 * windshield
    g = g + streak[..., None]
    rgb[glass] = g[glass]
    alpha[glass] = 1

    # aerul condiționat
    a = AC[None, None, :] * (0.62 + 0.38 * nz[..., None] ** 2) + rim[..., None] * 0.3
    rgb[ac_mask & body] = a[ac_mask & body]
    alpha[ac_mask & body] = 1

    # peste culoarea liniei: umbrire (negru transparent) sau lumină (alb transparent)
    dark = np.clip(1 - diffuse, 0, 1) * 0.85 + ao
    light = rim
    over_dark = colored & (dark >= light)
    over_light = colored & (light > dark)
    rgb[over_dark] = 0
    alpha[over_dark] = np.clip(dark[over_dark], 0, 0.9)
    rgb[over_light] = 1
    alpha[over_light] = np.clip(light[over_light], 0, 0.6)
    # contur fin și închis, ca să se vadă și pe fundal deschis (culorile deschise, ex. galben)
    outline = body & (inner < 0.07)
    rgb[outline] = rgb[outline] * 0.4
    alpha[outline] = np.maximum(alpha[outline], 0.55)

    mask_a = colored.astype(float)
    return down(rgb, alpha), down(np.ones_like(rgb), mask_a)


def down(rgb, a):
    pm = np.concatenate([rgb * a[..., None], a[..., None]], axis=2)
    h, w = a.shape[0] // SS, a.shape[1] // SS
    pm = pm.reshape(h, SS, w, SS, 4).mean(axis=(1, 3))
    al = pm[..., 3:4]
    col = np.where(al > 0, pm[..., :3] / np.maximum(al, 1e-6), 0)
    out = np.concatenate([col, al], axis=2)
    return Image.fromarray((out * 255 + 0.5).clip(0, 255).astype(np.uint8), "RGBA")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    base, mask = render()
    base.save(OUT / "bus-top-base@3x.png", optimize=True)
    mask.save(OUT / "bus-top-mask@3x.png", optimize=True)
    print("ok", OUT, base.size)


if __name__ == "__main__":
    main()
