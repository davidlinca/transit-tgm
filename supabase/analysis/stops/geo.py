# Geometrie locală (plan echidistant centrat pe Târgu Mureș) + proiecție pe traseu.
import bisect, math
LAT0, LON0 = 46.54, 24.56
KX = 111320.0 * math.cos(math.radians(LAT0))   # m / grad longitudine
KY = 111180.0                                  # m / grad latitudine

def xy(lon, lat):
    return ((lon - LON0) * KX, (lat - LAT0) * KY)

def lonlat(x, y):
    return (x / KX + LON0, y / KY + LAT0)

def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])

class Line:
    """Polilinie în metri; proiecție cu fereastră pe distanța de-a lungul ei."""
    def __init__(self, coords):
        pts = [xy(c[0], c[1]) for c in coords]
        self.p = [pts[0]]
        for q in pts[1:]:
            if dist(q, self.p[-1]) > 0.01:
                self.p.append(q)
        self.cum = [0.0]
        for i in range(1, len(self.p)):
            self.cum.append(self.cum[-1] + dist(self.p[i - 1], self.p[i]))
        self.length = self.cum[-1]

    def project(self, q, lo=None, hi=None):
        """(along, offset la dreapta sensului, distanța) – cel mai apropiat punct, cu along în [lo, hi]."""
        n = len(self.p)
        i0 = 0 if lo is None else max(0, bisect.bisect_right(self.cum, lo) - 1)
        i1 = n - 2 if hi is None else min(n - 2, bisect.bisect_left(self.cum, hi))
        best = None
        for i in range(i0, i1 + 1):
            ax, ay = self.p[i]; bx, by = self.p[i + 1]
            dx, dy = bx - ax, by - ay
            L2 = dx * dx + dy * dy
            t = ((q[0] - ax) * dx + (q[1] - ay) * dy) / L2
            t = 0.0 if t < 0 else 1.0 if t > 1 else t
            px, py = ax + t * dx, ay + t * dy
            d = math.hypot(q[0] - px, q[1] - py)
            if best is None or d < best[2]:
                L = math.sqrt(L2)
                cross = (dx * (q[1] - ay) - dy * (q[0] - ax)) / L
                best = (self.cum[i] + t * L, -cross, d)
        return best

    def point_at(self, along, right=0.0):
        """Punctul de pe linie la distanța `along`, decalat `right` m spre dreapta sensului."""
        along = min(max(along, 0.0), self.length)
        i = min(max(bisect.bisect_right(self.cum, along) - 1, 0), len(self.p) - 2)
        ax, ay = self.p[i]; bx, by = self.p[i + 1]
        L = self.cum[i + 1] - self.cum[i]
        t = (along - self.cum[i]) / L if L > 0 else 0.0
        px, py = ax + t * (bx - ax), ay + t * (by - ay)
        ux, uy = (bx - ax) / L, (by - ay) / L
        return (px + uy * right, py - ux * right)

    def bearing_at(self, along):
        i = min(max(bisect.bisect_right(self.cum, along) - 1, 0), len(self.p) - 2)
        ax, ay = self.p[i]; bx, by = self.p[i + 1]
        return (math.degrees(math.atan2(bx - ax, by - ay)) + 360) % 360
