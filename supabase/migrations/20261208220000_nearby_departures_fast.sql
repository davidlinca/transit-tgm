-- Audit iOS (8 dec 20:50): „Aproape” mai rapid și complet.
-- - peroanele apropiate direct din stop_platforms (nearby_platforms calcula și liniile/destinația fiecărui peron:
--   ~430 ms din ~1 s; aici avem nevoie doar de nume și poziție);
-- - 15 sosiri pe peron în loc de 8: în stațiile mari (Grand, Teatru) unele linii lipseau;
-- - stop_id în rezultat (cardul stației arată ambele sensuri).
drop function if exists public.nearby_departures(double precision, double precision, integer, integer);
create function public.nearby_departures(p_lat double precision, p_lon double precision,
                                         p_radius_m integer default 700, p_per_line integer default 3)
 returns table(route_id text, route_short_name text, route_color text, route_text_color text, headsign text,
               platform_id text, stop_id text, stop_name text, stop_lat double precision, stop_lon double precision,
               walk_m integer, departures jsonb)
 language sql stable security invoker set search_path to 'public', 'extensions' as $$
  with pl as (
    select p.platform_id, p.stop_id, s.name, p.lat, p.lon,
           round(ST_Distance(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography))::int as distance_m
      from stop_platforms p join gtfs_stops s on s.stop_id = p.stop_id
     where ST_DWithin(ST_MakePoint(p.lon, p.lat)::geography, ST_MakePoint(p_lon, p_lat)::geography, least(p_radius_m, 2000))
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
grant execute on function public.nearby_departures(double precision, double precision, integer, integer) to anon, authenticated;
