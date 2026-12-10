-- Kilometri, viteze și flotă (10 dec 2026)
--
-- De ce: pozițiile GPS se păstrează doar 3 zile. Ca să avem kilometri, viteze și ore pe luni și trimestre,
-- le agregăm în fiecare noapte în tabele mici, păstrate 400 de zile (ca restul stratului zilnic).
--
-- Ce se calculează pe zi:
--   rpt_vehicle_day     km parcurși după GPS pe fiecare autobuz, din care în timpul curselor; ore în circulație,
--                       ore în cursă, ore fără semnal; câte curse, pe ce linii.
--   rpt_speed_rh_day    viteza comercială: distanța cursei / durata ei, pe linie, sens și ora de plecare din orar,
--                       împreună cu durata din orar pe aceeași porțiune (ca să comparăm cu orarul).
--   rpt_segment_day     pe fiecare porțiune stație → stația următoare și interval orar: câte treceri, timp real,
--                       timp din orar, lungime, ce linii trec pe acolo.
--   rpt_fleet_hour_day  pe ore: câte autobuze s-au mișcat, câte au fost în cursă, câte curse cere orarul simultan.
--   rpt_segment_geom    geometria fiecărei porțiuni (pentru hartă), din traseele GTFS.
--
-- Reguli pentru km din GPS (configurabile în rpt_settings):
--   * două poziții la cel mult gps_max_gap_s (300 s); peste, e gol de semnal și nu se socotește;
--   * viteza implicată sub gps_max_kmh (90 km/h); peste, e un salt de GPS;
--   * se socotește doar mișcarea reală: deplasare ≥ gps_min_move_m (10 m) între două poziții, altfel „tremurul”
--     GPS-ului unui autobuz oprit ar aduna kilometri falși. (Din 9 dec sursa nu mai trimite viteza pentru 99% din
--     poziții, așa că regula nu se poate sprijini pe viteza raportată. Pragul de 10 m: la 25 m se pierdeau ~2,5%
--     din km, adică mersul încet în trafic; sub 10 m e în mare parte tremur.)
--   * „autobuz în mișcare” într-o oră = cel puțin 1 km parcurs în ora aceea; începutul și sfârșitul zilei de lucru
--     = prima și ultima deplasare de cel puțin 25 m (ca un autobuz parcat să nu pară în circulație).
-- Ziua de serviciu: 03:00 – 03:00 a doua zi, ora României (cursele de după miezul nopții intră în ziua lor).

insert into public.rpt_settings (key, value, unit, description) values
  ('gps_max_gap_s', 300, 's', 'Km din GPS: două poziții mai depărtate în timp de atât sunt un gol de semnal; distanța dintre ele nu se socotește'),
  ('gps_max_kmh', 90, 'km/h', 'Km din GPS: o deplasare mai rapidă de atât între două poziții e un salt de GPS și nu se socotește'),
  ('gps_min_move_m', 10, 'm', 'Km din GPS: o deplasare mai mică de atât între două poziții e tremurul GPS-ului unui autobuz oprit și nu se socotește'),
  ('cost_bus_hour_lei', 0, 'lei', 'Costul unei ore-autobuz (șofer + vehicul), dat de Transport Local. 0 = nesetat: arătăm doar ore, nu lei')
on conflict (key) do nothing;

create table if not exists public.rpt_vehicle_day (
  service_date date not null,
  vehicle_id   text not null,
  km_gps       numeric(8,2) not null,
  km_trip      numeric(8,2) not null,
  h_span       numeric(5,2),
  h_trip       numeric(5,2),
  h_nogps      numeric(5,2),
  trips        int not null default 0,
  routes       text[],
  first_move   timestamptz,
  last_move    timestamptz,
  positions    int,
  is_final     boolean not null default false,
  computed_at  timestamptz not null default now(),
  primary key (service_date, vehicle_id)
);

create table if not exists public.rpt_speed_rh_day (
  service_date date not null,
  route_id     text not null,
  direction_id smallint not null,
  hour         smallint not null,
  trips        int not null,
  dist_m       bigint not null,
  act_s        bigint not null,
  sched_s      bigint not null,
  primary key (service_date, route_id, direction_id, hour)
);

create table if not exists public.rpt_segment_day (
  service_date date not null,
  from_stop    text not null,
  to_stop      text not null,
  band         text not null,
  n            int not null,
  act_s        bigint not null,
  sched_s      bigint not null,
  dist_m       real not null,
  routes       text[] not null,
  primary key (service_date, from_stop, to_stop, band)
);

create table if not exists public.rpt_fleet_hour_day (
  service_date date not null,
  hour         smallint not null,
  veh_moving   int not null,
  veh_trip     int not null,
  sched_conc   numeric(6,2) not null,
  primary key (service_date, hour)
);

create table if not exists public.rpt_segment_geom (
  from_stop text not null,
  to_stop   text not null,
  coords    jsonb not null,
  dist_m    real,
  shape_id  text,
  primary key (from_stop, to_stop)
);

alter table public.rpt_vehicle_day enable row level security;
alter table public.rpt_speed_rh_day enable row level security;
alter table public.rpt_segment_day enable row level security;
alter table public.rpt_fleet_hour_day enable row level security;
alter table public.rpt_segment_geom enable row level security;

-- Geometria porțiunilor, din traseele GTFS (UTM 35N, metri) → WGS84 pentru hartă.
create or replace function public.rpt_segment_geom_refresh() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare n int;
begin
  delete from rpt_segment_geom;
  insert into rpt_segment_geom (from_stop, to_stop, coords, dist_m, shape_id)
  select distinct on (a.stop_id, b.stop_id) a.stop_id, b.stop_id,
         (st_asgeojson(st_transform(st_simplify(
             st_linesubstring(s.geom, greatest(0, least(1, a.along_m / s.length_m))::float8, greatest(0, least(1, b.along_m / s.length_m))::float8),
             3), 4326), 5)::jsonb -> 'coordinates'),
         b.along_m - a.along_m, s.shape_id
    from (select shape_id, stop_id, along_m, row_number() over (partition by shape_id order by stop_sequence) as r from gtfs_shape_stops) a
    join (select shape_id, stop_id, along_m, row_number() over (partition by shape_id order by stop_sequence) as r from gtfs_shape_stops) b
      on b.shape_id = a.shape_id and b.r = a.r + 1
    join gtfs_shapes s on s.shape_id = a.shape_id
   where s.length_m > 0 and b.along_m > a.along_m and a.stop_id <> b.stop_id
   order by a.stop_id, b.stop_id, b.along_m - a.along_m;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.rpt_rollup_ops_day(p_day date, p_final boolean default true, p_force boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_t0   timestamptz := (p_day + time '03:00') at time zone 'Europe/Bucharest';
  v_t1   timestamptz := ((p_day + 1) + time '03:00') at time zone 'Europe/Bucharest';
  v_g    int     := coalesce((select value from rpt_settings where key = 'max_gap_s'), 60);
  v_gap  numeric := coalesce((select value from rpt_settings where key = 'gps_max_gap_s'), 300);
  v_jump numeric := coalesce((select value from rpt_settings where key = 'gps_max_kmh'), 90);
  v_move numeric := coalesce((select value from rpt_settings where key = 'gps_min_move_m'), 10);
  v_keep int     := coalesce((select value from rpt_settings where key = 'daily_keep_days'), 400);
  n_pos int; n_veh int; n_sp int; n_seg int; n_trips int;
begin
  if not p_force and exists (select 1 from rpt_vehicle_day where service_date = p_day and is_final) then
    return jsonb_build_object('day', p_day, 'skipped', 'zi finală');
  end if;

  -- 1. Pozițiile zilei și deplasările dintre ele
  drop table if exists _ops_pos;
  create temp table _ops_pos on commit drop as
  select vehicle_id, gps_ts, lat, lon
    from positions
   where collected_at >= v_t0 - interval '30 minutes' and collected_at < v_t1 + interval '30 minutes'
     and gps_ts >= v_t0 and gps_ts < v_t1 and lat is not null and lon is not null;
  get diagnostics n_pos = row_count;
  if n_pos = 0 then
    return jsonb_build_object('day', p_day, 'skipped', 'fără poziții GPS (păstrate 3 zile)');
  end if;

  drop table if exists _ops_seg;
  create temp table _ops_seg on commit drop as
  select vehicle_id, t0, t1, dt, d_m,
         case when dt > 0 and dt <= v_gap then d_m / dt * 3.6 <= v_jump and d_m >= v_move else false end as valid,
         (dt > v_gap) as gap
    from (
      select vehicle_id, lag(gps_ts) over w as t0, gps_ts as t1,
             extract(epoch from gps_ts - lag(gps_ts) over w)::numeric as dt,
             (2 * 6371000 * asin(least(1, sqrt(
                 power(sin(radians(lat - lag(lat) over w) / 2), 2)
               + cos(radians(lat)) * cos(radians(lag(lat) over w)) * power(sin(radians(lon - lag(lon) over w) / 2), 2)))))::numeric as d_m
        from _ops_pos window w as (partition by vehicle_id order by gps_ts)
    ) x
   where t0 is not null;

  -- 2. Cursele fiecărui autobuz (din trecerile prin stații)
  drop table if exists _ops_win;
  create temp table _ops_win on commit drop as
  select vehicle_id, trip_id, min(route_id) as route_id, min(actual_at) as a0, max(actual_at) as a1
    from stop_passages
   where service_date = p_day and vehicle_id is not null and actual_at is not null
   group by vehicle_id, trip_id having count(*) >= 2;
  create index on _ops_win (vehicle_id, a0);
  analyze _ops_seg; analyze _ops_win;

  -- 3. Autobuze: km, ore, curse
  delete from rpt_vehicle_day where service_date = p_day;
  insert into rpt_vehicle_day (service_date, vehicle_id, km_gps, km_trip, h_span, h_trip, h_nogps, trips, routes,
                               first_move, last_move, positions, is_final)
  with s as (
    select s.vehicle_id, s.t0, s.t1, s.dt, s.d_m, s.valid, s.gap,
           exists (select 1 from _ops_win w
                    where w.vehicle_id = s.vehicle_id
                      and w.a0 <= s.t0 + (s.t1 - s.t0) / 2 and w.a1 >= s.t0 + (s.t1 - s.t0) / 2) as in_trip
      from _ops_seg s
  ),
  b as (
    select vehicle_id, min(t0) filter (where valid and d_m >= 25) as fm, max(t1) filter (where valid and d_m >= 25) as lm
      from s group by vehicle_id
  ),
  a as (
    select s.vehicle_id,
           sum(s.d_m) filter (where s.valid) as m,
           sum(s.d_m) filter (where s.valid and s.in_trip) as m_trip,
           sum(s.dt) filter (where s.gap and s.t0 >= b.fm and s.t1 <= b.lm) as nogps_s
      from s join b using (vehicle_id) group by s.vehicle_id
  ),
  wt as (select vehicle_id, count(*) as trips, array_agg(distinct route_id) as routes, sum(extract(epoch from a1 - a0)) as trip_s
           from _ops_win group by vehicle_id),
  pc as (select vehicle_id, count(*) as n from _ops_pos group by vehicle_id)
  select p_day, a.vehicle_id, round(coalesce(a.m, 0) / 1000, 2), round(coalesce(a.m_trip, 0) / 1000, 2),
         round(extract(epoch from b.lm - b.fm)::numeric / 3600, 2), round(coalesce(wt.trip_s, 0) / 3600, 2),
         round(coalesce(a.nogps_s, 0) / 3600, 2), coalesce(wt.trips, 0), wt.routes, b.fm, b.lm, pc.n, p_final
    from a join b using (vehicle_id) left join wt using (vehicle_id) left join pc using (vehicle_id)
   where coalesce(a.m, 0) >= 500;
  get diagnostics n_veh = row_count;

  -- 4. Trecerile zilei cu poziția fiecărei stații pe traseu
  drop table if exists _ops_st;
  create temp table _ops_st on commit drop as
  select st.trip_id, st.stop_sequence, st.stop_id, st.along_m,
         (row_number() over (partition by st.trip_id order by st.stop_sequence))::int as pos,
         max(st.along_m) over (partition by st.trip_id) as len
    from gtfs_stop_times st
   where st.trip_id in (select distinct trip_id from stop_passages where service_date = p_day);
  create index on _ops_st (trip_id, stop_sequence);
  analyze _ops_st;

  drop table if exists _ops_sp;
  create temp table _ops_sp on commit drop as
  select sp.trip_id, sp.route_id, s.pos, s.stop_id, s.along_m, s.len, sp.actual_at, sp.scheduled_at
    from stop_passages sp join _ops_st s on s.trip_id = sp.trip_id and s.stop_sequence = sp.stop_sequence
   where sp.service_date = p_day and sp.gps_gap_s <= v_g and sp.actual_at is not null and sp.scheduled_at is not null;
  get diagnostics n_sp = row_count;
  create index on _ops_sp (trip_id, pos);
  analyze _ops_sp;

  -- 5. Viteza comercială pe curse: de la prima la ultima stație văzută, dacă acoperă măcar jumătate din traseu
  delete from rpt_speed_rh_day where service_date = p_day;
  insert into rpt_speed_rh_day (service_date, route_id, direction_id, hour, trips, dist_m, act_s, sched_s)
  with f as (select trip_id, min(pos) as p0, max(pos) as p1 from _ops_sp group by trip_id),
  sp as (
    select f.trip_id, a.route_id, (b.along_m - a.along_m)::numeric as dist, a.len,
           extract(epoch from b.actual_at - a.actual_at)::numeric as act,
           extract(epoch from b.scheduled_at - a.scheduled_at)::numeric as sch
      from f join _ops_sp a on a.trip_id = f.trip_id and a.pos = f.p0
             join _ops_sp b on b.trip_id = f.trip_id and b.pos = f.p1
  )
  select p_day, sp.route_id, t.direction_id, ((t.start_sec / 3600) % 24)::smallint,
         count(*)::int, sum(sp.dist)::bigint, sum(sp.act)::bigint, sum(sp.sch)::bigint
    from sp join gtfs_trips t on t.trip_id = sp.trip_id
   where sp.dist >= 1500 and sp.dist >= 0.5 * sp.len and sp.act > 0 and sp.sch > 0
     and sp.dist / sp.act * 3.6 between 4 and 60
   group by sp.route_id, t.direction_id, ((t.start_sec / 3600) % 24);
  get diagnostics n_trips = row_count;

  -- 6. Porțiuni stație → stație, pe interval orar (după ora din orar la prima stație; după miezul nopții = seara)
  delete from rpt_segment_day where service_date = p_day;
  insert into rpt_segment_day (service_date, from_stop, to_stop, band, n, act_s, sched_s, dist_m, routes)
  select p_day, x.from_stop, x.to_stop, x.band, count(*)::int, sum(x.act)::bigint, sum(x.sch)::bigint,
         avg(x.dist)::real, array_agg(distinct x.route_id)
    from (
      select a.stop_id as from_stop, b.stop_id as to_stop, a.route_id,
             rpt_band(case when tod < 14400 then tod + 86400 else tod end) as band,
             (b.along_m - a.along_m)::numeric as dist,
             extract(epoch from b.actual_at - a.actual_at)::numeric as act,
             extract(epoch from b.scheduled_at - a.scheduled_at)::numeric as sch
        from _ops_sp a
        join _ops_sp b on b.trip_id = a.trip_id and b.pos = a.pos + 1
        cross join lateral (select extract(epoch from (a.scheduled_at at time zone 'Europe/Bucharest')::time)::int as tod) t
       where b.along_m - a.along_m > 50 and b.actual_at > a.actual_at
    ) x
   where x.act <= 1200 and x.dist / nullif(x.act, 0) * 3.6 <= 70
   group by x.from_stop, x.to_stop, x.band;
  get diagnostics n_seg = row_count;

  -- 7. Flota pe ore
  delete from rpt_fleet_hour_day where service_date = p_day;
  insert into rpt_fleet_hour_day (service_date, hour, veh_moving, veh_trip, sched_conc)
  with h as (select generate_series(0, 23) as hour),
  mv as (select hour, count(*)::int as n from (
           select vehicle_id, extract(hour from (t1 at time zone 'Europe/Bucharest'))::int as hour
             from _ops_seg where valid group by 1, 2 having sum(d_m) >= 1000) m group by hour),
  tr as (select extract(hour from (actual_at at time zone 'Europe/Bucharest'))::int as hour, count(distinct vehicle_id)::int as n
           from stop_passages where service_date = p_day and vehicle_id is not null and actual_at is not null group by 1),
  sc as (
    select (hh % 24) as hour,
           sum(greatest(0, least(t.end_sec, (hh + 1) * 3600) - greatest(t.start_sec, hh * 3600))) / 3600.0 as conc
      from gtfs_trips t cross join generate_series(0, 27) hh
     where t.service_id in (select rpt_service_ids(p_day))
       and t.start_sec < (hh + 1) * 3600 and t.end_sec > hh * 3600
     group by 1
  )
  select p_day, h.hour, coalesce(mv.n, 0), coalesce(tr.n, 0), round(coalesce(sc.conc, 0), 2)
    from h left join mv using (hour) left join tr using (hour) left join sc using (hour);

  -- 8. Păstrare: ca stratul zilnic
  delete from rpt_vehicle_day where service_date < p_day - v_keep;
  delete from rpt_speed_rh_day where service_date < p_day - v_keep;
  delete from rpt_segment_day where service_date < p_day - v_keep;
  delete from rpt_fleet_hour_day where service_date < p_day - v_keep;

  return jsonb_build_object('day', p_day, 'positions', n_pos, 'vehicles', n_veh, 'passages', n_sp,
                            'route_hours', n_trips, 'segments', n_seg, 'final', p_final);
end $$;

revoke all on function public.rpt_rollup_ops_day(date, boolean, boolean) from public, anon, authenticated;
revoke all on function public.rpt_segment_geom_refresh() from public, anon, authenticated;

-- Un singur apel pe noapte: geometria porțiunilor (dacă s-a schimbat GTFS-ul) + agregarea zilei de ieri.
create or replace function public.rpt_ops_nightly() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g int; r jsonb;
begin
  g := rpt_segment_geom_refresh();
  r := rpt_rollup_ops_day(((now() at time zone 'Europe/Bucharest')::date - 1), true);
  return r || jsonb_build_object('segment_geom', g);
end $$;
revoke all on function public.rpt_ops_nightly() from public, anon, authenticated;

-- În fiecare noapte la 05:10 (ora României), după celelalte joburi; pozițiile de ieri sunt încă păstrate.
select cron.schedule('rpt-ops-rollup', '10 3 * * *', $c$set statement_timeout = '10min'; select public.rpt_ops_nightly();$c$);
