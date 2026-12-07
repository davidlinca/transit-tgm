-- Autobuzele live + cursa potrivită în cloud (traseu pe hartă și întârziere), inclusiv când feed-ul nu are trip_id.
create or replace view public.vehicles_live as
 select v.vehicle_id,
    coalesce(v.route_id, vp.route_id, r.route_id) as route_id,
    v.route_short_name,
    v.trip_id,
    v.shape_id,
    v.direction_id,
    coalesce(v.headsign, t.headsign) as headsign,
    v.trip_start_time,
    v.lat, v.lon, v.speed, v.bearing, v.gps_ts, v.updated_at,
    r.display_color as route_color,
    r.display_text_color as route_text_color,
    vp.trip_id as match_trip_id,
    vp.shape_id as match_shape_id,
    vp.delay_s,
    vp.match
   from vehicles_latest v
     left join vehicle_progress vp on vp.vehicle_id = v.vehicle_id and vp.gps_ts > now() - interval '3 minutes'
     left join gtfs_trips t on t.trip_id = vp.trip_id
     left join lateral ( select rs.route_id, rs.display_color, rs.display_text_color
           from routes_styled rs
          where rs.route_id = coalesce(v.route_id, vp.route_id) or (coalesce(v.route_id, vp.route_id) is null and rs.short_name = v.route_short_name)
         limit 1) r on true
  where v.gps_ts > (now() - '00:03:00'::interval);

grant select on public.vehicles_live to anon, authenticated;

-- Importurile rulează noaptea (ora României 03:23 / 03:41), când nu circulă autobuze.
-- import-gtfs rescrie gtfs_shape_stops → import-osm-stops (platformele pe sens) rulează imediat după.
select cron.alter_job((select jobid from cron.job where jobname = 'tgm-import-gtfs'), schedule := '23 1 * * *');
select cron.schedule('tgm-import-osm', '41 1 * * *', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/import-osm-stops',
    body := '{}'::jsonb,
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 150000
  );
$$);
