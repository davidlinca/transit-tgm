-- Corecturile aprobate ale stațiilor (13 dec 2026): poziții măsurate din GPS-ul autobuzelor și dubluri unite.
-- `import-osm-stops` reface `stop_platforms` complet în fiecare noapte, așa că, fără ele, corecturile s-ar pierde.
-- Corecturile stau aici și se reaplică la sfârșitul fiecărui import (apply_platform_fixes). Coordonatele GTFS ale
-- operatorului nu se ating. Metoda și dovezile: claude/transit-tgm-statii-gps.md.

alter table public.stop_platforms
  add column if not exists merged_into  text,   -- unită cu altă platformă (aceeași stație fizică) → nu se mai afișează
  add column if not exists display_name text,   -- numele de pe marcaj când pe el sunt două nume (dubluri unite)
  add column if not exists fix_source   text;   -- gps / osm / gtfs: poziția vine dintr-o corectură aprobată

create table if not exists public.stop_platform_fixes (
  platform_id    text primary key,              -- platforma, cu id-ul de la data aprobării
  stop_id        text not null,                 -- regăsire dacă id-ul se schimbă la importul OSM: aceeași stație…
  travel_bearing real,                          -- … și același sens (± 45°)
  kind           text not null check (kind in ('move', 'merge')),
  lat            double precision,              -- move: poziția nouă
  lon            double precision,
  merge_into     text,                          -- merge: platforma păstrată
  keep_stop_id   text,
  keep_bearing   real,
  display_name   text,                          -- merge: numele marcajului unit
  source         text not null,                 -- gps / osm / gtfs / aproape
  evidence       jsonb,
  old_lat        double precision,
  old_lon        double precision,
  approved_by    text not null,
  approved_at    timestamptz not null default now(),
  applied_to     text,
  applied_at     timestamptz,
  check ((kind = 'move' and lat is not null and lon is not null) or (kind = 'merge' and merge_into is not null))
);
alter table public.stop_platform_fixes enable row level security;   -- intern: fără acces public
comment on table public.stop_platform_fixes is
  'Corecturi aprobate de David pentru stop_platforms (13 dec 2026: verificarea cu GPS). Reaplicate după fiecare import-osm-stops.';

-- Platforma căreia i se aplică o corectură: același id; altfel aceeași stație pe același sens (± 45°).
create or replace function public.fix_target(p_id text, p_stop text, p_bearing real)
returns text language sql stable set search_path = public as $$
  select coalesce(
    (select platform_id from stop_platforms where platform_id = p_id),
    (select platform_id from stop_platforms
      where stop_id = p_stop and p_bearing is not null and travel_bearing is not null
        and abs(mod((travel_bearing - p_bearing + 540)::numeric, 360) - 180) < 45
      order by abs(mod((travel_bearing - p_bearing + 540)::numeric, 360) - 180), platform_id
      limit 1))
$$;

create or replace function public.apply_platform_fixes()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  f record; t text; k text; n_move int := 0; n_merge int := 0; lost text[] := '{}';
begin
  -- 1) Pozițiile: unde opresc autobuzele (sau stâlpul OSM / punctul operatorului care confirmă GPS-ul).
  for f in select * from stop_platform_fixes where kind = 'move' order by platform_id loop
    t := fix_target(f.platform_id, f.stop_id, f.travel_bearing);
    if t is null then lost := lost || f.platform_id; continue; end if;
    update stop_platforms
       set lat = f.lat, lon = f.lon, fix_source = f.source, needs_review = false,
           note = format('poziție corectată %s (%s): unde opresc autobuzele',
                         to_char(f.approved_at at time zone 'Europe/Bucharest', 'DD.MM.YYYY'), f.source)
     where platform_id = t;
    update stop_platform_fixes set applied_to = t, applied_at = now() where platform_id = f.platform_id;
    n_move := n_move + 1;
  end loop;
  -- 2) Dublurile: liniile trec pe platforma păstrată; cea unită ia poziția ei și nu mai apare pe hartă.
  for f in select * from stop_platform_fixes where kind = 'merge' order by platform_id loop
    t := fix_target(f.platform_id, f.stop_id, f.travel_bearing);
    k := fix_target(f.merge_into, f.keep_stop_id, f.keep_bearing);
    if t is null or k is null or t = k then lost := lost || f.platform_id; continue; end if;
    update stop_platforms kp
       set route_ids = (select array_agg(distinct x order by x) from unnest(kp.route_ids || d.route_ids) x),
           shape_ids = (select array_agg(distinct x order by x) from unnest(kp.shape_ids || d.shape_ids) x),
           display_name = coalesce(f.display_name, kp.display_name)
      from stop_platforms d
     where kp.platform_id = k and d.platform_id = t;
    update stop_platforms d
       set merged_into = k, lat = kp.lat, lon = kp.lon, needs_review = false,
           note = format('unită cu %s (%s)', k, to_char(f.approved_at at time zone 'Europe/Bucharest', 'DD.MM.YYYY'))
      from stop_platforms kp
     where d.platform_id = t and kp.platform_id = k;
    update gtfs_shape_stops set platform_id = k where platform_id = t;
    update stop_platform_fixes set applied_to = t, applied_at = now() where platform_id = f.platform_id;
    n_merge := n_merge + 1;
  end loop;
  return jsonb_build_object('moved', n_move, 'merged', n_merge, 'not_found', lost);
end $$;
revoke all on function public.apply_platform_fixes() from public, anon, authenticated;
grant execute on function public.apply_platform_fixes() to service_role;

-- Platforma unei opriri (stație × traseu): o platformă unită trimite la cea păstrată.
create or replace function public.platform_for(p_stop text, p_shape text, p_route text)
returns text language sql stable set search_path to 'public' as $$
  select coalesce(p.merged_into, p.platform_id) from stop_platforms p
   where p.stop_id = p_stop
   order by coalesce(p_shape = any(p.shape_ids), false) desc, coalesce(p_route = any(p.route_ids), false) desc, p.platform_id
   limit 1
$$;

-- Marcajele de pe hartă: fără platformele unite; numele marcajului unit (ambele nume).
create or replace function public.list_platforms(p_platform_ids text[] default null::text[])
returns table(platform_id text, stop_id text, name text, lat double precision, lon double precision, travel_bearing real,
              confidence text, source text, needs_review boolean, note text, routes text[], toward text)
language sql stable set search_path to 'public' as $$
  select p.platform_id, p.stop_id, coalesce(p.display_name, s.name), p.lat, p.lon, p.travel_bearing, p.confidence, p.source,
         p.needs_review, p.note,
         (select array_agg(r.short_name order by r.sort_order) from gtfs_routes r where r.route_id = any(p.route_ids)) as routes,
         (select string_agg(h, ' / ') from (
             select t.headsign as h from gtfs_trips t where t.shape_id = any(p.shape_ids) and t.headsign is not null
              group by t.headsign order by count(*) desc limit 3) x) as toward
    from stop_platforms p join gtfs_stops s using (stop_id)
   where p.merged_into is null
     and (p_platform_ids is null or p.platform_id = any(p_platform_ids))
$$;

create or replace function public.nearby_platforms(p_lat double precision, p_lon double precision, p_radius_m integer default 500, p_limit integer default 20)
returns table(platform_id text, stop_id text, name text, lat double precision, lon double precision, travel_bearing real,
              confidence text, routes text[], toward text, distance_m integer)
language sql stable set search_path to 'public', 'extensions' as $$
  with near as (
    select p.platform_id, round(ST_Distance(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography))::int as distance_m
      from stop_platforms p
     where p.merged_into is null
       and ST_DWithin(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography, least(p_radius_m, 3000))
     order by 2
     limit least(p_limit, 50)
  )
  select l.platform_id, l.stop_id, l.name, l.lat, l.lon, l.travel_bearing, l.confidence, l.routes, l.toward, near.distance_m
    from near join list_platforms((select array_agg(platform_id) from near)) l using (platform_id)
   order by near.distance_m
$$;

create or replace function public.nearby_departures(p_lat double precision, p_lon double precision, p_radius_m integer default 700, p_per_line integer default 3)
returns table(route_id text, route_short_name text, route_color text, route_text_color text, headsign text, platform_id text,
              stop_id text, stop_name text, stop_lat double precision, stop_lon double precision, walk_m integer, departures jsonb)
language sql stable set search_path to 'public', 'extensions' as $$
  with pl as (
    select p.platform_id, p.stop_id, coalesce(p.display_name, s.name) as name, p.lat, p.lon,
           round(ST_Distance(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography))::int as distance_m
      from stop_platforms p join gtfs_stops s on s.stop_id = p.stop_id
     where p.merged_into is null
       and ST_DWithin(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography, least(p_radius_m, 2000))
     order by 6 limit 12
  ), arr as (
    select pl.platform_id as pid, pl.stop_id as sid, pl.name as pname, pl.lat as plat, pl.lon as plon, pl.distance_m as walk,
           a.route_id as rid, a.route_short_name as rshort, a.route_color as rcolor, a.route_text_color as rtext,
           a.headsign as hs, a.arrival_at, a.source, a.vehicle_id, a.trip_id, a.distance_m as bus_m, a.delay_s
      from pl cross join lateral stop_arrivals(null, pl.platform_id, 60, 15) a
     where a.arrival_at > now() - interval '30 seconds'
  ), best as (
    select distinct on (rid, hs) rid, hs, pid from arr order by rid, hs, walk, pid
  ), ranked as (
    select arr.*, row_number() over (partition by arr.rid, arr.hs order by arr.arrival_at) as k
      from arr join best using (rid, hs, pid)
  )
  select rid, min(rshort), min(rcolor), min(rtext), hs, pid, min(sid), min(pname), min(plat), min(plon), min(walk),
         jsonb_agg(jsonb_build_object('arrival_at', arrival_at, 'source', source, 'vehicle_id', vehicle_id,
                                      'trip_id', trip_id, 'bus_m', bus_m, 'delay_s', delay_s) order by arrival_at)
    from ranked where k <= p_per_line
   group by rid, hs, pid
   order by min(arrival_at), min(walk)
$$;

-- Sosirile unei platforme: și ale liniilor care au oprit-o sub alt nume (platformele unite cu ea).
create or replace function public.stop_arrivals(p_stop_id text default null::text, p_platform_id text default null::text,
                                                p_horizon_min integer default 90, p_limit integer default 12)
returns table(route_id text, route_short_name text, route_color text, route_text_color text, headsign text, trip_id text,
              vehicle_id text, platform_id text, stop_id text, arrival_at timestamp with time zone, minutes integer, source text,
              delay_s integer, distance_m integer, scheduled_at timestamp with time zone)
language sql stable set search_path to 'public', 'extensions' as $$
  with pid as (
    select coalesce((select sp.merged_into from stop_platforms sp where sp.platform_id = p_platform_id), p_platform_id) as id
  ),
  target as (
    select p_stop_id as stop_id where p_stop_id is not null
    union
    select sp.stop_id from stop_platforms sp, pid
     where p_stop_id is null and (sp.platform_id = pid.id or sp.merged_into = pid.id)
  ),
  svc as (select * from active_service_days()),
  cand as (
    select st.trip_id, st.stop_id, st.arrival_sec, st.along_m, t.route_id, t.shape_id, t.headsign, t.start_sec, s.day, s.base,
           platform_for(st.stop_id, t.shape_id, t.route_id) as platform_id
      from gtfs_stop_times st
      join target on target.stop_id = st.stop_id
      join gtfs_trips t on t.trip_id = st.trip_id
      join svc s on s.service_id = t.service_id
     where not st.is_last
  ),
  live as (
    select c.*, vp.vehicle_id, vp.along_m as v_along, vp.delay_s,
           case when vp.along_m < (select min(x.along_m) from gtfs_stop_times x where x.trip_id = c.trip_id) + 40
                then greatest(vp.delay_s, 0) else greatest(vp.delay_s, -120) end
           + drift_rate(c.route_id, c.day, now()) * greatest(0, (c.arrival_sec - coalesce(vp.sched_sec, c.arrival_sec)) / 60.0 - 3) as eff_delay
      from cand c
      join vehicle_progress vp on vp.trip_id = c.trip_id and vp.service_date = c.day
     where vp.gps_ts > now() - interval '3 minutes'
       and c.along_m > vp.along_m - 15
  ),
  sched as (
    select c.*, c.base + make_interval(secs => c.start_sec) as start_at
      from cand c
     where c.base + make_interval(secs => c.arrival_sec) between now() - interval '1 minute' and now() + make_interval(mins => p_horizon_min)
       and not exists (select 1 from vehicle_progress vp where vp.trip_id = c.trip_id and vp.service_date = c.day
                        and vp.gps_ts > now() - interval '3 minutes')
  ),
  turn as (
    select s.trip_id, min((select b.base from svc b where b.day = vp.service_date limit 1)
                          + make_interval(secs => vt.end_sec + greatest(vp.delay_s, 0))) as free_at
      from sched s
      join gtfs_shapes ss on ss.shape_id = s.shape_id
      join vehicle_progress vp on vp.gps_ts > now() - interval '3 minutes'
      join gtfs_trips vt on vt.trip_id = vp.trip_id and vt.route_id = s.route_id and vt.trip_id <> s.trip_id
      join gtfs_shapes vs on vs.shape_id = vt.shape_id
     where s.start_at < now() - interval '2 minutes'
       and ST_DWithin(ST_EndPoint(vs.geom), ST_StartPoint(ss.geom), 300)
     group by s.trip_id
  ),
  res as (
    select l.route_id, l.headsign, l.trip_id, l.vehicle_id, l.platform_id, l.stop_id,
           greatest(now(), l.base + make_interval(secs => l.arrival_sec + l.eff_delay)) as arrival_at,
           'gps'::text as source, l.delay_s, round(l.along_m - l.v_along)::int as distance_m,
           l.base + make_interval(secs => l.arrival_sec) as scheduled_at
      from live l
    union all
    select s.route_id, s.headsign, s.trip_id, null, s.platform_id, s.stop_id,
           case when s.start_at >= now() - interval '2 minutes' then s.base + make_interval(secs => s.arrival_sec)
                when tu.free_at is not null
                  then greatest(s.start_at, tu.free_at + interval '2 minutes') + make_interval(secs => s.arrival_sec - s.start_sec)
                else s.base + make_interval(secs => s.arrival_sec) end,
           case when s.start_at >= now() - interval '2 minutes' then 'orar'
                when tu.free_at is not null then 'estimat'
                else 'neconfirmat' end,
           null, null,
           s.base + make_interval(secs => s.arrival_sec)
      from sched s
      left join turn tu on tu.trip_id = s.trip_id
  )
  select r.route_id, rs.short_name, rs.display_color, rs.display_text_color, r.headsign,
         r.trip_id, r.vehicle_id, r.platform_id, r.stop_id,
         r.arrival_at, greatest(0, floor(extract(epoch from r.arrival_at - now()) / 60))::int,
         r.source, r.delay_s, r.distance_m, r.scheduled_at
    from res r
    left join routes_styled rs on rs.route_id = r.route_id
   where (p_platform_id is null or r.platform_id = (select id from pid))
     and r.arrival_at <= now() + make_interval(mins => p_horizon_min)
   order by r.arrival_at
   limit p_limit
$$;
