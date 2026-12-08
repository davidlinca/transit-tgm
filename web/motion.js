// Generat din app/src/utils/motion.ts cu 'npm run build:web' (în app/). Nu-l edita aici.
"use strict";
var Motion = (() => {
  var __defProp = Object.defineProperty;
  var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
  var __getOwnPropNames = Object.getOwnPropertyNames;
  var __hasOwnProp = Object.prototype.hasOwnProperty;
  var __defNormalProp = (obj, key, value) => key in obj ? __defProp(obj, key, { enumerable: true, configurable: true, writable: true, value }) : obj[key] = value;
  var __export = (target, all) => {
    for (var name in all)
      __defProp(target, name, { get: all[name], enumerable: true });
  };
  var __copyProps = (to, from, except, desc) => {
    if (from && typeof from === "object" || typeof from === "function") {
      for (let key of __getOwnPropNames(from))
        if (!__hasOwnProp.call(to, key) && key !== except)
          __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
    }
    return to;
  };
  var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);
  var __publicField = (obj, key, value) => __defNormalProp(obj, typeof key !== "symbol" ? key + "" : key, value);

  // src/utils/motion.ts
  var motion_exports = {};
  __export(motion_exports, {
    MotionEngine: () => MotionEngine,
    PLAYBACK_DELAY_S: () => PLAYBACK_DELAY_S,
    TUNING: () => TUNING,
    buildShape: () => buildShape,
    monotoneAt: () => monotoneAt,
    walkProfile: () => walkProfile
  });
  var PLAYBACK_DELAY_S = 18;
  var MAX_EXTRAPOLATE_S = 60;
  var EXTRAPOLATE_TAU_S = 15;
  var FOLLOW_RATE = 6;
  var CATCHUP_MAX_MPS = 35;
  var SNAP_AFTER_PAUSE_MS = 3e3;
  var MAX_SPEED = 20;
  var MAX_OFF_ROUTE_M = 45;
  var MAX_HEADING_DIFF = 75;
  var SNAP_BACK_M = 120;
  var LAG_DEFAULT_S = 16;
  var LAG_MIN_S = 8;
  var MAX_PREDICT_S = 120;
  var DEFAULT_SPEED = 6;
  var TUNING = {
    gain: 0.8,
    // 1/s: cât de strâns urmărește autobuzul de pe ecran traiectoria redată (ținta e deja lină)
    gainBehind: 0.3,
    // 1/s: dacă e înaintea țintei (după o predicție), încetinește treptat
    accel: 1.5,
    // m/s² accelerare maximă pe ecran (ca un autobuz)
    decel: 2.5,
    // m/s² frânare maximă pe ecran
    maxSpeed: 17,
    // m/s (~60 km/h)
    snapM: 600,
    // diferență mai mare înainte: mutăm direct
    catchupSpeed: 25,
    // m/s: după o pauză lungă a GPS-ului (> 100 m de recuperat) – alunecă repede, nu sare
    lagQ: 0.8,
    // cuantila intervalului dintre poziții folosită pentru întârziere
    lagMax: 22
    // s – simulare: 22 s → ~3 blocări/oră; 18 s → ~15/oră; 30 s → ~1,5/oră, dar 125 m în urmă
  };
  var angleDiff = (a, b) => Math.abs(((a - b) % 360 + 540) % 360 - 180);
  function buildShape(coords, routeId = null) {
    const lat0 = coords[Math.floor(coords.length / 2)]?.[1] ?? 46.54;
    const ky = 111320;
    const kx = 111320 * Math.cos(lat0 * Math.PI / 180);
    const cum = [0];
    for (let i = 1; i < coords.length; i++) {
      cum.push(cum[i - 1] + Math.hypot((coords[i][0] - coords[i - 1][0]) * kx, (coords[i][1] - coords[i - 1][1]) * ky));
    }
    return { coords, cum, kx, ky, routeId };
  }
  function project(s, p, minAlong = 0) {
    let best = null;
    for (let i = 0; i < s.coords.length - 1; i++) {
      if (s.cum[i + 1] < minAlong) continue;
      const ax = s.coords[i][0] * s.kx, ay = s.coords[i][1] * s.ky;
      const dx = s.coords[i + 1][0] * s.kx - ax, dy = s.coords[i + 1][1] * s.ky - ay;
      const px = p[0] * s.kx, py = p[1] * s.ky;
      const len2 = dx * dx + dy * dy;
      if (len2 === 0) continue;
      const t = Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / len2));
      const offset = Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
      if (!best || offset < best.offset) {
        best = { along: s.cum[i] + t * Math.sqrt(len2), offset, segBearing: (Math.atan2(dx, dy) * 180 / Math.PI + 360) % 360 };
      }
    }
    return best;
  }
  function pointAt(s, along) {
    const n = s.coords.length;
    const a = Math.max(0, Math.min(along, s.cum[n - 1]));
    let i = 0;
    while (i < n - 2 && s.cum[i + 1] < a) i++;
    const seg = s.cum[i + 1] - s.cum[i] || 1;
    const t = (a - s.cum[i]) / seg;
    const [x1, y1] = s.coords[i], [x2, y2] = s.coords[i + 1];
    const bearing = Math.atan2((x2 - x1) * s.kx, (y2 - y1) * s.ky) * 180 / Math.PI;
    return { pos: [x1 + t * (x2 - x1), y1 + t * (y2 - y1)], bearing: (bearing + 360) % 360 };
  }
  function walkProfile(p, a0, h, stillS, fallbackSpeed) {
    let pos = a0, r = h, first = true;
    for (let k = 1; k < p.at.length; k++) {
      if (p.at[k] <= a0 - 15) continue;
      if (first && a0 > p.at[k] + 5) {
        first = false;
        continue;
      }
      const spd = p.speed[k] > 0 ? p.speed[k] : Math.max(fallbackSpeed, 3);
      if (pos < p.at[k]) {
        const tTo = (p.at[k] - pos) / spd;
        if (r <= tTo) return pos + spd * r;
        r -= tTo;
        pos = p.at[k];
      }
      let dw = p.dwell[k];
      if (first && a0 >= p.at[k] - 15) dw = Math.max(0, dw - stillS);
      first = false;
      if (r <= dw) return pos;
      r -= dw;
    }
    return pos;
  }
  var quantile = (xs, q) => {
    if (!xs.length) return 0;
    const a = [...xs].sort((x, y) => x - y);
    return a[Math.min(a.length - 1, Math.floor(q * a.length))];
  };
  function monotoneAt(h, t) {
    const n = h.length;
    if (n === 1 || t <= h[0].t) return [h[0].along, 0];
    if (t >= h[n - 1].t) return [h[n - 1].along, 0];
    let k = 0;
    while (k < n - 2 && h[k + 1].t <= t) k++;
    const sec = (i) => (h[i + 1].along - h[i].along) / Math.max(1e-3, (h[i + 1].t - h[i].t) / 1e3);
    const slope = (i) => {
      if (i === 0) return sec(0);
      if (i === n - 1) return sec(n - 2);
      const a = sec(i - 1), b = sec(i);
      return a <= 0 || b <= 0 ? 0 : 2 * a * b / (a + b);
    };
    const hS = (h[k + 1].t - h[k].t) / 1e3 || 1e-3;
    const u = (t - h[k].t) / 1e3 / hS;
    const y0 = h[k].along, y1 = h[k + 1].along, m0 = slope(k), m1 = slope(k + 1);
    const u2 = u * u, u3 = u2 * u;
    const val = (2 * u3 - 3 * u2 + 1) * y0 + (u3 - 2 * u2 + u) * hS * m0 + (-2 * u3 + 3 * u2) * y1 + (u3 - u2) * hS * m1;
    const der = ((6 * u2 - 6 * u) * y0 + (3 * u2 - 4 * u + 1) * hS * m0 + (-6 * u2 + 6 * u) * y1 + (3 * u2 - 2 * u) * hS * m1) / hS;
    return [val, Math.max(0, der)];
  }
  var metersBetween = (a, b) => Math.hypot((b[0] - a[0]) * 111320 * Math.cos(a[1] * Math.PI / 180), (b[1] - a[1]) * 111320);
  var MotionEngine = class {
    constructor() {
      __publicField(this, "states", /* @__PURE__ */ new Map());
      __publicField(this, "shapes", /* @__PURE__ */ new Map());
      __publicField(this, "byRoute", /* @__PURE__ */ new Map());
      __publicField(this, "profiles", /* @__PURE__ */ new Map());
      __publicField(this, "last", Date.now());
      __publicField(this, "snapNext", false);
    }
    /** Următorul cadru mută autobuzele direct la poziția corectă, fără animație de recuperare.
     *  Pentru revenirea în pagină / aplicație: utilizatorul n-a văzut drumul, nu are rost să-l „recupereze” sub ochii lui. */
    resync() {
      this.snapNext = true;
    }
    hasShape(id) {
      return this.shapes.has(id);
    }
    addShape(id, coords, routeId = null) {
      if (coords.length < 2) return;
      this.shapes.set(id, buildShape(coords, routeId));
      if (routeId) {
        const list = this.byRoute.get(routeId) ?? [];
        if (!list.includes(id)) list.push(id);
        this.byRoute.set(routeId, list);
      }
    }
    /** Profilul de mers al unui traseu (din motion_profiles): [fracțiune din lungime, plecare→plecare s, oprire s]
     *  pentru fiecare oprire, în ordine. Fracțiunea îl potrivește pe geometria afișată (aliniată pe străzi). */
    setProfile(shapeId, stops) {
      const shape = this.shapes.get(shapeId);
      if (!shape || stops.length < 2) return;
      const end = shape.cum[shape.cum.length - 1];
      const at = stops.map(([f]) => f * end);
      const speed = stops.map(([, run, dwell], k) => {
        if (k === 0 || run <= 0) return 0;
        const len = at[k] - at[k - 1];
        return len > 0 ? Math.min(MAX_SPEED, len / Math.max(5, run - dwell)) : 0;
      });
      this.profiles.set(shapeId, { at, speed, dwell: stops.map(([, , d]) => d) });
    }
    /** Cât de în urmă e redat autobuzul (s) – pentru simulare și depanare. */
    lagSeconds(id) {
      return this.states.get(id)?.lag ?? null;
    }
    /** Poziția afișată acum (pentru „du-mă la autobuz”). */
    position(id) {
      return this.states.get(id)?.shownPos ?? null;
    }
    /** Alege traseul și poziția pe traseu pentru o poziție GPS. */
    match(v, prev) {
      const p = [v.lon, v.lat];
      const candidates = /* @__PURE__ */ new Set();
      if (v.shapeId && this.shapes.has(v.shapeId)) candidates.add(v.shapeId);
      else {
        if (prev?.shapeId && (!v.routeId || prev.routeId === v.routeId)) candidates.add(prev.shapeId);
        for (const id of v.routeId && this.byRoute.get(v.routeId) || []) candidates.add(id);
      }
      const moving = (v.speedKmh ?? 0) > 8;
      let best = null;
      for (const id of candidates) {
        const s = this.shapes.get(id);
        const same = prev?.shapeId === id;
        let proj = same ? project(s, p, Math.max(0, prev.along - 60)) : null;
        if (!proj || proj.offset > MAX_OFF_ROUTE_M) proj = project(s, p);
        if (!proj || proj.offset > MAX_OFF_ROUTE_M) continue;
        if (moving && v.bearing != null && angleDiff(v.bearing, proj.segBearing) > MAX_HEADING_DIFF) continue;
        const score = proj.offset - (same ? 15 : 0) - (id === v.shapeId ? 20 : 0);
        if (!best || score < best.score) best = { shapeId: id, proj, score };
      }
      return best;
    }
    update(v) {
      const prev = this.states.get(v.id);
      if (prev && v.gpsTime <= prev.gpsTime) return;
      const p = [v.lon, v.lat];
      const m = this.match(v, prev);
      const gpsSpeed = v.speedKmh != null ? Math.min(MAX_SPEED, v.speedKmh / 3.6) : null;
      if (!prev) {
        const pt = m ? pointAt(this.shapes.get(m.shapeId), m.proj.along) : null;
        this.states.set(v.id, {
          shapeId: m?.shapeId ?? null,
          routeId: v.routeId ?? null,
          along: m?.proj.along ?? 0,
          gpsTime: v.gpsTime,
          speed: gpsSpeed ?? 0,
          shownAlong: m?.proj.along ?? 0,
          shownSpeed: 0,
          shownPos: pt?.pos ?? p,
          shownBearing: pt?.bearing ?? v.bearing ?? 0,
          target: p,
          vel: [0, 0],
          free: m ? [] : [{ t: v.gpsTime, pos: p }],
          history: m ? [{ t: v.gpsTime, along: m.proj.along }] : [],
          movedAt: v.gpsTime,
          lag: LAG_DEFAULT_S,
          lagTarget: LAG_DEFAULT_S,
          intervals: [],
          latencies: [Math.max(0, ((v.receivedAt ?? Date.now()) - v.gpsTime) / 1e3)]
        });
        return;
      }
      const dt = Math.max(0.5, (v.gpsTime - prev.gpsTime) / 1e3);
      prev.intervals.push(dt);
      prev.latencies.push(Math.max(0, ((v.receivedAt ?? Date.now()) - v.gpsTime) / 1e3));
      if (prev.intervals.length > 10) prev.intervals.shift();
      if (prev.latencies.length > 10) prev.latencies.shift();
      prev.lagTarget = Math.max(LAG_MIN_S, Math.min(TUNING.lagMax, quantile(prev.intervals, TUNING.lagQ) + quantile(prev.latencies, 0.8) + 1));
      if (m && m.shapeId === prev.shapeId && m.proj.along >= prev.along - SNAP_BACK_M) {
        const measured = Math.max(0, (m.proj.along - prev.along) / dt);
        if (m.proj.along - prev.along > 5) prev.movedAt = v.gpsTime;
        const target = gpsSpeed != null ? 0.5 * measured + 0.5 * gpsSpeed : measured;
        prev.speed = Math.min(MAX_SPEED, 0.35 * prev.speed + 0.65 * target);
        prev.along = Math.max(prev.along - 30, m.proj.along);
        const lastH = prev.history[prev.history.length - 1];
        prev.history.push({ t: v.gpsTime, along: Math.max(lastH?.along ?? 0, m.proj.along) });
        if (prev.history.length > 10) prev.history.shift();
      } else if (m) {
        const pt = pointAt(this.shapes.get(m.shapeId), m.proj.along);
        Object.assign(prev, {
          shapeId: m.shapeId,
          along: m.proj.along,
          shownAlong: m.proj.along,
          shownPos: pt.pos,
          speed: gpsSpeed ?? 0,
          history: [{ t: v.gpsTime, along: m.proj.along }],
          movedAt: v.gpsTime
        });
      } else {
        if (prev.shapeId) prev.free = [];
        prev.shapeId = null;
        prev.history = [];
        const lastFree = prev.free[prev.free.length - 1];
        const pos = lastFree && (gpsSpeed ?? 0) < 1 && metersBetween(lastFree.pos, p) < 15 ? lastFree.pos : p;
        if (!lastFree || metersBetween(prev.shownPos, p) > 600) prev.shownPos = p;
        prev.free.push({ t: v.gpsTime, pos });
        if (prev.free.length > 8) prev.free.shift();
      }
      prev.routeId = v.routeId ?? prev.routeId;
      prev.gpsTime = v.gpsTime;
      prev.target = p;
    }
    remove(id) {
      this.states.delete(id);
    }
    ids() {
      return [...this.states.keys()];
    }
    /** Avansează animația și întoarce pozițiile de afișat. */
    frame(now = Date.now()) {
      const snap = this.snapNext || now - this.last > SNAP_AFTER_PAUSE_MS;
      this.snapNext = false;
      const dt = Math.min(0.5, Math.max(0, (now - this.last) / 1e3));
      this.last = now;
      const out = /* @__PURE__ */ new Map();
      for (const [id, s] of this.states) {
        let bearing = s.shownBearing;
        const shape = s.shapeId ? this.shapes.get(s.shapeId) : void 0;
        if (shape) {
          const end = shape.cum[shape.cum.length - 1];
          s.lag += Math.max(-0.3 * dt, Math.min(0.3 * dt, s.lagTarget - s.lag));
          const tDisp = now - s.lag * 1e3;
          const h = s.history;
          const prof = s.shapeId ? this.profiles.get(s.shapeId) : void 0;
          const T = TUNING;
          let target, vTarget;
          const last = h[h.length - 1];
          if (!last) {
            target = s.along;
            vTarget = 0;
          } else if (tDisp <= last.t) {
            [target, vTarget] = monotoneAt(h, tDisp);
          } else {
            const age = Math.min(MAX_PREDICT_S, (tDisp - last.t) / 1e3);
            const still = Math.max(0, (last.t - s.movedAt) / 1e3);
            const fb = s.speed || DEFAULT_SPEED;
            if (prof) {
              target = walkProfile(prof, last.along, age, still, fb);
              vTarget = Math.max(0, walkProfile(prof, last.along, Math.min(MAX_PREDICT_S, age + 1), still, fb) - target);
            } else {
              const tau = EXTRAPOLATE_TAU_S, sp = s.speed > 1 ? s.speed : 0, ag = Math.min(MAX_EXTRAPOLATE_S, age);
              target = last.along + sp * tau * (1 - Math.exp(-ag / tau));
              vTarget = ag < MAX_EXTRAPOLATE_S ? sp * Math.exp(-ag / tau) : 0;
            }
          }
          target = Math.min(end, target);
          const gap = target - s.shownAlong;
          if (snap || gap > T.snapM || gap < -SNAP_BACK_M) {
            s.shownAlong = target;
            s.shownSpeed = vTarget;
          } else {
            const cap = gap > 100 ? T.catchupSpeed : T.maxSpeed;
            const want = Math.max(0, Math.min(cap, vTarget + (gap >= 0 ? T.gain : T.gainBehind) * gap));
            s.shownSpeed += Math.max(-T.decel * dt, Math.min(T.accel * dt, want - s.shownSpeed));
            s.shownAlong = Math.min(end, s.shownAlong + Math.max(0, s.shownSpeed) * dt);
          }
          const pt = pointAt(shape, s.shownAlong);
          s.shownPos = pt.pos;
          bearing = pt.bearing;
        } else {
          const f = s.free;
          s.lag += Math.max(-0.3 * dt, Math.min(0.3 * dt, s.lagTarget - s.lag));
          const tDisp = now - s.lag * 1e3;
          let want = s.target;
          if (f.length) {
            if (tDisp <= f[0].t) want = f[0].pos;
            else if (tDisp >= f[f.length - 1].t) want = f[f.length - 1].pos;
            else {
              let k = 0;
              while (k < f.length - 2 && f[k + 1].t <= tDisp) k++;
              const u = (tDisp - f[k].t) / (f[k + 1].t - f[k].t || 1);
              want = [f[k].pos[0] + u * (f[k + 1].pos[0] - f[k].pos[0]), f[k].pos[1] + u * (f[k + 1].pos[1] - f[k].pos[1])];
            }
          }
          const prevPos = s.shownPos;
          if (snap) s.shownPos = want;
          else {
            const d = metersBetween(prevPos, want);
            const step = Math.min(1, dt * FOLLOW_RATE, d > 0 ? CATCHUP_MAX_MPS * dt / d : 1);
            s.shownPos = [prevPos[0] + (want[0] - prevPos[0]) * step, prevPos[1] + (want[1] - prevPos[1]) * step];
          }
          const mx = (s.shownPos[0] - prevPos[0]) * Math.cos(s.shownPos[1] * Math.PI / 180), my = s.shownPos[1] - prevPos[1];
          if (Math.hypot(mx, my) * 111320 > 0.05) bearing = (Math.atan2(mx, my) * 180 / Math.PI + 360) % 360;
        }
        const delta = ((bearing - s.shownBearing) % 360 + 540) % 360 - 180;
        s.shownBearing = (s.shownBearing + delta * Math.min(1, dt * 4) + 360) % 360;
        out.set(id, { lon: s.shownPos[0], lat: s.shownPos[1], bearing: s.shownBearing });
      }
      return out;
    }
  };
  return __toCommonJS(motion_exports);
})();
