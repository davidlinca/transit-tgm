// ---------- Configurare ----------
const SUPABASE_URL = 'https://bsnolotunngmugfkmjzr.supabase.co';
const SUPABASE_KEY = 'sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt'; // cheie publică (protejată de RLS)
// „clean” = Positron curățat (stil Uber/Bolt: gri deschis, fără puncte de interes, autobuzele ies în evidență)
const STYLES = { clean: 'https://tiles.openfreemap.org/styles/positron', liberty: 'https://tiles.openfreemap.org/styles/liberty', dark: 'https://tiles.openfreemap.org/styles/dark' };
const STYLE_ORDER = ['clean', 'liberty', 'dark'];
const CENTER = [24.5575, 46.5425];
const MODEL_SCALE = 2.2;             // macheta e exagerată ca să se vadă bine (de departe); de aproape tinde spre mărimea reală
const MODEL_MIN_ZOOM = 15;
const STALE_MS = 3 * 60 * 1000;      // autobuz fără poziție nouă de 3 min → îl ascundem

const sb = supabase.createClient(SUPABASE_URL, SUPABASE_KEY);
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;' }[c]));

// ---------- Stare ----------
let styleName = matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'clean';
document.body.classList.toggle('dark', styleName === 'dark');
let mode3d = false, selected = null, follow = false, lineFilter = '';
const routes = new Map();          // route_id → {short_name, color, text_color}
const routeByShort = new Map();
const tracks = new Map();          // vehicle_id → {v}  (ultima stare primită)
const engine = new Motion.MotionEngine(); // mișcare pe traseu + predicție
let platforms = [];
let line = null;                    // linia selectată: { id, patterns, dir } – doar ea apare pe hartă, cu tur/retur                // stații pe sens de mers (partea corectă a drumului) – vezi import-osm-stops
let reviewMode = false;
const CONF = { ridicata: ['#16A34A', 'OSM sigur'], medie: ['#D97706', 'OSM – de verificat'], estimata: ['#2563EB', 'estimat: dreapta sensului de mers'], scazuta: ['#DC2626', 'punct GTFS original'] };
let shapeCache = new Map();

// ---------- Hartă (MapLibre GL + OpenFreeMap: OpenMapTiles / OpenStreetMap) ----------
const map = new maplibregl.Map({ container: 'map', style: STYLES[styleName], center: CENTER, zoom: 13, maxPitch: 75, attributionControl: { compact: true } });
map.addControl(new maplibregl.NavigationControl({ visualizePitch: true, showZoom: false }), 'bottom-right');
const geolocate = new maplibregl.GeolocateControl({ positionOptions: { enableHighAccuracy: true, maximumAge: 5000 }, trackUserLocation: true, showUserLocation: true, showAccuracyCircle: true });
map.addControl(geolocate, 'bottom-right');
map.on('style.load', addLayers);

document.getElementById('btn3d').onclick = (e) => {
  mode3d = !mode3d;
  e.currentTarget.classList.toggle('on', mode3d);
  e.currentTarget.textContent = mode3d ? '2D' : '3D';
  map.easeTo({ pitch: mode3d ? 62 : 0, bearing: mode3d ? -25 : 0, zoom: mode3d ? Math.max(map.getZoom(), 16.2) : map.getZoom(), duration: 1000 });
};
document.getElementById('btnStyle').onclick = () => {
  styleName = STYLE_ORDER[(STYLE_ORDER.indexOf(styleName) + 1) % STYLE_ORDER.length];
  document.body.classList.toggle('dark', styleName === 'dark');
  map.setStyle(STYLES[styleName]);
};
document.getElementById('btnLocate').onclick = () => geolocate.trigger();
document.getElementById('btnReview').onclick = (e) => {
  reviewMode = !reviewMode;
  e.currentTarget.classList.toggle('on', reviewMode);
  document.body.classList.toggle('reviewing', reviewMode);
  if (map.getLayer('stops')) map.setLayoutProperty('stops', 'icon-image', stopIconExpr());
  if (reviewMode && map.getZoom() < 15) map.easeTo({ zoom: 15, duration: 600 });
  renderCard();
};
document.getElementById('lineFilter').onchange = (e) => selectLine(e.target.value);

let handlersBound = false;
const EMPTY = { type: 'FeatureCollection', features: [] };
// Harta de bază, mai liniștită: fără puncte de interes (magazine, restaurante); pe „clean” culori calde, discrete
function tidyBaseStyle() {
  const clean = styleName === 'clean';
  for (const l of map.getStyle().layers) {
    const sl = l['source-layer'];
    if (sl === 'poi' || sl === 'aerodrome_label' || /poi/.test(l.id)) { map.setLayoutProperty(l.id, 'visibility', 'none'); continue; }
    if (!clean) continue;
    try {
      if (l.type === 'background') map.setPaintProperty(l.id, 'background-color', '#F2F3F5');
      else if (l.type === 'fill' && sl === 'water') map.setPaintProperty(l.id, 'fill-color', '#C6DCF2');
      else if (l.type === 'fill' && (sl === 'park' || (sl === 'landcover' && /wood|grass|park/.test(l.id)))) {
        map.setPaintProperty(l.id, 'fill-color', '#DDEFD9'); map.setPaintProperty(l.id, 'fill-opacity', 1);
      }
      else if (l.type === 'fill' && sl === 'building') map.setPaintProperty(l.id, 'fill-color', '#E4E6EA');
      else if (l.type === 'line' && sl === 'transportation' && !/casing|rail|path|ferry/.test(l.id)) map.setPaintProperty(l.id, 'line-color', '#FFFFFF');
      else if (l.type === 'line' && sl === 'transportation' && /casing/.test(l.id)) map.setPaintProperty(l.id, 'line-color', '#D9DDE3');
    } catch { /* stratul nu are proprietatea – îl lăsăm */ }
  }
}

function addLayers() {
  const dark = styleName === 'dark';
  tidyBaseStyle();
  map.addSource('shapes', { type: 'geojson', data: EMPTY });
  map.addSource('stops', { type: 'geojson', data: stopsGeo() });
  map.addSource('vehicles', { type: 'geojson', data: EMPTY });
  map.addSource('models', { type: 'geojson', data: EMPTY });

  map.addLayer({ id: 'shape-casing', type: 'line', source: 'shapes', layout: { 'line-cap': 'round', 'line-join': 'round' },
    paint: { 'line-color': dark ? '#000' : '#fff', 'line-width': ['case', ['get', 'active'], 9, 6], 'line-opacity': ['case', ['get', 'active'], .85, .35] } });
  map.addLayer({ id: 'shape-line', type: 'line', source: 'shapes', layout: { 'line-cap': 'round', 'line-join': 'round' },
    paint: { 'line-color': ['get', 'color'], 'line-width': ['case', ['get', 'active'], 5, 3], 'line-opacity': ['case', ['get', 'active'], 1, .35] } });
  // săgeți pe traseu, în sensul de mers
  if (!map.hasImage('route-arrow')) map.addImage('route-arrow', arrowIcon(), { pixelRatio: 2 });
  map.addLayer({ id: 'shape-arrows', type: 'symbol', source: 'shapes', filter: ['get', 'active'],
    layout: { 'symbol-placement': 'line', 'symbol-spacing': 90, 'icon-image': 'route-arrow', 'icon-size': .55,
              'icon-allow-overlap': true, 'icon-ignore-placement': true, 'icon-rotation-alignment': 'map' } });

  // Clădiri 3D pe stilurile care nu le au (Liberty le are deja)
  if (styleName !== 'liberty' && map.getSource('openmaptiles')) {
    map.addLayer({ id: 'tgm-buildings-3d', type: 'fill-extrusion', source: 'openmaptiles', 'source-layer': 'building', minzoom: 14,
      paint: { 'fill-extrusion-color': dark ? '#2A3440' : '#E5E7EB', 'fill-extrusion-height': ['get', 'render_height'],
               'fill-extrusion-base': ['get', 'render_min_height'], 'fill-extrusion-opacity': .85 } });
  }

  // Stațiile: câte un marcaj pe fiecare sens de mers, cu săgeată în direcția de mers
  addStopIcons(dark);
  map.addLayer({ id: 'stops', type: 'symbol', source: 'stops', minzoom: 13.5,
    layout: { 'icon-image': stopIconExpr(), 'icon-rotate': ['get', 'bearing'], 'icon-rotation-alignment': 'map', 'icon-pitch-alignment': 'map',
              'icon-size': ['interpolate', ['linear'], ['zoom'], 13.5, .42, 17, .9], 'icon-allow-overlap': true, 'icon-ignore-placement': true } });
  map.addLayer({ id: 'stop-names', type: 'symbol', source: 'stops', minzoom: 16.3,
    layout: { 'text-field': ['get', 'name'], 'text-font': ['Noto Sans Regular'], 'text-size': 11, 'text-offset': [0, 1.4], 'text-anchor': 'top', 'text-optional': true },
    paint: { 'text-color': dark ? '#CBD5E1' : '#334155', 'text-halo-color': dark ? '#0B1015' : '#fff', 'text-halo-width': 1.5 } });

  // Macheta 3D a autobuzului: umbră pe stradă, apoi caroserie, banda liniei, geamuri, acoperiș cu aer condiționat
  map.addLayer({ id: 'veh-shadow', type: 'fill', source: 'models', minzoom: MODEL_MIN_ZOOM, filter: ['==', ['get', 'kind'], 'shadow'],
    paint: { 'fill-color': '#000', 'fill-opacity': dark ? .35 : .16, 'fill-antialias': true } });
  map.addLayer({ id: 'veh-model', type: 'fill-extrusion', source: 'models', minzoom: MODEL_MIN_ZOOM, filter: ['!=', ['get', 'kind'], 'shadow'],
    paint: { 'fill-extrusion-color': ['get', 'color'], 'fill-extrusion-base': ['get', 'base'], 'fill-extrusion-height': ['get', 'height'],
             'fill-extrusion-opacity': .96, 'fill-extrusion-vertical-gradient': true } });
  // Departe: cerc cu numărul liniei
  map.addLayer({ id: 'veh-halo', type: 'circle', source: 'vehicles', filter: ['==', ['get', 'selected'], true],
    paint: { 'circle-radius': 20, 'circle-color': ['get', 'color'], 'circle-opacity': .25, 'circle-pitch-alignment': 'map' } });
  map.addLayer({ id: 'veh-dot', type: 'circle', source: 'vehicles', maxzoom: MODEL_MIN_ZOOM,
    paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 11, 8, 15, 13], 'circle-color': ['get', 'color'],
             'circle-stroke-color': '#fff', 'circle-stroke-width': 2.5, 'circle-opacity': ['get', 'opacity'], 'circle-stroke-opacity': ['get', 'opacity'] } });
  map.addLayer({ id: 'veh-label', type: 'symbol', source: 'vehicles',
    layout: { 'text-field': ['get', 'label'], 'text-font': [styleName === 'liberty' ? 'Noto Sans Bold' : 'Noto Sans Regular'], 'text-size': ['interpolate', ['linear'], ['zoom'], 11, 10, 15, 12, 18, 14],
              'text-allow-overlap': true, 'text-ignore-placement': true,
              'text-offset': ['step', ['zoom'], ['literal', [0, 0]], MODEL_MIN_ZOOM, ['literal', [0, -2.6]]] },
    paint: { 'text-color': ['get', 'textColor'], 'text-opacity': ['get', 'opacity'],
             'text-halo-color': ['step', ['zoom'], 'rgba(0,0,0,0)', MODEL_MIN_ZOOM, ['get', 'color']], 'text-halo-width': 3 } });

  // La capăt: ora plecării sub autobuz (de aproape)
  map.addLayer({ id: 'veh-dep', type: 'symbol', source: 'vehicles', minzoom: 14.5, filter: ['!=', ['get', 'dep'], ''],
    layout: { 'text-field': ['concat', 'pleacă ', ['get', 'dep']], 'text-font': ['Noto Sans Regular'], 'text-size': 11,
              'text-allow-overlap': true, 'text-ignore-placement': true,
              'text-offset': ['step', ['zoom'], ['literal', [0, 1.9]], MODEL_MIN_ZOOM, ['literal', [0, 2.4]]] },
    paint: { 'text-color': dark ? '#E2E8F0' : '#0F172A', 'text-halo-color': dark ? '#0B1015' : '#fff', 'text-halo-width': 2, 'text-opacity': ['get', 'opacity'] } });

  updateRouteShapes();
  applyLineFilter();
  if (handlersBound) return;
  handlersBound = true;
  for (const layer of ['veh-dot', 'veh-model', 'veh-label']) {
    map.on('click', layer, (e) => { e.preventDefault(); select({ kind: 'vehicle', id: e.features[0].properties.id }); });
    map.on('mouseenter', layer, () => map.getCanvas().style.cursor = 'pointer');
    map.on('mouseleave', layer, () => map.getCanvas().style.cursor = '');
  }
  map.on('click', 'stops', (e) => { if (e.defaultPrevented) return; e.preventDefault(); select({ kind: 'stop', id: e.features[0].properties.id }); });
  map.on('mouseenter', 'stops', () => map.getCanvas().style.cursor = 'pointer');
  map.on('mouseleave', 'stops', () => map.getCanvas().style.cursor = '');
}
map.on('click', (e) => { if (!e.defaultPrevented) select(null); });

// ---------- Date: GTFS static + autobuze (Supabase, Realtime) ----------
async function loadStatic() {
  const [r, s, sh] = await Promise.all([
    sb.from('routes_styled').select('route_id,short_name,long_name,display_color,display_text_color,sort_order').order('sort_order'),
    sb.rpc('list_platforms'),
    sb.from('gtfs_shapes').select('shape_id,route_id,coords,display_coords'),
  ]);
  // traseele netezite pentru afișare (fără zig-zag-urile spre punctele stațiilor) – vezi migrarea display_shapes
  for (const x of sh.data ?? []) {
    x.coords = x.display_coords ?? x.coords;
    engine.addShape(x.shape_id, x.coords, x.route_id);
    shapeCache.set(JSON.stringify({ shape: x.shape_id }), [x]);
  }
  const sel = document.getElementById('lineFilter');
  for (const x of r.data ?? []) {
    const route = { id: x.route_id, short: x.short_name, long: x.long_name, color: x.display_color, text: x.display_text_color };
    routes.set(x.route_id, route);
    routeByShort.set(x.short_name, route);
    sel.insertAdjacentHTML('beforeend', `<option value="${esc(x.route_id)}">Linia ${esc(x.short_name)}</option>`);
  }
  platforms = s.data ?? [];
  if (map.getSource('stops')) map.getSource('stops').setData(stopsGeo());
  loadProfiles();
}

// Profilul de mers al traseelor (viteza pe porțiuni + oprirea în stații, pe intervalul orar de acum):
// cu el autobuzele sunt afișate acum, nu cu 18 s în urmă. Se reîncarcă la 10 min (intervalul orar se schimbă).
async function loadProfiles() {
  const { data, error } = await sb.rpc('motion_profiles');
  if (error || !data) return;
  for (const p of data) engine.setProfile(p.shape_id, p.stops);
}
setInterval(() => { if (!document.hidden) loadProfiles(); }, 10 * 60_000);

function routeOf(v) { return routes.get(v.route_id) ?? routeByShort.get(v.route_short_name) ?? null; }

// Câmpurile pe care le decide serverul (cursa potrivită, traseul, sensul). Rândul brut din Realtime vine direct din
// feed, unde cursa e adesea veche (altă cursă, uneori sensul opus) – de aici le luăm doar poziția.
const FEED_ONLY = ['trip_id', 'shape_id', 'direction_id', 'headsign'];

function ingest(row, raw = false) {
  if (Date.now() - Date.parse(row.gps_ts) > STALE_MS) { tracks.delete(row.vehicle_id); engine.remove(row.vehicle_id); return; }
  const prev = tracks.get(row.vehicle_id)?.v;
  const fresh = raw ? Object.fromEntries(Object.entries(row).filter(([k]) => !FEED_ONLY.includes(k))) : row;
  const v = { ...prev, ...fresh };
  tracks.set(v.vehicle_id, { v });
  engine.update({ id: v.vehicle_id, lon: v.lon, lat: v.lat, gpsTime: Date.parse(v.gps_ts), speedKmh: v.speed, bearing: v.bearing,
                  shapeId: v.shape_id && engine.hasShape(v.shape_id) ? v.shape_id : null,
                  routeId: v.route_id ?? routeByShort.get(v.route_short_name)?.id ?? null });
}

async function loadVehicles() {
  const { data, error } = await sb.from('vehicles_live').select('*');
  if (error) return setLive(false, 'Eroare la date');
  const seen = new Set();
  for (const v of data) { seen.add(v.vehicle_id); ingest(v); }
  for (const id of [...tracks.keys()]) if (!seen.has(id)) { tracks.delete(id); engine.remove(id); }
  setLive(true);
}

// Realtime: canalul cade când laptopul adoarme, tabul stă mult în fundal sau rețeaua se schimbă. Fără reconectare,
// harta rămânea doar pe reîncărcarea de la 20 s (autobuze „blocate”, apoi salturi).
let channel = null, channelOk = false, retryTimer = null;
function subscribe() {
  if (channel) sb.removeChannel(channel);
  channelOk = false;
  channel = sb.channel('vehicles')
    .on('postgres_changes', { event: '*', schema: 'public', table: 'vehicles_latest' }, (p) => { if (p.new?.vehicle_id) ingest(p.new, true); })
    .subscribe((status) => {
      channelOk = status === 'SUBSCRIBED';
      if (channelOk) { clearTimeout(retryTimer); setLive(true); return; }
      if (['CHANNEL_ERROR', 'TIMED_OUT', 'CLOSED'].includes(status) && !document.hidden) {
        clearTimeout(retryTimer); retryTimer = setTimeout(subscribe, 5000);
      }
    });
}

// Revenire în pagină: datele proaspete imediat, autobuzele mutate direct la locul lor (nu „aleargă” să recupereze)
async function resume() {
  engine.resync();
  await loadVehicles();
  engine.resync();
  if (!channelOk) subscribe();
  if (selected?.kind === 'stop') loadArrivals(selected.id);
}
document.addEventListener('visibilitychange', () => { if (!document.hidden) resume(); });
window.addEventListener('online', resume);
window.addEventListener('pageshow', (e) => { if (e.persisted) resume(); });

function setLive(ok, msg) {
  document.getElementById('liveDot').style.background = ok ? '' : '#DC2626';
  document.getElementById('liveText').textContent = msg ?? (visibleTracks().length === 1 ? "1 autobuz live" : `${visibleTracks().length} autobuze live`);
}

// ---------- Animație ----------
function visibleTracks() { return [...tracks.values()].filter((t) => !lineFilter || routeOf(t.v)?.id === lineFilter); }

// Macheta (inspirată de Ojo/Tranzy): autobuz articulat-scurt de 12 m, colțuri rotunjite (botul mai rotund decât spatele).
// Contur local în metri: f = înainte, r = dreapta; apoi rotit după direcția de mers și mutat la poziție.
function roundedRect(fwd, back, hw, rFront, rBack) {
  const pts = [], arc = (cf, cr, rad, a0) => { for (let k = 0; k <= 4; k++) { const a = a0 + k * Math.PI / 8; pts.push([cf + rad * Math.cos(a), cr + rad * Math.sin(a)]); } };
  arc(fwd - rFront, hw - rFront, rFront, 0);                 // față-dreapta
  arc(-back + rBack, hw - rBack, rBack, Math.PI / 2);        // spate-dreapta
  arc(-back + rBack, -hw + rBack, rBack, Math.PI);           // spate-stânga
  arc(fwd - rFront, -hw + rFront, rFront, Math.PI * 1.5);    // față-stânga
  pts.push(pts[0]);
  return pts;
}
function placeRing(local, lon, lat, bearing, k = MODEL_SCALE) {
  const mLon = 111320 * Math.cos(lat * Math.PI / 180), b = bearing * Math.PI / 180;
  const fx = Math.sin(b), fy = Math.cos(b), rx = Math.cos(b), ry = -Math.sin(b);
  return local.map(([f, r]) => [lon + k * (f * fx + r * rx) / mLon, lat + k * (f * fy + r * ry) / 111320]);
}
// [contur, de la (m), până la (m), culoare | null = culoarea liniei]
const BUS_BODY = roundedRect(6, 6, 1.27, .7, .35), BUS_INSET = roundedRect(5.9, 5.92, 1.2, .62, .3);
const BUS_PARTS = [
  [roundedRect(5.6, 5.6, 1.12, .5, .3), 0, .42, '#111827'],  // roți / fustă
  [BUS_BODY, .42, 1.3, null],                                // caroseria în culoarea liniei
  [BUS_BODY, 1.3, 1.42, '#F8FAFC'],                          // brâu alb
  [BUS_INSET, 1.42, 2.4, '#2B3A4C'],                         // geamuri fumurii, ușor retrase
  [BUS_BODY, 2.4, 2.82, '#F8FAFC'],                          // acoperiș
  [roundedRect(1.2, 2.4, .62, .2, .2), 2.82, 3.12, '#CBD5E1'], // aer condiționat
];
const BUS_SHADOW = roundedRect(6.5, 6.3, 1.6, 1, .8);

// ---------- Machetele nu se calcă una pe alta ----------
// 1) De aproape, macheta se apropie de mărimea reală (×2,2 la zoom 15 → ×1,15 de la zoom 17,5).
// 2) Fiecare autobuz merge pe banda din dreapta → cele din sensuri opuse nu se mai suprapun.
// 3) Cele din același sens prea apropiate (stație, capăt, autobuze „lipite”) stau la coadă, unul în spatele celuilalt.
// Doar afișare: poziția și ETA rămân neatinse; decalajul se schimbă lin (~0,5 s), fără sărituri.
const BUS_LEN = 12, BUS_HALF_W = 1.27, QUEUE_GAP = 1.5;
const busOffset = new Map();   // vehicle_id → [dx, dy] în metri, netezit
function modelScale(zoom) { return Math.min(MODEL_SCALE, Math.max(1.15, MODEL_SCALE - (zoom - MODEL_MIN_ZOOM) * .42)); }
function declutter(items, s) {
  const L = BUS_LEN * s, W2 = 2 * BUS_HALF_W * s + .4 * s, lane = (BUS_HALF_W + .25) * s, keep = L + QUEUE_GAP * s;
  for (const it of items) {
    const br = it.b * Math.PI / 180; it.fx = Math.sin(br); it.fy = Math.cos(br);
    it.ox = it.fy * lane; it.oy = -it.fx * lane;              // banda din dreapta sensului de mers
  }
  for (let pass = 0; pass < 8; pass++) {
    let moved = false;
    for (let i = 0; i < items.length; i++) for (let j = i + 1; j < items.length; j++) {
      const a = items[i], c = items[j];
      const dx = c.x + c.ox - a.x - a.ox, dy = c.y + c.oy - a.y - a.oy;
      if (Math.abs(dx) > keep || Math.abs(dy) > keep) continue;
      const dot = a.fx * c.fx + a.fy * c.fy;
      // axa comună (pentru sens opus întoarcem unul dintre ele)
      const sx = dot >= 0 ? c.fx : -c.fx, sy = dot >= 0 ? c.fy : -c.fy, n = Math.hypot(a.fx + sx, a.fy + sy) || 1;
      const ux = (a.fx + sx) / n, uy = (a.fy + sy) / n, along = dx * ux + dy * uy, side = dy * ux - dx * uy;
      if (Math.abs(dot) < .5) {                                 // se intersectează (colț de stradă): îi depărtăm
        const d = Math.hypot(dx, dy) || .01, need = .55 * L - d;
        if (need <= 0) continue;
        a.ox -= dx / d * need / 2; a.oy -= dy / d * need / 2; c.ox += dx / d * need / 2; c.oy += dy / d * need / 2; moved = true;
      } else if (Math.abs(side) >= W2 || Math.abs(along) >= (dot > 0 ? keep : L) - .01) continue;
      else if (dot > 0) {                                       // același sens: cel din spate stă la coadă
        // ordinea reală (din pozițiile GPS) decide cine e în spate, nu decalajele de până acum
        const aheadC = (c.x - a.x) * ux + (c.y - a.y) * uy >= 0, rear = aheadC ? a : c, need = aheadC ? keep - along : keep + along;
        if (need <= .01) continue;
        rear.ox -= ux * need; rear.oy -= uy * need; moved = true;
      } else {                                                  // sens opus: se dau în lături, fiecare spre dreapta lui
        const need = (W2 - Math.abs(side)) / 2, sg = side >= 0 ? 1 : -1, px = -uy * sg, py = ux * sg;
        a.ox -= px * need; a.oy -= py * need; c.ox += px * need; c.oy += py * need; moved = true;
      }
    }
    if (!moved) break;
  }
  return items;
}

let lastFrame = 0;
function frame(ts) {
  requestAnimationFrame(frame);
  if (ts - lastFrame < 33 || !map.getSource('vehicles')) return; // ~30 fps
  lastFrame = ts;
  const positions = engine.frame(), pts = [], models = [];
  const focusRoute = selected?.kind === 'vehicle' ? routeOf(tracks.get(selected.id)?.v ?? {})?.id : null;
  const zoom = map.getZoom(), showModels = zoom >= MODEL_MIN_ZOOM - .3, s = modelScale(zoom);
  // Decalaje anti-suprapunere, doar pentru machetele din ecran (+ o margine)
  const offsets = new Map();
  if (showModels) {
    const bb = map.getBounds(), c0 = map.getCenter(), mLon = 111320 * Math.cos(c0.lat * Math.PI / 180), items = [];
    const padLon = (bb.getEast() - bb.getWest()) * .2, padLat = (bb.getNorth() - bb.getSouth()) * .2;
    for (const t of visibleTracks()) {
      const p = positions.get(t.v.vehicle_id); if (!p) continue;
      if (p.lon < bb.getWest() - padLon || p.lon > bb.getEast() + padLon || p.lat < bb.getSouth() - padLat || p.lat > bb.getNorth() + padLat) continue;
      items.push({ id: t.v.vehicle_id, x: (p.lon - c0.lng) * mLon, y: (p.lat - c0.lat) * 111320, b: p.bearing ?? 0 });
    }
    for (const it of declutter(items, s)) {
      const cur = busOffset.get(it.id) ?? [it.ox, it.oy];
      cur[0] += (it.ox - cur[0]) * .15; cur[1] += (it.oy - cur[1]) * .15;
      busOffset.set(it.id, cur);
      offsets.set(it.id, [cur[0] / mLon, cur[1] / 111320]);
    }
    for (const id of busOffset.keys()) if (!offsets.has(id)) busOffset.delete(id);
  } else busOffset.clear();
  for (const t of visibleTracks()) {
    const p = positions.get(t.v.vehicle_id); if (!p) continue;
    const off = offsets.get(t.v.vehicle_id);
    const lon = p.lon + (off?.[0] ?? 0), lat = p.lat + (off?.[1] ?? 0);
    const r = routeOf(t.v);
    const color = r?.color ?? '#94A3B8';           // fără linie (garaj, tranzit): gri
    const isSel = selected?.kind === 'vehicle' && selected.id === t.v.vehicle_id;
    // GPS tăcut de peste 1 min: autobuzul continuă estimat, dar mai șters – semn că poziția nu e proaspătă
    const stale = Date.now() - Date.parse(t.v.gps_ts) > 60_000;
    const opacity = ((focusRoute && r?.id !== focusRoute) || !r ? .45 : 1) * (stale ? .6 : 1);
    pts.push({ type: 'Feature', geometry: { type: 'Point', coordinates: [lon, lat] },
      properties: { id: t.v.vehicle_id, label: r ? r.short : '–', color, textColor: r?.text ?? '#fff', selected: isSel, opacity,
                    dep: r && t.v.departs_at ? hhmm(t.v.departs_at) : '' } });
    if (showModels) {
      models.push({ type: 'Feature', geometry: { type: 'Polygon', coordinates: [placeRing(BUS_SHADOW, lon, lat, p.bearing, s)] },
        properties: { id: t.v.vehicle_id, kind: 'shadow' } });
      for (const [shape, b, h, c] of BUS_PARTS)
        models.push({ type: 'Feature', geometry: { type: 'Polygon', coordinates: [placeRing(shape, lon, lat, p.bearing, s)] },
          properties: { id: t.v.vehicle_id, kind: 'body', color: c ?? color, base: b * s, height: h * s } });
    }
    if (isSel && follow) map.easeTo({ center: [lon, lat], duration: 0 });
  }
  map.getSource('vehicles').setData({ type: 'FeatureCollection', features: pts });
  map.getSource('models').setData({ type: 'FeatureCollection', features: models });
}
requestAnimationFrame(frame);

// ---------- Selecție și card ----------
function stopsGeo() {
  return { type: 'FeatureCollection', features: platforms.map((p) => ({ type: 'Feature', geometry: { type: 'Point', coordinates: [p.lon, p.lat] },
    properties: { id: p.platform_id, name: p.name, bearing: p.travel_bearing ?? 0, confidence: p.confidence } })) };
}
// Iconițe desenate pe canvas (fără fonturi externe): cerc + săgeată spre direcția de mers (în sus = nord, rotit pe hartă)
function stopIcon(fill, stroke, accent) {
  const S = 64, c = document.createElement('canvas'); c.width = c.height = S;
  const g = c.getContext('2d');
  g.beginPath(); g.moveTo(S / 2, 3); g.lineTo(S / 2 + 11, 17); g.lineTo(S / 2 - 11, 17); g.closePath(); g.fillStyle = accent; g.fill();
  g.beginPath(); g.arc(S / 2, S / 2 + 4, 17, 0, Math.PI * 2); g.fillStyle = fill; g.fill(); g.lineWidth = 6; g.strokeStyle = accent; g.stroke();
  g.beginPath(); g.arc(S / 2, S / 2 + 4, 5, 0, Math.PI * 2); g.fillStyle = stroke; g.fill();
  return g.getImageData(0, 0, S, S);
}
function addStopIcons(dark) {
  const fill = dark ? '#151C24' : '#fff', ink = dark ? '#E2E8F0' : '#0F172A';
  const icons = { 'stop': ink, 'stop-ridicata': CONF.ridicata[0], 'stop-medie': CONF.medie[0], 'stop-estimata': CONF.estimata[0], 'stop-scazuta': CONF.scazuta[0] };
  for (const [name, accent] of Object.entries(icons)) if (!map.hasImage(name)) map.addImage(name, stopIcon(fill, ink, accent), { pixelRatio: 2 });
}
function stopIconExpr() {
  return reviewMode ? ['concat', 'stop-', ['get', 'confidence']] : 'stop';
}
function badge(r, label, sm) {
  return `<span class="badge${sm ? ' sm' : ''}" style="background:${esc(r?.color ?? '#94A3B8')};color:${esc(r?.text ?? '#fff')}">${esc(label)}</span>`;
}
// Din lista de sosiri: zbor la autobuz, apoi hartă care îl urmărește
function goToVehicle(id) {
  const v = tracks.get(id)?.v;
  const center = engine.position(id) ?? (v ? [v.lon, v.lat] : null);
  if (!center) return;
  select({ kind: 'vehicle', id });
  map.flyTo({ center, zoom: Math.max(map.getZoom(), 16.5), pitch: mode3d ? 62 : map.getPitch(), duration: 1100, essential: true });
  map.once('moveend', () => { if (selected?.kind === 'vehicle' && selected.id === id) { follow = true; renderCard(); } });
}
function select(sel) {
  selected = sel; follow = false;
  renderCard();
  updateRouteShapes();
}
function renderCard() {
  const card = document.getElementById('card');
  if (!selected) {
    if (line) { renderLinePanel(card); card.classList.add('show'); } else card.classList.remove('show');
    return;
  }
  if (selected.kind === 'vehicle') {
    const t = tracks.get(selected.id); if (!t) return select(null);
    const v = t.v, r = routeOf(v);
    const age = Math.round((Date.now() - Date.parse(v.gps_ts)) / 1000);
    // La capăt: cursa următoare (estimată – operatorul nu publică ce autobuz face ce cursă)
    const dep = r && v.departs_at ? hhmm(v.departs_at) : null;
    const status = !r ? ' · nu e în cursă'
      : dep ? ` · la capăt, pleacă la <b>${dep}</b>${v.departs_trip_id === v.trip_id ? '' : ' (estimat)'}`
      : v.at_terminus ? ' · la capăt de linie' : delayText(v.delay_s);
    const toward = dep ? v.departs_headsign : v.headsign;
    card.innerHTML = `<div class="row">${badge(r, r ? r.short : '–')}
      <div class="grow"><div class="title">${!r ? 'Fără linie (garaj sau tranzit)' : toward ? 'spre ' + esc(toward) : esc(v.vehicle_id)}</div>
      <div class="sub">${esc(v.vehicle_id)} · ${v.speed != null ? Math.round(v.speed) + ' km/h · ' : ''}GPS acum ${age} s${status}</div></div>
      <button class="close" onclick="select(null)">✕</button></div>
      <div class="row" style="gap:8px;margin-top:0">
        <button class="btn ${follow ? '' : 'ghost'}" id="followBtn" style="flex:1">${follow ? 'Nu mai urmări' : 'Urmărește autobuzul'}</button>
        ${r && lineFilter !== r.id ? `<button class="btn ghost" style="flex:1" onclick="selectLine('${esc(r.id)}', ${v.direction_id ?? 0})">Vezi linia ${esc(r.short)}</button>` : ''}
      </div>`;
    document.getElementById('followBtn').onclick = () => {
      follow = !follow;
      if (follow) map.easeTo({ zoom: Math.max(map.getZoom(), 16.5), pitch: mode3d ? 62 : map.getPitch(), duration: 800 });
      renderCard();
    };
  } else {
    const p = platforms.find((x) => x.platform_id === selected.id); if (!p) return select(null);
    const lines = (p.routes ?? []).map((n) => routeByShort.get(n)).filter(Boolean);
    const conf = CONF[p.confidence] ?? CONF.scazuta;
    card.innerHTML = `<div class="row"><div class="grow"><div class="title">${esc(p.name)}</div>
        <div class="sub">${p.toward ? 'spre ' + esc(p.toward) : 'Stație'}</div></div>
      <button class="close" onclick="select(null)">✕</button></div>
      <div class="chips">${lines.map((r) => badge(r, r.short, true)).join('')}</div>
      <div class="arrivals" id="arrivals">${arrivalsHtml(arrivalsCache.get(p.platform_id))}</div>
      ${reviewMode ? `<div class="review"><span class="conf" style="background:${conf[0]}">${esc(conf[1])}</span>${esc(p.note ?? 'potrivit cu platforma din OpenStreetMap')}
        <br/>${p.lat.toFixed(6)}, ${p.lon.toFixed(6)} · sensul ${Math.round(p.travel_bearing ?? 0)}°
        · <a href="https://www.openstreetmap.org/?mlat=${p.lat}&mlon=${p.lon}#map=19/${p.lat}/${p.lon}" target="_blank" rel="noopener">vezi în OSM</a></div>` : ''}`;
    loadArrivals(p.platform_id);
  }
  card.classList.add('show');
}
setInterval(() => { if (selected?.kind === 'vehicle' || (!selected && line)) renderCard(); }, 5000);
setInterval(() => { if (selected?.kind === 'stop') loadArrivals(selected.id); }, 10000);

// ---------- Sosiri (calculate în Supabase: GPS + orar) ----------
const arrivalsCache = new Map();
function delayText(d) {
  if (d == null) return '';
  if (d >= 120) return ` · <span class="late">+${Math.round(d / 60)} min întârziere</span>`;
  if (d <= -90) return ` · ${Math.round(-d / 60)} min devreme`;
  return ' · la timp';
}
// Când scriem „acum” (cercetare 8 dec): MBTA arată „Now” la ≤ 30 s, TfL „Due” sub 30 s, MTA Bus Time „approaching”
// la ≤ 500 ft (~150 m) și „at stop” la ≤ 100 ft (~30 m). În Târgu Mureș autobuzele merg între stații cu ~20 km/h
// (mediana din profilul traseelor, zile lucrătoare 07–18) → 150 m ≈ 27 s; poziția GPS are în medie ~9 s vechime.
// Deci: „în stație” ≤ 30 m, „acum” doar dacă autobuzul e la ≤ 150 m ȘI sosește în ≤ 60 s (blocat la semafor la
// 140 m → arătăm minutele). Fără GPS (orar, estimat) nu spunem niciodată „acum”; minim „1 min”.
const NOW_M = 150, AT_STOP_M = 30, NOW_MAX_S = 60;
function arrivalWhen(a) {
  const eta = Math.max(0, (Date.parse(a.arrival_at) - Date.now()) / 1000), d = a.distance_m;
  if (a.source === 'gps' && d != null && d <= AT_STOP_M) return '<b class="now">în stație</b>';
  if (a.source === 'gps' && d != null && d <= NOW_M && eta <= NOW_MAX_S) return '<b class="now">acum</b>';
  return `<b>${Math.max(1, Math.round(eta / 60))}</b> min`;
}
const hhmm = (iso) => new Date(iso).toLocaleTimeString('ro-RO', { hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Bucharest' });
function arrivalsHtml(list) {
  if (list === undefined) return '<div class="empty">Se încarcă sosirile…</div>';
  if (list === null) return '<div class="empty">Sosirile nu s-au putut încărca.</div>';
  if (!list.length) return '<div class="empty">Nicio sosire în următoarele 90 de minute.</div>';
  return list.map((a) => {
    const r = routes.get(a.route_id) ?? { color: a.route_color, text: a.route_text_color };
    const live = a.source === 'gps';
    const when = arrivalWhen(a);
    // gps = autobuzul e pe cursă · estimat = autobuzul e pe sensul opus, vine după întoarcerea la capăt
    // orar = cursa n-a plecat încă · neconfirmat = trebuia să fi plecat, dar niciun autobuz al liniei nu o poate face acum
    const meta = live
      ? `<span class="src gps"><i></i>live</span>${a.delay_s >= 120 ? ` · <span class="late">+${Math.round(a.delay_s / 60)} min</span>` : ''}${a.distance_m != null ? ` · ${a.distance_m >= 1000 ? (a.distance_m / 1000).toFixed(1) + ' km' : a.distance_m + ' m'}` : ''}`
      : a.source === 'estimat' ? `<span class="src">după întoarcerea la capăt · orar ${hhmm(a.scheduled_at)}</span>`
      : a.source === 'neconfirmat' ? `<span class="src">orar ${hhmm(a.scheduled_at)} · niciun autobuz pe traseu</span>`
      : `<span class="src">orar ${hhmm(a.scheduled_at)}</span>`;
    const tap = live && a.vehicle_id && tracks.has(a.vehicle_id);
    const cls = `arr${tap ? ' tap' : ''}${a.source === 'neconfirmat' ? ' dim' : ''}`;
    return `<div class="${cls}"${tap ? ` onclick="goToVehicle('${esc(a.vehicle_id)}')" title="Arată autobuzul pe hartă"` : ''}>${badge(r, a.route_short_name ?? '?', false)}
      <div class="grow"><div class="hs">${esc(a.headsign ?? '')}</div><div class="meta">${meta}</div></div>
      <div class="eta">${when}</div>${tap ? '<span class="go">›</span>' : ''}</div>`;
  }).join('');
}
async function loadArrivals(platformId) {
  const { data, error } = await sb.rpc('stop_arrivals', { p_platform_id: platformId, p_horizon_min: 90, p_limit: 8 });
  arrivalsCache.set(platformId, error ? null : data);
  if (selected?.kind === 'stop' && selected.id === platformId) {
    const el = document.getElementById('arrivals'); if (el) el.innerHTML = arrivalsHtml(arrivalsCache.get(platformId));
  }
}

async function getShapes(filter) {
  const key = JSON.stringify(filter);
  if (!shapeCache.has(key)) {
    let q = sb.from('gtfs_shapes').select('shape_id,route_id,coords,display_coords');
    q = filter.shape ? q.eq('shape_id', filter.shape) : q.eq('route_id', filter.route);
    const { data } = await q;
    shapeCache.set(key, (data ?? []).map((x) => ({ ...x, coords: x.display_coords ?? x.coords })));
  }
  return shapeCache.get(key);
}
async function updateRouteShapes() {
  if (!map.getSource('shapes')) return;
  let list = [], color = '#0F766E';
  if (selected?.kind === 'vehicle') {
    const v = tracks.get(selected.id)?.v; const r = v && routeOf(v); color = r?.color ?? color;
    const sid = v?.shape_id ?? v?.match_shape_id;
    if (sid) list = await getShapes({ shape: sid });
    if (!list.length && r) list = await getShapes({ route: r.id });
  } else if (line) {
    // tur + retur: sensul ales e evidențiat (cu săgeți), celălalt estompat
    const r = routes.get(line.id);
    map.getSource('shapes').setData({ type: 'FeatureCollection',
      features: line.patterns.filter((p) => p.is_main).map((p) => ({ type: 'Feature', geometry: { type: 'LineString', coordinates: p.coords },
        properties: { color: r?.color ?? color, active: p.direction_id === line.dir } })) });
    return;
  }
  map.getSource('shapes').setData({ type: 'FeatureCollection',
    features: list.map((s) => ({ type: 'Feature', geometry: { type: 'LineString', coordinates: s.coords }, properties: { color, active: true } })) });
}

// ---------- Linia selectată: doar ea pe hartă, tur / retur ----------
function arrowIcon() {
  const S = 40, c = document.createElement('canvas'); c.width = c.height = S;
  const g = c.getContext('2d');
  g.beginPath(); g.moveTo(10, 8); g.lineTo(30, 20); g.lineTo(10, 32); // vârful spre dreapta = direcția liniei
  g.lineWidth = 7; g.lineCap = 'round'; g.lineJoin = 'round'; g.strokeStyle = '#fff'; g.stroke();
  return g.getImageData(0, 0, S, S);
}
async function selectLine(routeId, dir) {
  lineFilter = routeId || '';
  document.getElementById('lineFilter').value = lineFilter;
  if (!lineFilter) { line = null; applyLineFilter(); select(null); setLive(true); return; }
  const { data, error } = await sb.rpc('route_patterns', { p_route_id: lineFilter });
  if (error || !data?.length) { line = { id: lineFilter, patterns: [], dir: 0 }; }
  else {
    const dirs = [...new Set(data.filter((p) => p.is_main).map((p) => p.direction_id))];
    line = { id: lineFilter, patterns: data, dir: dirs.includes(dir) ? dir : dirs[0] };
  }
  applyLineFilter();
  select(null);
  setLive(true);
  // încadrăm toată linia
  const pts = line.patterns.filter((p) => p.is_main).flatMap((p) => p.coords);
  if (pts.length) {
    const b = pts.reduce((bb, [x, y]) => [[Math.min(bb[0][0], x), Math.min(bb[0][1], y)], [Math.max(bb[1][0], x), Math.max(bb[1][1], y)]], [[180, 90], [-180, -90]]);
    map.fitBounds(b, { padding: { top: 90, bottom: 60, left: window.innerWidth > 700 ? 420 : 40, right: 70 }, duration: 800, maxZoom: 15.5 });
  }
}
function setLineDir(d) { if (!line) return; line.dir = d; applyLineFilter(); renderCard(); updateRouteShapes(); }
function mainPattern() { return line?.patterns.find((p) => p.is_main && p.direction_id === line.dir) ?? null; }
// pe hartă rămân doar stațiile sensului ales (cu variantele lui)
function applyLineFilter() {
  if (!map.getLayer('stops')) return;
  let f = null;
  if (line) {
    const ids = line.patterns.filter((p) => p.direction_id === line.dir).flatMap((p) => (p.stops ?? []).map((s) => s.platform_id)).filter(Boolean);
    f = ['in', ['get', 'id'], ['literal', [...new Set(ids)]]];
  }
  map.setFilter('stops', f);
  map.setFilter('stop-names', f);
}
function renderLinePanel(card) {
  const r = routes.get(line.id);
  const mains = line.patterns.filter((p) => p.is_main);
  const pat = mainPattern();
  const lc = r?.color ?? '#0F766E';
  // autobuzele de pe sensul ales, puse înaintea stației spre care merg
  const buses = new Map();
  let onDir = 0;
  for (const t of visibleTracks()) {
    const v = t.v;
    if ((v.direction_id ?? null) !== line.dir || !v.next_stop_id) continue;
    onDir++;
    (buses.get(v.next_stop_id) ?? buses.set(v.next_stop_id, []).get(v.next_stop_id)).push(v);
  }
  const label = (p) => p.direction_id === 0 ? 'Tur' : 'Retur';
  const stops = pat?.stops ?? [];
  card.innerHTML = `<div class="row">${badge(r, r?.short ?? '?')}
      <div class="grow"><div class="title">Linia ${esc(r?.short ?? '')}</div>
      <div class="sub">${pat ? esc(pat.from_name) + ' → ' + esc(pat.to_name) : 'Traseu indisponibil'}</div></div>
      <button class="close" onclick="selectLine('')">✕</button></div>
    ${mains.length > 1 ? `<div class="seg">${mains.map((p) => `<button class="${p.direction_id === line.dir ? 'on' : ''}" onclick="setLineDir(${p.direction_id})">
        ${label(p)}<small>spre ${esc(p.to_name)}</small></button>`).join('')}</div>` : ''}
    <div class="timeline" style="--lc:${esc(lc)}">${stops.map((s, i) => `
      <div class="tl${i === 0 || i === stops.length - 1 ? ' end' : ''}" onclick="${s.platform_id ? `select({ kind: 'stop', id: '${esc(s.platform_id)}' })` : ''}">
        <div class="rail"><i></i></div><div class="nm">${esc(s.name)}</div>
        ${(buses.get(s.stop_id) ?? []).map((v) => `<span class="busChip" title="${esc(v.vehicle_id)}"
            onclick="event.stopPropagation(); select({ kind: 'vehicle', id: '${esc(v.vehicle_id)}' })">🚌${v.delay_s >= 120 ? ' +' + Math.round(v.delay_s / 60) : ''}</span>`).join('')}
      </div>`).join('')}</div>
    <div class="lineMeta">${stops.length} stații · ${pat ? (pat.length_m / 1000).toFixed(1).replace('.', ',') + ' km' : ''} · ${onDir} ${onDir === 1 ? 'autobuz' : 'autobuze'} pe acest sens acum</div>`;
}

// ---------- Pornire ----------
loadStatic().then(loadVehicles).then(subscribe);
setInterval(() => { if (!document.hidden) loadVehicles(); }, 20000); // rezervă + curăță autobuzele care nu mai transmit
setInterval(() => setLive(true), 5000);
