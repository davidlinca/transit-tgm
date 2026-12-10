// Transit TGM – funcții comune paginilor de statistică (Punctualitate, Raport).
// Fără dependențe: citește din Supabase prin REST cu cheia publică (doar funcții de citire).
'use strict';

const TGM = (() => {
  const SB_URL = 'https://bsnolotunngmugfkmjzr.supabase.co';
  const SB_KEY = 'sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt';
  const H = { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}` };

  async function rpc(fn, args = {}) {
    const r = await fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: { ...H, 'Content-Type': 'application/json' }, body: JSON.stringify(args) });
    const b = await r.json().catch(() => null);
    if (!r.ok) throw new Error(b?.message || `eroare ${r.status}`);
    return b;
  }
  async function get(path) {
    const r = await fetch(`${SB_URL}/rest/v1/${path}`, { headers: H });
    if (!r.ok) throw new Error(`eroare ${r.status}`);
    return r.json();
  }

  // ——— formatare în română ———
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const dec = (x, max = 1, min = 0) => (+x).toLocaleString('ro-RO', { minimumFractionDigits: min, maximumFractionDigits: max });
  const pct = (x, d = 1) => x == null ? '–' : dec(x, d, d) + '%';
  const pct0 = (x) => x == null ? '–' : Math.round(+x) + '%';
  const int = (x) => x == null ? '–' : Math.round(+x).toLocaleString('ro-RO');
  // „1 punct”, „3,8 puncte”, „20 de plecări” – regula lui „de” din română
  function plural(n, one, many, withNumber = true) {
    const v = Math.abs(+n), isInt = Number.isInteger(v);
    const word = isInt && v === 1 ? one : many;
    const de = isInt && v >= 20 && (v % 100 === 0 || v % 100 >= 20) ? 'de ' : '';
    return withNumber ? `${isInt ? int(v) : dec(v)} ${de}${word}` : word;
  }
  const delay = (s) => {
    if (s == null) return '–';
    const a = Math.abs(+s), sign = s < 0 ? '−' : s > 0 ? '+' : '';
    return sign + (a < 60 ? Math.round(a) + ' s' : dec(a / 60, 1, 1) + ' min');
  };
  const hh = (h) => String(h).padStart(2, '0') + ':00';
  const MONTHS = ['ianuarie', 'februarie', 'martie', 'aprilie', 'mai', 'iunie', 'iulie', 'august', 'septembrie', 'octombrie', 'noiembrie', 'decembrie'];
  const dayLabel = (iso) => { const [y, m, d] = iso.split('-').map(Number); return `${d} ${MONTHS[m - 1]}`; };
  const monthLabel = (ym) => { const [y, m] = ym.split('-').map(Number); return `${MONTHS[m - 1]} ${y}`; };
  const todayRO = () => new Date().toLocaleDateString('sv-SE', { timeZone: 'Europe/Bucharest' });
  const nowRO = () => new Date().toLocaleTimeString('ro-RO', { timeZone: 'Europe/Bucharest', hour: '2-digit', minute: '2-digit' });

  function inkOn(hex) {
    const h = (hex || '#94A3B8').replace('#', '');
    const [r, g, b] = [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16) / 255).map((c) => c <= .03928 ? c / 12.92 : ((c + .055) / 1.055) ** 2.4);
    return .2126 * r + .7152 * g + .0722 * b > .4 ? '#111' : '#fff';
  }
  // insigna liniei: numărul în culoarea liniei, ca pe fruntea autobuzului
  function lineBadge(name, color, href) {
    const style = `background:${esc(color || '#94A3B8')};color:${inkOn(color)}`;
    return href
      ? `<a class="line" href="${esc(href)}" style="${style}" aria-label="Linia ${esc(name)}, deschide raportul liniei">${esc(name)}</a>`
      : `<span class="line" style="${style}" aria-label="Linia ${esc(name)}">${esc(name)}</span>`;
  }

  // diferența față de un reper, cu tonul ei (mai bine / mai rău / la fel)
  function change(cur, base, kind, higherIsBetter) {
    if (cur == null || base == null) return null;
    const d = +cur - +base, a = Math.abs(d);
    const flat = kind === 'pct' ? a < 0.5 : a < 10;
    const tone = flat ? 'flat' : (d > 0) === higherIsBetter ? 'good' : 'bad';
    const arrow = flat ? '' : d > 0 ? '↑ ' : '↓ ';
    const amount = kind === 'pct' ? plural(Math.round(a * 10) / 10, 'punct', 'puncte') : a < 60 ? `${Math.round(a)} s` : `${dec(a / 60, 1, 1)} min`;
    return { d, tone, html: `<span class="chg ${tone}">${flat ? 'la fel' : arrow + amount}</span>` };
  }

  // ——— graficul pe ore: întârziate în sus, plecate înainte de orar în jos; restul până la 100% = la timp ———
  function hourChart(box, rows, opts = {}) {
    const lateMin = opts.lateMin ?? '3', earlyMin = opts.earlyMin ?? '1';
    rows = (rows || []).filter((r) => r.passages >= (opts.minPassages ?? 20));
    if (!rows.length) { box.innerHTML = '<div class="empty">Nu sunt încă destule plecări măsurate.</div>'; return; }
    const W = Math.max(300, Math.round(box.clientWidth || 960)), narrow = W < 600;
    const Ht = narrow ? 280 : 320, L = 40, R = 4, T = 28, B = 48, P = Ht - T - B;
    const maxLate = Math.max(...rows.map((r) => +r.pct_late)), maxEarly = Math.max(...rows.map((r) => +r.pct_early));
    const upTop = Math.max(20, Math.ceil(maxLate / 20) * 20), downBot = Math.max(20, Math.ceil(maxEarly / 20) * 20);
    const total = upTop + downBot, y0 = T + P * upTop / total, k = P / total;
    const step = (W - L - R) / rows.length, bw = Math.min(28, step * .62), every = step < 22 ? 2 : 1;
    const lateRank = [...rows].sort((a, b) => b.pct_late - a.pct_late).filter((r) => r.pct_late >= 25).slice(0, 3).map((r) => r.hour);
    const earlyRank = [...rows].sort((a, b) => b.pct_early - a.pct_early).filter((r) => r.pct_early >= 15).slice(0, 2).map((r) => r.hour);
    const bar = (x, yA, yB, up, fill) => {
      const h = Math.abs(yB - yA); if (h < .5) return '';
      const r = Math.min(3, h, bw / 2);
      return up
        ? `<path d="M${x},${yA} V${yB + r} Q${x},${yB} ${x + r},${yB} H${x + bw - r} Q${x + bw},${yB} ${x + bw},${yB + r} V${yA} Z" fill="${fill}"/>`
        : `<path d="M${x},${yA} V${yB - r} Q${x},${yB} ${x + r},${yB} H${x + bw - r} Q${x + bw},${yB} ${x + bw},${yB - r} V${yA} Z" fill="${fill}"/>`;
    };
    const desc = `Pe ore: ce parte din plecări au întârziat peste ${lateMin} min (în sus) și ce parte au plecat cu peste ${earlyMin} min înainte de orar (în jos).`;
    let s = `<svg viewBox="0 0 ${W} ${Ht}" width="${W}" height="${Ht}" role="group" aria-label="${esc(desc)}">`;
    for (let v = 20; v <= upTop; v += 20) s += `<line x1="${L}" x2="${W - R}" y1="${y0 - v * k}" y2="${y0 - v * k}" stroke="var(--grid)"/><text class="ax" x="${L - 8}" y="${y0 - v * k + 4}" text-anchor="end">${v}%</text>`;
    for (let v = 20; v <= downBot; v += 20) s += `<line x1="${L}" x2="${W - R}" y1="${y0 + v * k}" y2="${y0 + v * k}" stroke="var(--grid)"/><text class="ax" x="${L - 8}" y="${y0 + v * k + 4}" text-anchor="end">${v}%</text>`;
    s += `<text class="ax-title" x="${L}" y="${T - 12}">întârziate, peste ${esc(lateMin)} min</text>`;
    s += `<text class="ax-title" x="${L}" y="${Ht - 4}">înainte de orar, peste ${esc(earlyMin)} min</text>`;
    s += '<g role="list">';
    rows.forEach((r, i) => {
      const x = L + i * step + (step - bw) / 2, late = +r.pct_late, early = +r.pct_early, partial = opts.partialHour === r.hour;
      const label = `${hh(r.hour)}${partial ? ' (ora în curs)' : ''}: ${pct0(r.pct_on_time)} la timp, ${pct0(late)} întârziate, ${pct0(early)} înainte de orar, din ${plural(r.passages, 'plecare', 'plecări')}`;
      s += `<g class="h${partial ? ' partial' : ''}" role="listitem" tabindex="0" data-i="${i}" aria-label="${esc(label)}">`;
      s += `<rect class="hit" x="${L + i * step + 1}" y="${T - 8}" width="${Math.max(1, step - 2)}" height="${P + 16}" rx="6"/>`;
      s += bar(x, y0, y0 - late * k, true, 'var(--late-fill)');
      s += bar(x, y0, y0 + early * k, false, 'var(--early-fill)');
      if (lateRank.includes(r.hour) && step >= 16) s += `<text class="val late" x="${x + bw / 2}" y="${y0 - late * k - 6}" text-anchor="middle">${Math.round(late)}%</text>`;
      if (earlyRank.includes(r.hour) && step >= 16) s += `<text class="val early" x="${x + bw / 2}" y="${y0 + early * k + 14}" text-anchor="middle">${Math.round(early)}%</text>`;
      if (i % every === 0) s += `<text class="ax" x="${x + bw / 2}" y="${T + P + 16}" text-anchor="middle">${String(r.hour).padStart(2, '0')}</text>`;
      s += '</g>';
    });
    s += `</g><line x1="${L}" x2="${W - R}" y1="${y0}" y2="${y0}" stroke="var(--ink-3)" stroke-width="1"/>`;
    s += `</svg><div class="tip" aria-hidden="true"></div>`;
    box.innerHTML = s;

    const tip = box.querySelector('.tip');
    const show = (g) => {
      const r = rows[+g.dataset.i], partial = opts.partialHour === r.hour;
      tip.innerHTML = `<div class="t">${hh(r.hour)}–${String(r.hour).padStart(2, '0')}:59${partial ? ' · ora în curs' : ''}</div>
        <div class="r">la timp <b>${pct(r.pct_on_time)}</b></div>
        <div class="r">întârziate ${pct(r.pct_late)} · înainte de orar ${pct(r.pct_early)}</div>
        <div class="r">întârziere tipică ${delay(r.median_delay_s)} · ${plural(r.passages, 'plecare', 'plecări')}</div>`;
      const bb = box.getBoundingClientRect(), gb = g.getBoundingClientRect();
      tip.style.left = Math.min(Math.max(0, gb.left - bb.left + gb.width / 2 - 110), bb.width - 230) + 'px';
      tip.style.top = (narrow ? 0 : 8) + 'px'; tip.style.opacity = 1;
    };
    box.querySelectorAll('.h').forEach((g) => {
      g.addEventListener('pointerenter', () => show(g)); g.addEventListener('focus', () => show(g));
      g.addEventListener('pointerleave', () => { tip.style.opacity = 0; }); g.addEventListener('blur', () => { tip.style.opacity = 0; });
    });
  }
  // redesenare la schimbarea lățimii (graficul e desenat la lățimea reală, ca textul să rămână lizibil)
  function redrawOnResize(fn) {
    let t = null, w = window.innerWidth;
    addEventListener('resize', () => { if (Math.abs(window.innerWidth - w) < 8) return; w = window.innerWidth; clearTimeout(t); t = setTimeout(fn, 150); });
  }

  function hoursTable(table, rows) {
    table.innerHTML = `<caption class="sr">Punctualitatea pe ore</caption>
      <thead><tr><th scope="col">Ora</th><th scope="col" class="num">Plecări</th><th scope="col" class="num">La timp</th>
      <th scope="col" class="num">Întârziate</th><th scope="col" class="num">Înainte de orar</th><th scope="col" class="num">Întârziere tipică</th></tr></thead>
      <tbody>${(rows || []).map((r) => `<tr><th scope="row">${hh(r.hour)}</th><td class="num">${int(r.passages)}</td><td class="num">${pct(r.pct_on_time)}</td>
        <td class="num">${pct(r.pct_late)}</td><td class="num">${pct(r.pct_early)}</td><td class="num">${delay(r.median_delay_s)}</td></tr>`).join('')}</tbody>`;
  }

  // ——— tabel sortabil, accesibil (butoane în capul de coloană, aria-sort, focusul rămâne pe buton) ———
  function sortableTable(table, rows, cols, state, caption) {
    const render = () => {
      const col = cols.find((c) => c.key === state.key) || cols[0];
      const val = col.sort || ((r) => r[col.key]);
      const sorted = [...rows].sort((a, b) => {
        const x = val(a), y = val(b);
        if (x == null && y == null) return 0; if (x == null) return 1; if (y == null) return -1;
        return state.dir * (typeof x === 'string' ? x.localeCompare(y, 'ro', { numeric: true }) : x - y);
      });
      table.innerHTML = `<caption class="sr">${esc(caption)}, ordonat după ${esc(col.label)}</caption>
        <thead><tr>${cols.map((c) => `<th scope="col" class="${c.num ? 'num' : ''}"${state.key === c.key ? ` aria-sort="${state.dir > 0 ? 'ascending' : 'descending'}"` : ''}>
          <button type="button" data-k="${c.key}">${esc(c.label)}${state.key === c.key ? `<span aria-hidden="true">${state.dir > 0 ? '↑' : '↓'}</span>` : ''}</button></th>`).join('')}</tr></thead>
        <tbody>${sorted.map((r) => `<tr>${cols.map((c, i) => i === 0 ? `<th scope="row">${c.cell(r)}</th>` : `<td class="${c.num ? 'num' : ''} ${c.cls || ''}">${c.cell(r)}</td>`).join('')}</tr>`).join('')}</tbody>`;
      table.querySelectorAll('th button').forEach((b) => b.onclick = () => {
        const c = cols.find((x) => x.key === b.dataset.k);
        state.dir = state.key === c.key ? -state.dir : (c.first === 'desc' ? -1 : 1);
        state.key = c.key; render();
        table.querySelector(`th button[data-k="${c.key}"]`).focus();
      });
    };
    render();
  }

  // la tipărire, secțiunile pliate se deschid, apoi revin cum erau
  function printOpensDetails() {
    let opened = [];
    addEventListener('beforeprint', () => { opened = [...document.querySelectorAll('details.print-open:not([open])')]; opened.forEach((d) => d.open = true); });
    addEventListener('afterprint', () => { opened.forEach((d) => d.open = false); opened = []; });
  }

  return { rpc, get, esc, dec, pct, pct0, int, plural, delay, hh, dayLabel, monthLabel, todayRO, nowRO, inkOn, lineBadge, change,
           hourChart, redrawOnResize, hoursTable, sortableTable, printOpensDetails, MONTHS };
})();
