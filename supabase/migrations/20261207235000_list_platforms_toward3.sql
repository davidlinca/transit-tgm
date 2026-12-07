-- O platformă poate deservi acum linii cu destinații diferite (platformele de pe aceeași bordură sunt unite) → până la 3 destinații în „spre …”.
create or replace function public.list_platforms(p_platform_ids text[] default null)
returns table (
  platform_id text, stop_id text, name text, lat double precision, lon double precision, travel_bearing real,
  confidence text, source text, needs_review boolean, note text, routes text[], toward text
)
language sql stable
set search_path = public
as $$
  select p.platform_id, p.stop_id, s.name, p.lat, p.lon, p.travel_bearing, p.confidence, p.source, p.needs_review, p.note,
         (select array_agg(r.short_name order by r.sort_order) from gtfs_routes r where r.route_id = any(p.route_ids)) as routes,
         (select string_agg(h, ' / ') from (
             select t.headsign as h from gtfs_trips t where t.shape_id = any(p.shape_ids) and t.headsign is not null
              group by t.headsign order by count(*) desc limit 3) x) as toward
    from stop_platforms p join gtfs_stops s using (stop_id)
   where p_platform_ids is null or p.platform_id = any(p_platform_ids)
$$;
