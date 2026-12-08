-- Sosiri „din orar" fără autobuz care să le poată face (8 dec, Piața Teatrului, linia 4).
--
-- Problema: o cursă din orar care ar fi trebuit să fi plecat deja, dar n-are niciun autobuz pe ea, apărea ca
-- „orar 12:56 · acum". Autobuzul liniei era încă pe sensul opus, spre capăt – venea abia după întoarcere.
--
-- Regula nouă pentru sosirile fără GPS (source = 'orar'):
--  - cursa încă n-a plecat de la capăt (start în viitor sau acum < 2 min) → rămâne „orar", ca înainte;
--  - cursa trebuia să fi plecat, dar niciun autobuz nu e pe ea:
--      · dacă un autobuz al liniei e pe cursa care se termină la capătul de unde pleacă aceasta (≤ 300 m),
--        estimăm plecarea = max(ora din orar, sosirea lui la capăt + 2 min întoarcere) → source 'estimat'
--        (ora sosirii = plecarea estimată + timpul din orar până la stație);
--      · altfel → source 'neconfirmat' (în orar, dar niciun autobuz pe traseu acum).
create or replace function public.stop_arrivals(p_stop_id text default null::text, p_platform_id text default null::text,
                                                p_horizon_min integer default 90, p_limit integer default 12)
 returns table(route_id text, route_short_name text, route_color text, route_text_color text, headsign text, trip_id text,
               vehicle_id text, platform_id text, stop_id text, arrival_at timestamp with time zone, minutes integer,
               source text, delay_s integer, distance_m integer, scheduled_at timestamp with time zone)
 language sql
 stable
 set search_path to 'public', 'extensions'
as $function$
  with target as (
    select coalesce(p_stop_id, (select sp.stop_id from stop_platforms sp where sp.platform_id = p_platform_id)) as stop_id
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
  -- autobuzele liniei care termină o cursă lângă capătul de unde pleacă cursa din orar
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
   where (p_platform_id is null or r.platform_id = p_platform_id)
     and r.arrival_at <= now() + make_interval(mins => p_horizon_min)
   order by r.arrival_at
   limit p_limit
$function$;
