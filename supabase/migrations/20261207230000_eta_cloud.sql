-- Timpi de sosire (ETA) calculați în Supabase – aplicația și harta web nu mai au nevoie de laptop.
--
-- Flux: collect (la 10 s) → ingest_positions → refresh_vehicle_progress()
--   1. fiecare autobuz e legat de o cursă din orar: trip_id din feed, iar dacă lipsește (≈ 45% din
--      poziții) o deducem după linie + traseul cel mai apropiat + sensul de mers + ora;
--   2. poziția pe traseu (metri, nu mai merge înapoi) și întârzierea față de orar în acel punct;
--   3. stop_arrivals() = ora din orar + întârzierea curentă (sursa „gps”), completat cu orarul pentru
--      cursele fără autobuz urmărit (sursa „orar”). Sursa e mereu returnată – transparență pentru călător.

create index if not exists gtfs_trips_shape_idx on public.gtfs_trips (shape_id);
create index if not exists gtfs_trips_service_idx on public.gtfs_trips (service_id, start_sec);
drop function if exists public.active_service_days();
drop function if exists public.list_platforms();

alter table public.vehicle_progress
  add column if not exists route_id text,
  add column if not exists service_date date,
  add column if not exists match text,          -- 'gtfs' (trip_id din feed) | 'inferat'
  add column if not exists dist_m real,         -- distanța GPS → traseu
  add column if not exists sched_sec integer;   -- ora din orar în punctul curent (sec. de la miezul nopții)

-- ---------- Zilele de serviciu active: ieri (curse după miezul nopții), azi, mâine (sosiri văzute noaptea) ----------
create or replace function public.active_service_days(p_at timestamptz default now())
returns table (day date, service_id text, base timestamptz)
language sql stable
set search_path = public
as $$
  with d as (
    select ((p_at at time zone 'Europe/Bucharest')::date + k) as day from generate_series(-1, 1) k
  )
  select d.day, c.service_id, (d.day::timestamp at time zone 'Europe/Bucharest')
    from d join gtfs_calendar c
      on d.day between c.start_date and c.end_date and c.days[extract(isodow from d.day)::int]
   where not exists (select 1 from gtfs_calendar_dates x where x.service_id = c.service_id and x.date = d.day and x.exception_type = 2)
  union
  select x.date, x.service_id, (x.date::timestamp at time zone 'Europe/Bucharest')
    from gtfs_calendar_dates x join d on d.day = x.date
   where x.exception_type = 1
$$;

-- ---------- Ora din orar într-un punct oarecare al cursei (interpolare între opriri) ----------
create or replace function public.sched_at(p_trip text, p_along real)
returns real
language sql stable
set search_path = public
as $$
  with prv as (select along_m, departure_sec from gtfs_stop_times where trip_id = p_trip and along_m <= p_along order by along_m desc, stop_sequence desc limit 1),
       nxt as (select along_m, arrival_sec from gtfs_stop_times where trip_id = p_trip and along_m > p_along order by along_m, stop_sequence limit 1)
  select case
    when not exists (select 1 from prv) then (select arrival_sec from nxt)::real
    when not exists (select 1 from nxt) then (select departure_sec from prv)::real
    else (select departure_sec from prv)
         + (p_along - (select along_m from prv)) / greatest(1, (select along_m from nxt) - (select along_m from prv))
         * ((select arrival_sec from nxt) - (select departure_sec from prv))
  end
$$;

-- ---------- Potrivirea unui autobuz cu o cursă din orar ----------
-- Funcție pură (nu scrie nimic): folosită live de refresh_vehicle_progress() și la testele pe date istorice.
create or replace function public.match_vehicle(
  p_trip_id text, p_route_id text, p_route_short_name text,
  p_lon double precision, p_lat double precision, p_speed real, p_bearing real, p_ts timestamptz,
  p_prev_trip text default null, p_prev_shape text default null, p_prev_along real default null, p_prev_ts timestamptz default null
)
returns table (trip_id text, shape_id text, route_id text, day date, along real, dist real, delay real, sched real, match text)
language sql stable
set search_path = public, extensions
as $$
  with pt as (
    select ST_Transform(ST_SetSRID(ST_MakePoint(p_lon, p_lat), 4326), 32635) as g
  ),
  c as (
    select t.trip_id, t.shape_id, t.route_id, s.day, loc.along::real as along, loc.dist::real as dist,
           (extract(epoch from p_ts - s.base) - sched_at(t.trip_id, loc.along::real))::real as delay,
           sched_at(t.trip_id, loc.along::real) as sched,
           case when t.trip_id = p_trip_id then 'gtfs' else 'inferat' end as match
      from pt
      cross join active_service_days(p_ts) s
      join gtfs_trips t on t.service_id = s.service_id
      join gtfs_shapes sh on sh.shape_id = t.shape_id and sh.geom is not null
      cross join lateral (
        -- dacă autobuzul era deja pe acest traseu, căutăm întâi doar înainte (evită salturile pe traseele
        -- în buclă); dacă nu e lângă porțiunea aceea (ex. a început o cursă nouă), căutăm pe tot traseul
        select case when w.ok then w.lo + ST_LineLocatePoint(w.sub, pt.g) * ST_Length(w.sub)
                    else ST_LineLocatePoint(sh.geom, pt.g) * sh.length_m end as along,
               case when w.ok then ST_Distance(w.sub, pt.g) else ST_Distance(sh.geom, pt.g) end as dist
          from (
            select w1.lo, w1.sub, (w1.sub is not null and ST_Distance(w1.sub, pt.g) < 60) as ok
              from (
                select w0.lo, case when w0.lo is not null
                         then ST_LineSubstring(sh.geom, w0.lo / sh.length_m, least(1, (p_prev_along + 3000) / sh.length_m)) end as sub
                  from (select case when p_prev_shape = t.shape_id and p_prev_ts > p_ts - interval '3 minutes'
                                    then least(greatest(0, p_prev_along - 100), sh.length_m * 0.999) end as lo) w0
              ) w1
          ) w
      ) loc
      cross join lateral (
        -- direcția traseului în acel punct vs direcția GPS (doar când autobuzul merge)
        select degrees(ST_Azimuth(ST_LineInterpolatePoint(sh.geom, least(1, greatest(0, (loc.along - 15) / sh.length_m))),
                                  ST_LineInterpolatePoint(sh.geom, least(1, greatest(0, (loc.along + 15) / sh.length_m))))) as az
      ) dir
     -- candidați: cursa raportată de feed + toate cursele liniei (feed-ul păstrează uneori trip_id-ul cursei
     -- anterioare când autobuzul stă la capăt → nu ne bazăm orbește pe el)
     where (t.trip_id = p_trip_id
            or t.route_id in (select r.route_id from gtfs_routes r
                               where r.route_id = p_route_id
                                  or r.route_id = (select t2.route_id from gtfs_trips t2 where t2.trip_id = p_trip_id)
                                  or (p_route_id is null and r.short_name = p_route_short_name)))
       and extract(epoch from p_ts - s.base) between t.start_sec - 1200 and t.end_sec + 2700
       and loc.dist < 60
       and (coalesce(p_speed, 0) < 3 or p_bearing is null or dir.az is null
            or abs(((p_bearing - dir.az + 540)::numeric % 360) - 180) < 100)
  )
  select c.* from c
   where abs(c.delay) < 2700                                       -- peste 45 min diferență: nu e cursa asta
   -- cursa din feed are prioritate doar dacă e plauzibilă (−10 … +30 min față de orar)
   order by (c.match = 'gtfs' and c.delay between -600 and 1800) desc,
            abs(c.delay) + case when c.delay < -180 then 600 else 0 end   -- un autobuz „foarte devreme” e mai puțin probabil
              - case when c.trip_id = p_prev_trip then 300 else 0 end     -- stabilitate: păstrăm cursa anterioară
   limit 1
$$;

-- ---------- Progresul fiecărui autobuz pe cursa lui ----------
create or replace function public.refresh_vehicle_progress()
returns integer
language plpgsql
set search_path = public, extensions
as $$
declare
  v record; prev record; best record;
  n int := 0;
  new_along real;
begin
  for v in select * from vehicles_latest vl where vl.gps_ts > now() - interval '3 minutes' loop
    select * into prev from vehicle_progress p where p.vehicle_id = v.vehicle_id;
    select * into best from match_vehicle(v.trip_id, v.route_id, v.route_short_name, v.lon, v.lat, v.speed, v.bearing, v.gps_ts,
                                          prev.trip_id, prev.shape_id, prev.along_m, prev.gps_ts);
    if best.trip_id is null then
      delete from vehicle_progress where vehicle_id = v.vehicle_id;
      continue;
    end if;

    new_along := best.along;
    -- nu mergem înapoi din cauza zgomotului GPS (< 200 m) pe aceeași cursă
    if prev.trip_id = best.trip_id and new_along < prev.along_m and prev.along_m - new_along < 200 then
      new_along := prev.along_m;
    end if;

    insert into vehicle_progress as p (vehicle_id, trip_id, shape_id, route_id, service_date, along_m, delay_s, sched_sec, dist_m, match, gps_ts, updated_at)
    values (v.vehicle_id, best.trip_id, best.shape_id, best.route_id, best.day, new_along, round(best.delay), round(best.sched), best.dist, best.match, v.gps_ts, now())
    on conflict (vehicle_id) do update set
      trip_id = excluded.trip_id, shape_id = excluded.shape_id, route_id = excluded.route_id, service_date = excluded.service_date,
      along_m = excluded.along_m, delay_s = excluded.delay_s, sched_sec = excluded.sched_sec, dist_m = excluded.dist_m,
      match = excluded.match, gps_ts = excluded.gps_ts, updated_at = now();
    n := n + 1;
  end loop;

  delete from vehicle_progress where gps_ts < now() - interval '5 minutes';
  return n;
end;
$$;

-- Colectorul apelează deja ingest_positions la fiecare rulare → calculăm progresul imediat după.
create or replace function public.ingest_positions(rows jsonb)
returns integer
language plpgsql
set search_path = public
as $function$
declare
  n int;
begin
  insert into public.positions (vehicle_id, route_id, route_short_name, trip_id, shape_id, direction_id, lat, lon, speed, bearing, gps_ts)
  select r->>'vehicleId', r->>'routeId', r->>'routeShortName', r->>'tripId', r->>'shapeId',
         nullif(r->>'directionId','')::smallint, (r->>'lat')::float8, (r->>'lon')::float8,
         nullif(r->>'speed','')::real, nullif(r->>'bearing','')::real, (r->>'gpsTimestamp')::timestamptz
    from jsonb_array_elements(rows) r
  on conflict (vehicle_id, gps_ts) do nothing;
  get diagnostics n = row_count;

  insert into public.vehicles_latest as v (vehicle_id, route_id, route_short_name, trip_id, shape_id, direction_id, headsign, trip_start_time, lat, lon, speed, bearing, gps_ts, updated_at)
  select r->>'vehicleId', r->>'routeId', r->>'routeShortName', r->>'tripId', r->>'shapeId',
         nullif(r->>'directionId','')::smallint, r->>'headsign', r->>'tripStartTime',
         (r->>'lat')::float8, (r->>'lon')::float8, nullif(r->>'speed','')::real, nullif(r->>'bearing','')::real,
         (r->>'gpsTimestamp')::timestamptz, now()
    from jsonb_array_elements(rows) r
  on conflict (vehicle_id) do update set
    route_id = excluded.route_id, route_short_name = excluded.route_short_name, trip_id = excluded.trip_id,
    shape_id = excluded.shape_id, direction_id = excluded.direction_id, headsign = excluded.headsign,
    trip_start_time = excluded.trip_start_time, lat = excluded.lat, lon = excluded.lon, speed = excluded.speed,
    bearing = excluded.bearing, gps_ts = excluded.gps_ts, updated_at = now();

  -- ETA: o eroare aici nu are voie să oprească colectarea pozițiilor
  begin
    perform public.refresh_vehicle_progress();
  exception when others then
    raise warning 'refresh_vehicle_progress: %', sqlerrm;
  end;

  return n;
end;
$function$;

-- ---------- Platforma (partea drumului) pe care oprește o cursă într-o stație ----------
create or replace function public.platform_for(p_stop text, p_shape text, p_route text)
returns text
language sql stable
set search_path = public
as $$
  select p.platform_id from stop_platforms p
   where p.stop_id = p_stop
   order by coalesce(p_shape = any(p.shape_ids), false) desc, coalesce(p_route = any(p.route_ids), false) desc, p.platform_id
   limit 1
$$;

-- ---------- Sosirile într-o stație / pe o platformă ----------
create or replace function public.stop_arrivals(
  p_stop_id text default null,
  p_platform_id text default null,
  p_horizon_min integer default 90,
  p_limit integer default 12
)
returns table (
  route_id text, route_short_name text, route_color text, route_text_color text, headsign text,
  trip_id text, vehicle_id text, platform_id text, stop_id text,
  arrival_at timestamptz, minutes integer, source text, delay_s integer, distance_m integer, scheduled_at timestamptz
)
language sql stable security definer
set search_path = public
as $$
  with target as (
    select coalesce(p_stop_id, (select sp.stop_id from stop_platforms sp where sp.platform_id = p_platform_id)) as stop_id
  ),
  svc as (select * from active_service_days()),
  cand as (
    select st.trip_id, st.stop_id, st.arrival_sec, st.along_m, t.route_id, t.shape_id, t.headsign, s.day, s.base,
           platform_for(st.stop_id, t.shape_id, t.route_id) as platform_id
      from gtfs_stop_times st
      join target on target.stop_id = st.stop_id
      join gtfs_trips t on t.trip_id = st.trip_id
      join svc s on s.service_id = t.service_id
     where not st.is_last                     -- la capăt de linie nu se urcă
  ),
  live as (
    select c.*, vp.vehicle_id, vp.along_m as v_along, vp.delay_s,
           -- devreme la capăt: autobuzul așteaptă ora de plecare; pe traseu limităm avansul la 2 min
           case when vp.along_m < (select min(x.along_m) from gtfs_stop_times x where x.trip_id = c.trip_id) + 40
                then greatest(vp.delay_s, 0) else greatest(vp.delay_s, -120) end as eff_delay
      from cand c
      join vehicle_progress vp on vp.trip_id = c.trip_id and vp.service_date = c.day
     where vp.gps_ts > now() - interval '3 minutes'
       and c.along_m > vp.along_m - 15       -- stația nu a fost depășită
  ),
  res as (
    select l.route_id, l.headsign, l.trip_id, l.vehicle_id, l.platform_id, l.stop_id,
           greatest(now(), l.base + make_interval(secs => l.arrival_sec + l.eff_delay)) as arrival_at,
           'gps'::text as source, l.delay_s, round(l.along_m - l.v_along)::int as distance_m,
           l.base + make_interval(secs => l.arrival_sec) as scheduled_at
      from live l
    union all
    select c.route_id, c.headsign, c.trip_id, null, c.platform_id, c.stop_id,
           c.base + make_interval(secs => c.arrival_sec), 'orar', null, null,
           c.base + make_interval(secs => c.arrival_sec)
      from cand c
     where c.base + make_interval(secs => c.arrival_sec) between now() - interval '1 minute' and now() + make_interval(mins => p_horizon_min)
       -- cursa are deja un autobuz urmărit (înainte sau după stație) → nu o mai afișăm din orar
       and not exists (select 1 from vehicle_progress vp where vp.trip_id = c.trip_id and vp.service_date = c.day
                        and vp.gps_ts > now() - interval '3 minutes')
  )
  select r.route_id, rs.short_name, rs.display_color, rs.display_text_color, r.headsign,
         r.trip_id, r.vehicle_id, r.platform_id, r.stop_id,
         r.arrival_at, greatest(0, floor(extract(epoch from r.arrival_at - now()) / 60))::int,
         r.source, r.delay_s, r.distance_m, r.scheduled_at
    from res r
    left join routes_styled rs on rs.route_id = r.route_id
   where (p_platform_id is null or r.platform_id = p_platform_id)
     and r.arrival_at <= now() + make_interval(mins => p_horizon_min)
   order by r.arrival_at
   limit p_limit
$$;

-- ---------- Platformele (stații pe sens) – pentru hartă și „stații în apropiere” ----------
create or replace function public.list_platforms(p_platform_ids text[] default null)
returns table (
  platform_id text, stop_id text, name text, lat double precision, lon double precision, travel_bearing real,
  confidence text, source text, needs_review boolean, note text, routes text[], toward text
)
language sql stable security definer
set search_path = public
as $$
  select p.platform_id, p.stop_id, s.name, p.lat, p.lon, p.travel_bearing, p.confidence, p.source, p.needs_review, p.note,
         (select array_agg(r.short_name order by r.sort_order) from gtfs_routes r where r.route_id = any(p.route_ids)) as routes,
         (select string_agg(h, ' / ') from (
             select t.headsign as h from gtfs_trips t where t.shape_id = any(p.shape_ids) and t.headsign is not null
              group by t.headsign order by count(*) desc limit 2) x) as toward
    from stop_platforms p join gtfs_stops s using (stop_id)
   where p_platform_ids is null or p.platform_id = any(p_platform_ids)
$$;

create or replace function public.nearby_platforms(p_lat double precision, p_lon double precision, p_radius_m integer default 500, p_limit integer default 20)
returns table (
  platform_id text, stop_id text, name text, lat double precision, lon double precision, travel_bearing real,
  confidence text, routes text[], toward text, distance_m integer
)
language sql stable security definer
set search_path = public, extensions
as $$
  with near as (
    select p.platform_id, round(ST_Distance(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography))::int as distance_m
      from stop_platforms p
     where ST_DWithin(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography, least(p_radius_m, 3000))
     order by 2
     limit least(p_limit, 50)
  )
  select l.platform_id, l.stop_id, l.name, l.lat, l.lon, l.travel_bearing, l.confidence, l.routes, l.toward, near.distance_m
    from near join list_platforms((select array_agg(platform_id) from near)) l using (platform_id)
   order by near.distance_m
$$;

-- Drepturi: funcțiile interne doar pentru service_role; cele publice (doar citire) și pentru anon.
revoke all on function public.refresh_vehicle_progress() from public, anon, authenticated;
revoke all on function public.active_service_days(timestamptz) from public, anon, authenticated;
revoke all on function public.match_vehicle(text, text, text, double precision, double precision, real, real, timestamptz, text, text, real, timestamptz) from public, anon, authenticated;
revoke all on function public.sched_at(text, real) from public, anon, authenticated;
revoke all on function public.platform_for(text, text, text) from public, anon, authenticated;
revoke all on function public.ingest_positions(jsonb) from public, anon, authenticated;
grant execute on function public.stop_arrivals(text, text, integer, integer) to anon, authenticated;
grant execute on function public.list_platforms(text[]) to anon, authenticated;
grant execute on function public.nearby_platforms(double precision, double precision, integer, integer) to anon, authenticated;
