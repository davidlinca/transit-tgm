-- Traseul unei linii pe sensuri (tur = direction 0, retur = direction 1), pentru selecția de linie pe hartă.
-- Pentru fiecare sens: traseul principal (cel cu cele mai multe curse) + variantele, cu stațiile în ordine.
create or replace function public.route_patterns(p_route_id text)
returns table (
  direction_id smallint, shape_id text, is_main boolean, trips integer, headsign text,
  from_name text, to_name text, length_m real, coords jsonb, stops jsonb
)
language sql stable
set search_path = public
as $$
  with pat as (
    select coalesce(t.direction_id, 0)::smallint as direction_id, t.shape_id, count(*)::int as trips,
           mode() within group (order by t.headsign) as headsign
      from gtfs_trips t
     where t.route_id = p_route_id and t.shape_id is not null
     group by 1, 2
  ),
  ranked as (
    select pat.*, row_number() over (partition by pat.direction_id order by pat.trips desc, pat.shape_id) = 1 as is_main from pat
  )
  select r.direction_id, r.shape_id, r.is_main, r.trips, r.headsign,
         (select s.name from gtfs_shape_stops ss join gtfs_stops s using (stop_id) where ss.shape_id = r.shape_id order by ss.stop_sequence limit 1),
         (select s.name from gtfs_shape_stops ss join gtfs_stops s using (stop_id) where ss.shape_id = r.shape_id order by ss.stop_sequence desc limit 1),
         sh.length_m,
         coalesce(sh.display_coords, sh.coords),
         (select jsonb_agg(jsonb_build_object('seq', ss.stop_sequence, 'stop_id', ss.stop_id, 'platform_id', ss.platform_id,
                                              'name', s.name, 'along_m', round(ss.along_m)) order by ss.stop_sequence)
            from gtfs_shape_stops ss join gtfs_stops s using (stop_id) where ss.shape_id = r.shape_id)
    from ranked r join gtfs_shapes sh using (shape_id)
   order by r.direction_id, r.is_main desc, r.trips desc
$$;
grant execute on function public.route_patterns(text) to anon, authenticated;

-- Autobuzele live: + sensul cursei potrivite și următoarea stație (pentru „unde e autobuzul” în lista stațiilor)
create or replace view public.vehicles_live with (security_invoker = on) as
 select v.vehicle_id,
    coalesce(v.route_id, vp.route_id, r.route_id) as route_id,
    v.route_short_name,
    v.trip_id,
    v.shape_id,
    coalesce(t.direction_id, v.direction_id) as direction_id,   -- sensul cursei potrivite de noi are prioritate (trip_id-ul din feed poate fi vechi)
    coalesce(v.headsign, t.headsign) as headsign,
    v.trip_start_time,
    v.lat, v.lon, v.speed, v.bearing, v.gps_ts, v.updated_at,
    r.display_color as route_color,
    r.display_text_color as route_text_color,
    vp.trip_id as match_trip_id,
    vp.shape_id as match_shape_id,
    vp.delay_s,
    vp.match,
    ns.stop_id as next_stop_id
   from vehicles_latest v
     left join vehicle_progress vp on vp.vehicle_id = v.vehicle_id and vp.gps_ts > now() - interval '3 minutes'
     left join gtfs_trips t on t.trip_id = vp.trip_id
     left join lateral ( select st.stop_id from gtfs_stop_times st
           where st.trip_id = vp.trip_id and st.along_m > vp.along_m - 15
           order by st.stop_sequence limit 1) ns on true
     left join lateral ( select rs.route_id, rs.display_color, rs.display_text_color
           from routes_styled rs
          where rs.route_id = coalesce(v.route_id, vp.route_id) or (coalesce(v.route_id, vp.route_id) is null and rs.short_name = v.route_short_name)
         limit 1) r on true
  where v.gps_ts > (now() - '00:03:00'::interval);
grant select on public.vehicles_live to anon, authenticated;
