-- Date pentru Panou (11 dec 2026)
--
-- 1. Cauzele întârzierilor (rpt_trip_delay_day): pentru fiecare cursă văzută de la capăt (primele 2 stații) până la
--    capăt (ultimele 2), întârzierea la plecare și la sosire. O cursă care ajunge târziu fie a plecat deja târziu din
--    capăt (cauză: pauza de la capăt, cursa de dinainte, autobuze insuficiente – ține de dispecerat și de program),
--    fie a întârziat pe drum (trafic, opriri, orar prea strâns – ține de orar și de infrastructură).
--    fixable_start: cursele întârziate care ar fi ajuns la timp dacă plecau la oră (întârzierea de pe drum, singură,
--    rămâne sub pragul de 3 min). E efectul direct, măsurabil, al plecărilor la oră din capăt.
-- 2. Starea sursei GPS (rpt_feed_day): câte poziții, câte autobuze, ce câmpuri trimite sursa (linie, cursă, viteză,
--    direcție) și la ce interval. Așa se vede imediat o schimbare a sursei, ca aceea din 9 dec.
-- 3. Coridoare urmărite (rpt_corridor, rpt_corridor_segment): porțiuni de traseu legate de proiectele orașului,
--    cu timpul de traversare și orele pierdute, ca reper „înainte” și pentru măsurarea efectului.
--    Spre sud, coridorul începe la Parcul Eroilor: plecarea din capătul Spitalul Județean are prea puține treceri măsurate.
-- 4. Costul pe km (cost_km_lei): implicit 9,24 lei/km, valoarea din contractul de delegare din 2019 (art. 9.1).

insert into public.rpt_settings (key, value, unit, description, contract_ref) values
  ('cost_km_lei', 9.24, 'lei/km', 'Cost unitar pe km pentru autobuze. Implicit valoarea din contractul de delegare din 2019 (primul an); Transport Local poate da valoarea de azi.', 'Contract de delegare 2019, art. 9.1')
on conflict (key) do nothing;

-- ——— 1. cauzele întârzierilor ———
create table if not exists public.rpt_trip_delay_day (
  service_date    date not null,
  route_id        text not null,
  direction_id    smallint not null,
  band            text not null,
  trips           int not null,
  dep_sum         bigint not null,
  arr_sum         bigint not null,
  dep_late        int not null,
  dep_early       int not null,
  arr_late        int not null,
  late_from_start int not null,
  late_en_route   int not null,
  fixable_start   int not null default 0,
  primary key (service_date, route_id, direction_id, band)
);
alter table public.rpt_trip_delay_day add column if not exists fixable_start int not null default 0;
alter table public.rpt_trip_delay_day enable row level security;

create or replace function public.rpt_rollup_delay_day(p_day date) returns int
language plpgsql security definer set search_path = public set enable_nestloop = off as $$
declare
  v_g  int := coalesce((select value from rpt_settings where key = 'max_gap_s'), 60);
  v_tl int := coalesce((select value from rpt_settings where key = 'term_late_s'), 180);
  v_te int := coalesce((select value from rpt_settings where key = 'term_early_s'), 60);
  v_l  int := coalesce((select value from rpt_settings where key = 'late_s'), 180);
  n int;
begin
  delete from rpt_trip_delay_day where service_date = p_day;
  insert into rpt_trip_delay_day (service_date, route_id, direction_id, band, trips, dep_sum, arr_sum,
                                  dep_late, dep_early, arr_late, late_from_start, late_en_route, fixable_start)
  with st as (
    select trip_id, stop_sequence,
           (row_number() over (partition by trip_id order by stop_sequence))::int as pos,
           (count(*) over (partition by trip_id))::int as ns
      from gtfs_stop_times
     where trip_id in (select distinct trip_id from stop_passages where service_date = p_day)
  ),
  p as (
    select sp.trip_id, st.pos, st.ns, sp.delay_s
      from stop_passages sp join st on st.trip_id = sp.trip_id and st.stop_sequence = sp.stop_sequence
     where sp.service_date = p_day and sp.gps_gap_s <= v_g and sp.delay_s is not null
  ),
  f as (select trip_id, min(pos) as p0, max(pos) as p1, max(ns) as ns from p group by trip_id),
  x as (
    select f.trip_id, a.delay_s as dep, b.delay_s as arr
      from f
      join p a on a.trip_id = f.trip_id and a.pos = f.p0
      join p b on b.trip_id = f.trip_id and b.pos = f.p1
     where f.p0 <= 2 and f.p1 >= f.ns - 1 and f.p1 > f.p0
  )
  select p_day, t.route_id, t.direction_id, rpt_band(t.start_sec), count(*)::int, sum(x.dep)::bigint, sum(x.arr)::bigint,
         (count(*) filter (where x.dep > v_tl))::int, (count(*) filter (where x.dep < -v_te))::int,
         (count(*) filter (where x.arr > v_l))::int,
         (count(*) filter (where x.arr > v_l and x.dep > v_tl))::int,
         (count(*) filter (where x.arr > v_l and x.dep <= v_tl))::int,
         (count(*) filter (where x.arr > v_l and x.dep > v_tl and x.arr - x.dep <= v_l))::int
    from x join gtfs_trips t on t.trip_id = x.trip_id
   group by t.route_id, t.direction_id, rpt_band(t.start_sec);
  get diagnostics n = row_count;
  delete from rpt_trip_delay_day
   where service_date < p_day - coalesce((select value from rpt_settings where key = 'daily_keep_days'), 400)::int;
  return n;
end $$;

-- ——— 2. starea sursei GPS ———
create table if not exists public.rpt_feed_day (
  service_date   date primary key,
  positions      int not null,
  vehicles       int not null,
  pct_route      numeric(5,1),
  pct_trip       numeric(5,1),
  pct_speed      numeric(5,1),
  pct_bearing    numeric(5,1),
  interval_p50_s numeric(6,1),
  interval_p90_s numeric(6,1),
  computed_at    timestamptz not null default now()
);
alter table public.rpt_feed_day enable row level security;

create or replace function public.rpt_rollup_feed_day(p_day date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_t0 timestamptz := (p_day + time '03:00') at time zone 'Europe/Bucharest';
  v_t1 timestamptz := ((p_day + 1) + time '03:00') at time zone 'Europe/Bucharest';
  r jsonb;
begin
  with p as (
    select vehicle_id, gps_ts, route_id, trip_id, speed, bearing
      from positions
     where collected_at >= v_t0 - interval '30 minutes' and collected_at < v_t1 + interval '30 minutes'
       and gps_ts >= v_t0 and gps_ts < v_t1
  ),
  d as (select extract(epoch from gps_ts - lag(gps_ts) over (partition by vehicle_id order by gps_ts)) as dt from p),
  s as (
    select count(*)::int as n, count(distinct vehicle_id)::int as veh,
           round(100.0 * avg((route_id is not null and route_id <> '0' and route_id not like 'NO\_%')::int), 1) as pr,
           round(100.0 * avg((trip_id is not null and trip_id <> '')::int), 1) as pt,
           round(100.0 * avg((speed is not null)::int), 1) as ps,
           round(100.0 * avg((bearing is not null)::int), 1) as pb
      from p
  ),
  i as (
    select round((percentile_cont(0.5) within group (order by dt))::numeric, 1) as i50,
           round((percentile_cont(0.9) within group (order by dt))::numeric, 1) as i90
      from d where dt > 0 and dt <= 300
  )
  select jsonb_build_object('positions', s.n, 'vehicles', s.veh, 'pct_route', s.pr, 'pct_trip', s.pt, 'pct_speed', s.ps,
                            'pct_bearing', s.pb, 'i50', i.i50, 'i90', i.i90)
    into r from s, i;
  if (r->>'positions')::int = 0 then
    return jsonb_build_object('day', p_day, 'skipped', 'fără poziții GPS (păstrate 3 zile)');
  end if;
  insert into rpt_feed_day (service_date, positions, vehicles, pct_route, pct_trip, pct_speed, pct_bearing, interval_p50_s, interval_p90_s)
  values (p_day, (r->>'positions')::int, (r->>'vehicles')::int, (r->>'pct_route')::numeric, (r->>'pct_trip')::numeric,
          (r->>'pct_speed')::numeric, (r->>'pct_bearing')::numeric, (r->>'i50')::numeric, (r->>'i90')::numeric)
  on conflict (service_date) do update set positions = excluded.positions, vehicles = excluded.vehicles,
     pct_route = excluded.pct_route, pct_trip = excluded.pct_trip, pct_speed = excluded.pct_speed, pct_bearing = excluded.pct_bearing,
     interval_p50_s = excluded.interval_p50_s, interval_p90_s = excluded.interval_p90_s, computed_at = now();
  return r || jsonb_build_object('day', p_day);
end $$;

-- ——— 3. coridoare urmărite ———
create table if not exists public.rpt_corridor (
  id            text primary key,
  name          text not null,
  description   text,
  project       text,
  source_url    text,
  works_start   date,
  works_end     date,
  sort          int not null default 0
);
create table if not exists public.rpt_corridor_segment (
  corridor_id text not null references public.rpt_corridor(id) on delete cascade,
  direction   text not null,
  seq         int not null,
  from_stop   text not null,
  to_stop     text not null,
  primary key (corridor_id, direction, seq)
);
alter table public.rpt_corridor enable row level security;
alter table public.rpt_corridor_segment enable row level security;

insert into public.rpt_corridor (id, name, description, project, source_url, sort) values
  ('centru',
   'Coridorul central: Piața Victoriei – Piața Trandafirilor – str. Revoluției – 22 Decembrie 1989',
   'Porțiunea centrală a coridorului Nord–Sud cu benzi dedicate transportului public (HCL 161/2020). Spre nord, de la Piața Victoriei (stația Grand) prin Piața Trandafirilor și str. Revoluției până la Spitalul Județean; spre sud, de la Parcul Eroilor prin Braseria Universității și Nicolae Iorga până la Piața Teatrului.',
   'Regenerarea urbană a zonei centrale: benzi dedicate transportului public pe Piața Victoriei – Piața Trandafirilor – str. Revoluției (licitație 2026, 63,6 mil. lei fără TVA, 35 de luni). Coridorul continuă cu Tronsonul 1 Tudor Vladimirescu – 22 Decembrie 1989 (PR Centru 2021–2027, 86,2 mil. lei, 2025–2029).',
   'https://ted.europa.eu/en/notice/276139-2026/pdf',
   1)
on conflict (id) do nothing;

insert into public.rpt_corridor_segment (corridor_id, direction, seq, from_stop, to_stop) values
  ('centru', 'spre nord', 1, '252', '563'),
  ('centru', 'spre nord', 2, '563', '572'),
  ('centru', 'spre nord', 3, '572', '610'),
  ('centru', 'spre nord', 4, '610', '596'),
  ('centru', 'spre nord', 5, '596', '601'),
  ('centru', 'spre sud', 1, '591', '587'),
  ('centru', 'spre sud', 2, '587', '598'),
  ('centru', 'spre sud', 3, '598', '569'),
  ('centru', 'spre sud', 4, '569', '565')
on conflict do nothing;

-- ——— jobul de noapte: un singur apel ———
create or replace function public.rpt_ops_nightly() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g int; r jsonb; d int; f jsonb; v_day date := (now() at time zone 'Europe/Bucharest')::date - 1;
begin
  g := rpt_segment_geom_refresh();
  r := rpt_rollup_ops_day(v_day, true);
  d := rpt_rollup_delay_day(v_day);
  f := rpt_rollup_feed_day(v_day);
  return r || jsonb_build_object('segment_geom', g, 'delay_rows', d, 'feed', f);
end $$;

revoke all on function public.rpt_rollup_delay_day(date) from public, anon, authenticated;
revoke all on function public.rpt_rollup_feed_day(date) from public, anon, authenticated;
revoke all on function public.rpt_ops_nightly() from public, anon, authenticated;
