// sim.c – reia motorul de mișcare al aplicației pe pozițiile GPS reale (11 dec) și măsoară cât de departe e
// autobuzul desenat de poziția lui reală din momentul în care te uiți la hartă („acum”).
// V0 = motorul de azi (redare cu întârziere adaptivă 8–22 s). NC = now-casting (estimare pentru „acum”) cu variante.
// Compilare: gcc -O3 -march=native -o sim sim.c -lm
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

typedef struct { double tg, ta, s; } Pt;
typedef struct { char v[32], trip[80], shape[80]; double len; int n; Pt *p; const double *stops; int ns; } Seg;
typedef struct { char shape[80]; int n; double *a; } StopList;

static Seg *segs; static int nsegs;
static StopList stl[200]; static int nstl;
static const double PUSH = 0.5;       // de la inserare în baza de date până pe telefon (Realtime)

static const char *DIR = "data";
static void load(void) {
    char path[256]; snprintf(path, sizeof path, "%s/stops.txt", DIR);
    FILE *f = fopen(path, "r"); char tag[16];
    while (fscanf(f, "%15s", tag) == 1) {
        StopList *s = &stl[nstl++]; fscanf(f, "%79s %d", s->shape, &s->n);
        s->a = malloc(sizeof(double) * s->n);
        for (int i = 0; i < s->n; i++) { int seq; double a, d, ag; fscanf(f, "%d %lf %lf %lf", &seq, &a, &d, &ag); s->a[i] = a; }
        for (int i = 1; i < s->n; i++) for (int j = i; j > 0 && s->a[j] < s->a[j-1]; j--) { double t = s->a[j]; s->a[j] = s->a[j-1]; s->a[j-1] = t; }
    }
    fclose(f);
    snprintf(path, sizeof path, "%s/segs.txt", DIR); f = fopen(path, "r"); int cap = 4096; segs = malloc(sizeof(Seg) * cap);
    while (fscanf(f, "%15s", tag) == 1) {
        Seg *s = &segs[nsegs]; int n; fscanf(f, "%31s %79s %79s %lf %d", s->v, s->trip, s->shape, &s->len, &n);
        s->p = malloc(sizeof(Pt) * n); s->n = 0;
        for (int i = 0; i < n; i++) {
            double tg, tc, a, d; fscanf(f, "%lf %lf %lf %lf", &tg, &tc, &a, &d);
            if (a >= 0) { s->p[s->n].tg = tg; s->p[s->n].ta = tc + PUSH; s->p[s->n].s = a; s->n++; }
        }
        s->stops = NULL; s->ns = 0;
        for (int k = 0; k < nstl; k++) if (!strcmp(stl[k].shape, s->shape)) { s->stops = stl[k].a; s->ns = stl[k].n; }
        if (s->n >= 10) nsegs++;
    }
    fclose(f);
}

// ---------- adevărul: poziția reală la momentul T (interpolare între două poziții GPS la ≤ 30 s) ----------
typedef struct { double *t, *s; int n; int i; } Truth;
static void truth_init(Truth *tr, const Seg *g) {
    tr->n = g->n; tr->t = malloc(sizeof(double) * g->n); tr->s = malloc(sizeof(double) * g->n); tr->i = 0;
    for (int i = 0; i < g->n; i++) {
        tr->t[i] = g->p[i].tg; double s = g->p[i].s;
        if (i > 0 && s < tr->s[i-1] && tr->s[i-1] - s < 300) s = tr->s[i-1];   // zgomot GPS înapoi = pe loc
        tr->s[i] = s;
    }
}
static int truth_at(Truth *tr, double T, double *s, double *v) {
    while (tr->i + 1 < tr->n && tr->t[tr->i + 1] <= T) tr->i++;
    int i = tr->i; if (i + 1 >= tr->n || tr->t[i] > T) return 0;
    double dt = tr->t[i+1] - tr->t[i]; if (dt > 30 || dt <= 0) return 0;
    double u = (T - tr->t[i]) / dt; *s = tr->s[i] + (tr->s[i+1] - tr->s[i]) * u; *v = (tr->s[i+1] - tr->s[i]) / dt;
    return 1;
}

// ---------- Kalman 1D, identic cu aplicația ----------
typedef struct { int init; double t, s, v, p11, p12, p22; } KF;
static double KQ = 6, KR = 16;
static void kalman(KF *k, double t, double z) {
    if (!k->init || t - k->t > 120 || fabs(z - k->s) > 500) { k->init = 1; k->t = t; k->s = z; k->v = 0; k->p11 = KR; k->p12 = 0; k->p22 = 25; return; }
    double dt = t - k->t; if (dt < 0.5) return;
    k->s += k->v * dt;
    k->p11 += dt * 2 * k->p12 + dt * dt * k->p22 + KQ * dt * dt * dt / 3;
    k->p12 += dt * k->p22 + KQ * dt * dt / 2;
    k->p22 += KQ * dt;
    double y = z - k->s, sS = k->p11 + KR;
    if (fabs(y) > 4 * sqrt(sS)) sS = k->p11 + KR * 10;
    double k1 = k->p11 / sS, k2 = k->p12 / sS;
    k->s += k1 * y; k->v += k2 * y; if (k->v > 20) k->v = 20; if (k->v < -2) k->v = -2;
    k->p22 -= k2 * k->p12; k->p12 *= (1 - k1); k->p11 *= (1 - k1); k->t = t;
}

static double q80(const double *x, int n, double fb) {
    if (n == 0) return fb; double s[32]; memcpy(s, x, sizeof(double) * n);
    for (int i = 1; i < n; i++) for (int j = i; j > 0 && s[j] < s[j-1]; j--) { double t = s[j]; s[j] = s[j-1]; s[j-1] = t; }
    int k = (int)(n * 0.8); if (k > n - 1) k = n - 1; return s[k];
}
static double ease(double x) { double u = x < 0 ? 0 : x > 1 ? 1 : x; return u * u * (3 - 2 * u) * 0.35 + u * 0.65; }

// ---------- V0: motorul de azi ----------
typedef struct {
    double ft[16], fs[16]; int nf; double iv[20]; int niv; double lt[20]; int nlt; double lag, maxLag; KF k;
    int hasK, snap; double t0, a0, a1, len;
} V0;
static void v0_update(V0 *e, double tg, double ta, double s) {
    if (e->nf > 0 && tg <= e->ft[e->nf - 1] + 0.5) return;
    if (e->nf > 0) { if (e->niv == 20) { memmove(e->iv, e->iv + 1, 19 * sizeof(double)); e->niv--; } e->iv[e->niv++] = tg - e->ft[e->nf - 1]; }
    if (e->nlt == 20) { memmove(e->lt, e->lt + 1, 19 * sizeof(double)); e->nlt--; } e->lt[e->nlt++] = fmax(0, ta - tg);
    kalman(&e->k, tg, s);
    double a = s; if (e->nf > 0 && a < e->fs[e->nf - 1] && e->fs[e->nf - 1] - a < 300) a = e->fs[e->nf - 1];
    if (e->nf == 12) { memmove(e->ft, e->ft + 1, 11 * sizeof(double)); memmove(e->fs, e->fs + 1, 11 * sizeof(double)); e->nf--; }
    e->ft[e->nf] = tg; e->fs[e->nf] = a; e->nf++;
    double target = fmin(e->maxLag, fmax(8, q80(e->iv, e->niv, 12) + q80(e->lt, e->nlt, 3) + 1));
    e->lag += (target - e->lag) * 0.2;
}
static double v0_alongAt(V0 *e, double t) {
    double lt = e->ft[e->nf - 1], la = e->fs[e->nf - 1];
    if (t >= lt) {
        double dt = fmin(t - lt, 60);
        if (e->k.init && fabs(e->k.t - lt) < 0.5) {
            double v = fmax(0, e->k.v), base = la + (fmax(la, e->k.s) - la) * fmin(1, dt / 3);
            return base + fmin(150, v * 30 * (1 - exp(-dt / 30)));
        }
        if (e->nf < 2) return la;
        double v = fmax(0, fmin(15, (la - e->fs[e->nf - 2]) / (lt - e->ft[e->nf - 2])));
        return la + fmin(150, v * 30 * (1 - exp(-fmin(dt, 30) / 30)));
    }
    int i = -1; for (int j = e->nf - 1; j >= 0; j--) if (e->ft[j] <= t) { i = j; break; }
    if (i < 0) return e->fs[0];
    return e->fs[i] + (e->fs[i+1] - e->fs[i]) * ease((t - e->ft[i]) / (e->ft[i+1] - e->ft[i]));
}
static double uK(double t0, double now) { double u = (now - t0) / 1.05; return u < 0 ? 0 : u > 1 ? 1 : u; }
static int v0_tick(V0 *e, double now) {
    if (e->nf == 0) return 0;
    int tele = 0;
    double t = e->snap ? e->ft[e->nf - 1] : now + 1 - e->lag, target = v0_alongAt(e, t), a0 = target, a1 = target;
    if (!e->snap && e->hasK) {
        a0 = e->a0 + (e->a1 - e->a0) * uK(e->t0, now);
        double gap = target - a0;
        if (gap >= -300 && gap <= 600) { a1 = fmax(target, a0); a1 = fmin(a1, a0 + fmax(18, 1.6 * fmax(0, e->k.v))); }
        else { a0 = target; a1 = target; tele = 1; }
    }
    if (a1 > e->len) a1 = e->len;
    e->t0 = now; e->a0 = a0; e->a1 = a1; e->hasK = 1; e->snap = 0;
    return tele;
}

// ---------- NC: now-casting ----------
typedef struct {
    double H;          // orizont maxim de estimare (s) – după, autobuzul stă pe loc („poziție veche”)
    double tau;        // frânare exponențială a vitezei estimate (s); 0 = viteză constantă
    int stops;         // 1 = se oprește în stații (dwell D s), nu trece „pe ghicite” de ele
    double D;          // staționarea presupusă în stație (s)
    double w;          // pulsația arcului de afișare (rad/s)
    double amax, dmax; // accelerație / frânare maximă afișată (m/s²)
    int fromRaw;       // 1 = pornește din poziția GPS brută, nu din cea filtrată
    double cap;        // plafonul de recuperare (m/s), ca în tgm-ios28: max(cap, 1.6 v)
    double back;       // viteza maximă cu care corectăm înapoi (m/s); 0 = niciodată înapoi
    double alpha;      // cât din viteza estimată folosim (prudență)
    int depart;        // 1 = autobuzul oprit în stație pleacă după Ddep s de staționare
    double Ddep, vdep;
    double q, r;       // Kalman
    int gate;          // 1 = nu trece de următoarea stație până nu o confirmă o poziție GPS
    double gmax;       // ... dar cel mult gmax s de la ultima poziție (după, continuă)
    int noPass;        // 1 = desenul nu trece niciodată de ținta estimată (nu „depășește” stația)
    double brake;      // frânarea estimată la apropierea de stație (m/s²); 0 = oprire bruscă la stație
    const char *name;
} NCP;
typedef struct {
    NCP P; KF k; double lastT, lastS, prevS, stillT; int n; int hasK, snap; double t0, a0, a1, vel, len; const double *st; int ns;
} NC;
static void nc_update(NC *e, double tg, double ta, double s) {
    (void)ta;
    if (e->n > 0 && tg <= e->lastT + 0.5) return;
    kalman(&e->k, tg, s);
    double a = s; if (e->n > 0 && a < e->lastS && e->lastS - a < 300) a = e->lastS;
    if (e->n > 0 && a - e->lastS < 3) { if (e->stillT < 0) e->stillT = e->lastT; } else e->stillT = -1;
    e->prevS = e->n > 0 ? e->lastS : a; e->lastT = tg; e->lastS = a; e->n++;
}
static double travel(const NCP *P, double v, double dt) { return P->tau > 0 ? v * P->tau * (1 - exp(-dt / P->tau)) : v * dt; }
static double nc_predict(const NC *e, double T) {
    if (e->n == 0) return 0;
    double s0 = e->P.fromRaw ? e->lastS : fmax(e->lastS, fmin(e->lastS + 15, e->k.s));
    if (!e->P.fromRaw && e->k.init && fabs(e->k.t - e->lastT) > 0.5) s0 = e->lastS;
    double dt = T - e->lastT; if (dt < 0) dt = 0; if (dt > e->P.H) dt = e->P.H;
    double v = (e->k.init && fabs(e->k.t - e->lastT) < 0.5) ? fmax(0, e->k.v) * e->P.alpha : 0;
    if (v < 0.3) {
        if (e->P.depart && e->stillT >= 0 && e->st) {
            int j = 0; while (j < e->ns && e->st[j] < s0 - 30) j++;
            if (j < e->ns && fabs(e->st[j] - s0) <= 30) {
                double m = fmin(T, e->lastT + e->P.H) - (e->stillT + e->P.Ddep);
                if (m > 0) { double acc = 1.0, tr = e->P.vdep / acc, dist = m < tr ? 0.5 * acc * m * m : 0.5 * acc * tr * tr + e->P.vdep * (m - tr);
                    int k = j; while (k < e->ns && e->st[k] <= s0 + 3) k++;
                    double p = s0 + dist; if (k < e->ns && p > e->st[k]) p = e->st[k]; return fmin(p, e->len); }
            }
        }
        return fmin(s0, e->len);
    }
    if (e->P.gate && e->st && (T - e->lastT) <= e->P.gmax) {
        int j = 0; while (j < e->ns && e->st[j] <= e->lastS + 3) j++;
        double p;
        if (j < e->ns && e->P.brake > 0) {
            // frânare lină în stație (b m/s²): viteză constantă, apoi frânează ca să oprească exact la stație
            double L = e->st[j] - s0, b = e->P.brake;
            if (L <= 0) p = s0;
            else {
                double bd = v * v / (2 * b);
                if (L < bd) b = v * v / (2 * L), bd = L;
                double tb = (L - bd) / v;
                if (dt <= tb) p = s0 + v * dt;
                else { double tau = fmin(dt - tb, v / b); p = s0 + v * tb + v * tau - 0.5 * b * tau * tau; }
                if (p > e->st[j]) p = e->st[j];
            }
        } else { p = s0 + travel(&e->P, v, dt); if (j < e->ns && p > e->st[j]) p = e->st[j]; }
        return fmin(p, e->len);
    }
    if (!e->P.stops || !e->st) return fmin(s0 + travel(&e->P, v, dt), e->len);
    // cu stații: merge cu viteza estimată până la următoarea stație, stă D s, apoi continuă
    double pos = s0, rem = dt; int j = 0;
    while (j < e->ns && e->st[j] <= pos + 3) j++;
    // timpul echivalent pentru frânarea exponențială: distanța parcursă după `rem` secunde e travel(rem)
    while (rem > 0) {
        double far = travel(&e->P, v, rem);
        if (j >= e->ns || e->st[j] - pos > far) { pos += far; break; }
        // timpul până la stație (inversul lui travel)
        double need = e->st[j] - pos, tj;
        if (e->P.tau > 0) { double x = need / (v * e->P.tau); tj = x >= 1 ? rem : -e->P.tau * log(1 - x); } else tj = need / v;
        pos = e->st[j]; rem -= tj; if (rem <= e->P.D) break; rem -= e->P.D; j++;
        while (j < e->ns && e->st[j] <= pos + 3) j++;
    }
    return fmin(pos, e->len);
}
static int nc_tick(NC *e, double now) {
    if (e->n == 0) return 0;
    int tele = 0;
    if (e->snap || !e->hasK) {
        double p = nc_predict(e, now);
        e->a0 = e->a1 = p; e->vel = (nc_predict(e, now + 1) - p); e->t0 = now; e->hasK = 1; e->snap = 0; return 0;
    }
    double d = e->a0 + (e->a1 - e->a0) * uK(e->t0, now), vel = e->vel, a0 = d, h = 0.05;
    double cap = fmax(e->P.cap, 1.6 * fmax(0, e->k.v)), w = e->P.w, pmax = -1e9, gateS = -1;
    if (e->P.gate && e->st) { int j = 0; while (j < e->ns && e->st[j] <= e->lastS + 3) j++; if (j < e->ns) gateS = e->st[j]; }
    for (int i = 0; i < 21; i++) {
        double t = now + i * h, p = nc_predict(e, t), vp = (nc_predict(e, t + 0.2) - p) / 0.2, err = p - d;
        if (p > pmax) pmax = p;
        if (err > 600 || err < -300) { d = p; vel = vp; a0 = p; tele = 1; continue; }
        double acc = w * w * err + 2 * w * (vp - vel);
        if (acc > e->P.amax) acc = e->P.amax; if (acc < -e->P.dmax) acc = -e->P.dmax;
        vel += acc * h; if (vel < 0) { if (err < -10 && e->P.back > 0) { if (vel < -e->P.back) vel = -e->P.back; } else vel = 0; } if (vel > cap) vel = cap;
        d += vel * h;
        if (e->P.noPass == 1 && d > pmax && d > a0) { d = fmax(a0, pmax); if (vel > 0) vel = fmin(vel, fmax(0, vp)); }
        if (e->P.noPass == 2 && gateS > 0 && d > gateS && d > a0) { d = fmax(a0, gateS); vel = 0; }
    }
    if (d > e->len) d = e->len;
    e->t0 = now; e->a0 = a0; e->a1 = d; e->vel = vel;
    return tele;
}

// ---------- statistici ----------
#define NB 4001
typedef struct {
    long n, nm, nap; long hall[NB], hmov[NB], happ[NB], habs[NB], habsm[NB];
    double sum, summ; long ahead25, behind100, ahead25m, freeze, phantom, nstill, nfast, tele; double secs;
    long hacc[200]; long nacc;
    long nx, nxm; long hx[NB], hxm[NB]; double sumx, sumxm; long xahead25, xbehind100, xahead25m;
    long nage[8]; long hage[8][NB]; double sage[8];
    long nst[2]; long hst[2][NB]; double sst[2];
    long napx, fpass; double backm;
} Stats;
static void add(long *h, double e) { int b = (int)lround(e) + 2000; if (b < 0) b = 0; if (b >= NB) b = NB - 1; h[b]++; }
static double pct(const long *h, long n, double q) { long k = (long)(q * n), c = 0; for (int b = 0; b < NB; b++) { c += h[b]; if (c > k) return b - 2000; } return 2000; }

static void record(Stats *S, double d, double dspeed, double s, double v, const Seg *g) {
    double e = d - s; S->n++; add(S->hall, e); add(S->habs, fabs(e)); S->sum += e;
    if (e > 25) S->ahead25++; if (e < -100) S->behind100++;
    if (v > 2) { S->nm++; add(S->hmov, e); add(S->habsm, fabs(e)); S->summ += e; if (e > 25) S->ahead25m++; }
    if (v > 4) { S->nfast++; if (dspeed < 0.3) S->freeze++; }
    if (v < 0.3) { S->nstill++; if (dspeed > 2) S->phantom++; }
    // apropierea de o stație (cine așteaptă în stație vede asta): 0–300 m înainte de următoarea stație, în mers
    if (g->stops && v > 2) { for (int j = 0; j < g->ns; j++) if (g->stops[j] > s) { if (g->stops[j] - s <= 300) { S->nap++; add(S->happ, fabs(e)); } break; } }
}

static void record_exact(Stats *S, double d, double s, double v, double age, double vk, const Seg *g) {
    if (g->stops) for (int j = 0; j < g->ns; j++) if (g->stops[j] > s + 5) { if (g->stops[j] - s <= 300) { S->napx++; if (d > g->stops[j] + 10) S->fpass++; } break; }
    double e = d - s; S->nx++; add(S->hx, fabs(e)); S->sumx += e; if (e > 25) S->xahead25++; if (e < -100) S->xbehind100++;
    if (v > 2) { S->nxm++; add(S->hxm, fabs(e)); S->sumxm += e; if (e > 25) S->xahead25m++; }
    int b = age < 5 ? 0 : age < 10 ? 1 : age < 15 ? 2 : age < 20 ? 3 : age < 25 ? 4 : age < 35 ? 5 : age < 60 ? 6 : 7;
    S->nage[b]++; add(S->hage[b], fabs(e)); S->sage[b] += e;
    int st = vk < 0.5 ? 0 : 1; S->nst[st]++; add(S->hst[st], fabs(e)); S->sst[st] += e;
}
static void report_exact(const char *name, Stats *S, int detail) {
    printf("%-34s EXACT |e| p50 %4.0f p90 %4.0f p99 %4.0f medie %+6.1f | în mers p50 %4.0f p90 %4.0f medie %+6.1f | înainte>25m %4.1f%% (în mers %4.1f%%) înapoi>100m %4.1f%%\n",
        name, pct(S->hx, S->nx, .5), pct(S->hx, S->nx, .9), pct(S->hx, S->nx, .99), S->sumx / S->nx,
        pct(S->hxm, S->nxm, .5), pct(S->hxm, S->nxm, .9), S->sumxm / S->nxm,
        100.0 * S->xahead25 / S->nx, 100.0 * S->xahead25m / S->nxm, 100.0 * S->xbehind100 / S->nx);
    printf("   trecere falsă de stație %.2f%% din momentele în apropiere (n%ld) | înapoi %.1f m/h | salturi/h %.2f\n", 100.0 * S->fpass / (S->napx ? S->napx : 1), S->napx, S->backm / (S->secs / 3600), S->tele / (S->secs / 3600));
    if (!detail) return;
    const char *ab[8] = {"<5s","5-10","10-15","15-20","20-25","25-35","35-60",">60"};
    printf("   vechimea datelor:"); for (int b = 0; b < 8; b++) if (S->nage[b]) printf(" %s: n%ld p50 %.0f p90 %.0f medie %+.0f |", ab[b], S->nage[b], pct(S->hage[b], S->nage[b], .5), pct(S->hage[b], S->nage[b], .9), S->sage[b] / S->nage[b]); printf("\n");
    printf("   la ultima poziție: oprit n%ld p50 %.0f p90 %.0f medie %+.0f | în mers n%ld p50 %.0f p90 %.0f medie %+.0f\n",
        S->nst[0], pct(S->hst[0], S->nst[0], .5), pct(S->hst[0], S->nst[0], .9), S->sst[0] / (S->nst[0] ? S->nst[0] : 1),
        S->nst[1], pct(S->hst[1], S->nst[1], .5), pct(S->hst[1], S->nst[1], .9), S->sst[1] / (S->nst[1] ? S->nst[1] : 1));
}
static void report(const char *name, Stats *S) {
    printf("%-34s |e| p50 %5.0f p90 %5.0f p99 %5.0f | în mers: |e| p50 %5.0f p90 %5.0f, medie %+6.1f | apropiere stație p50 %4.0f p90 %4.0f | înainte>25m %4.1f%% înapoi>100m %4.1f%% | îngheț %4.1f%% fantomă %4.1f%% | salturi/h %.2f | acc p99 %.1f\n",
           name, pct(S->habs, S->n, .5), pct(S->habs, S->n, .9), pct(S->habs, S->n, .99),
           pct(S->habsm, S->nm, .5), pct(S->habsm, S->nm, .9), S->summ / S->nm,
           pct(S->happ, S->nap, .5), pct(S->happ, S->nap, .9),
           100.0 * S->ahead25 / S->n, 100.0 * S->behind100 / S->n, 100.0 * S->freeze / S->nfast, 100.0 * S->phantom / S->nstill,
           S->tele / (S->secs / 3600), S->nacc ? (double)({ long k = (long)(0.99 * S->nacc), c = 0; int b = 0; for (; b < 200; b++) { c += S->hacc[b]; if (c > k) break; } b * 0.1; }) : 0);
}

static unsigned long long rng = 88172645463325252ULL;
static double frand(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (rng >> 11) * (1.0 / 9007199254740992.0); }

static void run_v0(double maxLag, Stats *S) {
    memset(S, 0, sizeof *S); rng = 88172645463325252ULL;
    for (int gi = 0; gi < nsegs; gi++) {
        Seg *g = &segs[gi]; Truth tr; truth_init(&tr, g);
        KQ = 6; KR = 16;
        V0 e; memset(&e, 0, sizeof e); e.lag = 15; e.maxLag = maxLag; e.snap = 1; e.len = g->len;
        double start = g->p[0].ta, end = g->p[g->n - 1].tg, T = floor(start) + frand(); int ip = 0; double prevSpeed = -1;
        for (; T < end; T += 1.0) {
            while (ip < g->n && g->p[ip].ta <= T) { v0_update(&e, g->p[ip].tg, g->p[ip].ta, g->p[ip].s); ip++; }
            if (e.nf == 0) continue;
            S->tele += v0_tick(&e, T); S->secs += 1;
            double speed = (e.a1 - e.a0) / 1.05;
            if (prevSpeed >= 0) { int b = (int)(fabs(speed - prevSpeed) * 10); if (b > 199) b = 199; S->hacc[b]++; S->nacc++; }
            prevSpeed = speed;
            double Te = T + 0.5, s, v; if (T - start < 60) continue;
            if (truth_at(&tr, Te, &s, &v)) record(S, e.a0 + (e.a1 - e.a0) * uK(e.t0, Te), speed, s, v, g);
            for (int k = 1; k + 1 < g->n; k++) { double tk = g->p[k].tg; if (tk < T || tk >= T + 1) continue;
                double vv = (tr.s[k+1] - tr.s[k-1]) / (tr.t[k+1] - tr.t[k-1]); if (tr.t[k+1] - tr.t[k-1] > 60) continue;
                record_exact(S, e.a0 + (e.a1 - e.a0) * uK(e.t0, tk), tr.s[k], vv, tk - e.ft[e.nf - 1], e.k.v, g); }
        }
        free(tr.t); free(tr.s);
    }
}
static void run_nc(NCP P, Stats *S) {
    memset(S, 0, sizeof *S); rng = 88172645463325252ULL;
    for (int gi = 0; gi < nsegs; gi++) {
        Seg *g = &segs[gi]; Truth tr; truth_init(&tr, g);
        KQ = P.q; KR = P.r;
        NC e; memset(&e, 0, sizeof e); e.P = P; e.snap = 1; e.stillT = -1; e.len = g->len; e.st = g->stops; e.ns = g->ns;
        double start = g->p[0].ta, end = g->p[g->n - 1].tg, T = floor(start) + frand(); int ip = 0; double prevSpeed = -1;
        for (; T < end; T += 1.0) {
            while (ip < g->n && g->p[ip].ta <= T) { nc_update(&e, g->p[ip].tg, g->p[ip].ta, g->p[ip].s); ip++; }
            if (e.n == 0) continue;
            S->tele += nc_tick(&e, T); S->secs += 1;
            double speed = (e.a1 - e.a0) / 1.05; if (speed < 0) S->backm += -speed * 1.0;
            if (prevSpeed >= 0) { int b = (int)(fabs(speed - prevSpeed) * 10); if (b > 199) b = 199; S->hacc[b]++; S->nacc++; }
            prevSpeed = speed;
            double Te = T + 0.5, s, v; if (T - start < 60) continue;
            if (truth_at(&tr, Te, &s, &v)) record(S, e.a0 + (e.a1 - e.a0) * uK(e.t0, Te), speed, s, v, g);
            for (int k = 1; k + 1 < g->n; k++) { double tk = g->p[k].tg; if (tk < T || tk >= T + 1) continue;
                double vv = (tr.s[k+1] - tr.s[k-1]) / (tr.t[k+1] - tr.t[k-1]); if (tr.t[k+1] - tr.t[k-1] > 60) continue;
                record_exact(S, e.a0 + (e.a1 - e.a0) * uK(e.t0, tk), tr.s[k], vv, tk - e.lastT, e.k.v, g); }
        }
        free(tr.t); free(tr.s);
    }
}

int main(int argc, char **argv) {
    if (argc > 1) DIR = argv[1];
    load();
    long pts = 0; for (int i = 0; i < nsegs; i++) pts += segs[i].n;
    printf("segmente %d, poziții pe traseu %ld\n", nsegs, pts);
    Stats S;
    run_v0(22, &S); report("V0 azi (întârziere ≤22 s)", &S); report_exact("V0 azi", &S, 1);

    NCP base = { .H = 30, .tau = 0, .stops = 1, .D = 12, .w = 1.2, .amax = 2.5, .dmax = 4, .fromRaw = 0, .cap = 18, .back = 0, .alpha = 1, .depart = 0, .Ddep = 15, .vdep = 6, .q = 6, .r = 16, .name = "" };
    struct { const char *n; NCP p; } V[64]; int nv = 0;
#define VAR(label, ...) do { NCP p = base; __VA_ARGS__; V[nv].n = label; V[nv].p = p; nv++; } while (0)
    VAR("NC stații D12 (prima variantă)", (void)0);
    VAR("NC ALES: poartă, frânare, a.9", p.gate = 1, p.gmax = 1e9, p.noPass = 2, p.brake = 1.5, p.amax = 3, p.dmax = 5, p.alpha = 0.9);
    for (int i = 0; i < nv; i++) { run_nc(V[i].p, &S); report(V[i].n, &S); report_exact(V[i].n, &S, 1); }
    return 0;
}
