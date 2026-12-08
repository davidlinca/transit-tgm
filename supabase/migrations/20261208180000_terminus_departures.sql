-- „La capăt, pleacă la HH:MM” (punctul 5, 8 dec).
--
-- Autobuzele care stau la capăt de linie apăreau fie „la capăt de linie” (cursa încheiată, fără nimic despre ce
-- urmează), fie potrivite deja pe cursa următoare, dar „3 min devreme” (deși doar așteaptă ora de plecare).
-- Acum fiecare autobuz de la capăt primește plecarea următoare:
--   - la începutul cursei lui (≤ 40 m parcurși, ora de start încă neajunsă sau de < 2 min): ora de start a cursei;
--   - la sfârșitul cursei: următoarea cursă a liniei care pleacă de lângă locul unde a ajuns (≤ 300 m), încă
--     nefăcută de alt autobuz. Dacă stau mai multe autobuze la același capăt, primul sosit ia prima plecare,
--     al doilea pe a doua etc.
-- Operatorul nu publică ce autobuz face ce cursă (block_id), așa că e o estimare – marcată ca atare în interfață.

create or replace function public.terminus_departures()
 returns table(vehicle_id text, trip_id text, departs_at timestamptz, headsign text, kind text)
 language sql stable security invoker set search_path to 'public', 'extensions' as $$
  with svc as (select * from active_service_days()),
  vp as (
    select p.*, t.route_id as t_route, t.end_sec, t.start_sec, t.headsign, sh.length_m, sh.geom,
           (p.service_date::timestamp at time zone 'Europe/Bucharest') as base
      from vehicle_progress p
      join gtfs_trips t on t.trip_id = p.trip_id
      join gtfs_shapes sh on sh.shape_id = t.shape_id
     where p.gps_ts > now() - interval '3 minutes'
  ),
  -- la începutul propriei curse, așteptând plecarea
  at_start as (
    select vp.vehicle_id, vp.trip_id, vp.base + make_interval(secs => vp.start_sec) as departs_at, vp.headsign, 'start'::text as kind
      from vp
     where vp.along_m < 40 and vp.base + make_interval(secs => vp.start_sec) > now() - interval '2 minutes'
  ),
  -- la sfârșitul cursei: cine a ajuns și în ce ordine, pe capete (linie + ultima stație)
  at_end as (
    select vp.vehicle_id, vp.t_route, ST_EndPoint(vp.geom) as end_pt,
           (select st.stop_id from gtfs_stop_times st where st.trip_id = vp.trip_id order by st.stop_sequence desc limit 1) as end_stop,
           vp.end_sec
      from vp where vp.along_m >= vp.length_m - 30
  ),
  ranked_veh as (
    select e.*, row_number() over (partition by e.t_route, e.end_stop order by e.end_sec, e.vehicle_id) as rk from at_end e
  ),
  next_trips as (
    select distinct on (rv.vehicle_id, t.trip_id) rv.vehicle_id, rv.t_route, rv.end_stop, t.trip_id, t.headsign,
           s.base + make_interval(secs => t.start_sec) as dep
      from ranked_veh rv
      join gtfs_trips t on t.route_id = rv.t_route
      join svc s on s.service_id = t.service_id
      join gtfs_shapes sh on sh.shape_id = t.shape_id
     where s.base + make_interval(secs => t.start_sec) between now() - interval '3 minutes' and now() + interval '90 minutes'
       and ST_DWithin(ST_StartPoint(sh.geom), rv.end_pt, 300)
       and not exists (select 1 from vehicle_progress o where o.trip_id = t.trip_id and o.gps_ts > now() - interval '3 minutes')
  ),
  -- aceleași plecări pentru toate autobuzele de la același capăt → numerotate o singură dată
  trips_ranked as (
    select x.*, dense_rank() over (partition by x.t_route, x.end_stop order by x.dep, x.trip_id) as tk
      from (select distinct t_route, end_stop, trip_id, headsign, dep from next_trips) x
  )
  select a.vehicle_id, a.trip_id, a.departs_at, a.headsign, a.kind from at_start a
  union all
  select rv.vehicle_id, tr.trip_id, tr.dep, tr.headsign, 'urmatoarea'
    from ranked_veh rv
    join trips_ranked tr on tr.t_route = rv.t_route and tr.end_stop = rv.end_stop and tr.tk = rv.rk
$$;
grant execute on function public.terminus_departures() to anon, authenticated;

create or replace view public.vehicles_live with (security_invoker = true) as
 select v.vehicle_id,
    coalesce(v.route_id, vp.route_id, r.route_id) as route_id,
    v.route_short_name,
    case when vp.trip_id is not null then vp.trip_id when fc.ok then v.trip_id end as trip_id,
    case when vp.shape_id is not null then vp.shape_id when fc.ok then v.shape_id end as shape_id,
    case when vp.trip_id is not null then t.direction_id when fc.ok then v.direction_id end as direction_id,
    coalesce(t.headsign, case when fc.ok then v.headsign end) as headsign,
    v.trip_start_time,
    v.lat, v.lon, v.speed, v.bearing, v.gps_ts, v.updated_at,
    r.display_color as route_color,
    r.display_text_color as route_text_color,
    vp.trip_id as match_trip_id,
    vp.shape_id as match_shape_id,
    -- la capăt (sfârșit de cursă) sau la începutul cursei, așteptând plecarea: întârzierea nu înseamnă nimic
    case when tm.at_end or td.kind = 'start' then null else vp.delay_s end as delay_s,
    vp.match,
    ns.stop_id as next_stop_id,
    v.trip_id as feed_trip_id,
    v.shape_id as feed_shape_id,
    coalesce(tm.at_end, false) or coalesce(td.kind = 'start', false) as at_terminus,
    td.departs_at,
    td.headsign as departs_headsign,
    td.trip_id as departs_trip_id
   from vehicles_latest v
     left join vehicle_progress vp on vp.vehicle_id = v.vehicle_id and vp.gps_ts > now() - interval '3 minutes'
     left join gtfs_trips t on t.trip_id = vp.trip_id
     left join lateral (select v.trip_id is not null and trip_is_current(v.trip_id, v.gps_ts) as ok) fc on true
     left join lateral (select vp.along_m >= sh.length_m - 30 as at_end from gtfs_shapes sh where sh.shape_id = vp.shape_id) tm on true
     left join lateral (select st.stop_id from gtfs_stop_times st
                         where st.trip_id = vp.trip_id and st.along_m > vp.along_m - 15
                         order by st.stop_sequence limit 1) ns on true
     left join lateral (select rs.route_id, rs.display_color, rs.display_text_color from routes_styled rs
                         where rs.route_id = coalesce(v.route_id, vp.route_id)
                            or (coalesce(v.route_id, vp.route_id) is null and rs.short_name = v.route_short_name)
                         limit 1) r on true
     left join terminus_departures() td on td.vehicle_id = v.vehicle_id
  where v.gps_ts > now() - interval '3 minutes';
grant select on public.vehicles_live to anon, authenticated;
