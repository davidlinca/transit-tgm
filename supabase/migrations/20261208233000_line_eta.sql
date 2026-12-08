-- Pagina liniei (8 dec 21:20): minutele până la fiecare stație a unui sens.
-- Pentru fiecare stație: primul autobuz care urmează să treacă pe acolo –
--   live: autobuzele liniei pe sensul ales (vehicle_progress), ora din orar a cursei lor la stație + întârzierea lor
--         (ca în stop_arrivals: la începutul cursei nu „câștigă” timp, altfel cel mult 2 min mai devreme);
--   orar: dacă niciun autobuz live nu mai trece prin stație, următoarea cursă din orar care n-are încă autobuz;
--   neconfirmat: cursa din orar ar fi trebuit să fi plecat deja, dar n-are autobuz (poate nu circulă).
-- Rezultat: o linie pe stație; ~60 ms pe linie.
create or replace function public.line_eta(p_route_id text, p_direction integer)
 returns table(stop_id text, arrival_at timestamptz, source text, vehicle_id text)
 language sql stable security invoker set search_path to 'public' as $$
  with live as (
    select vp.vehicle_id, vp.trip_id, vp.along_m, vp.delay_s,
           (vp.service_date::timestamp at time zone 'Europe/Bucharest') as base,
           (select min(x.along_m) from gtfs_stop_times x where x.trip_id = vp.trip_id) as first_along
      from vehicle_progress vp join gtfs_trips t on t.trip_id = vp.trip_id
     where t.route_id = p_route_id and t.direction_id = p_direction and vp.gps_ts > now() - interval '3 minutes'
  ), live_eta as (
    select st.stop_id, l.vehicle_id,
           l.base + make_interval(secs => st.arrival_sec
             + case when l.along_m < l.first_along + 40 then greatest(coalesce(l.delay_s, 0), 0)
                    else greatest(coalesce(l.delay_s, 0), -120) end) as arrival_at
      from live l join gtfs_stop_times st on st.trip_id = l.trip_id
     where st.along_m > l.along_m - 15
  ), sched as (
    select st.stop_id, s.base + make_interval(secs => st.arrival_sec) as arrival_at,
           s.base + make_interval(secs => t.start_sec) < now() as started
      from gtfs_trips t
      join active_service_days() s on s.service_id = t.service_id
      join gtfs_stop_times st on st.trip_id = t.trip_id
     where t.route_id = p_route_id and t.direction_id = p_direction
       and not exists (select 1 from live l where l.trip_id = t.trip_id)
       and s.base + make_interval(secs => st.arrival_sec) between now() and now() + interval '90 minutes'
  ), best_live as (
    select distinct on (stop_id) stop_id, arrival_at, vehicle_id from live_eta
     where arrival_at > now() - interval '1 minute' order by stop_id, arrival_at
  ), best_sched as (            -- cursele din orar care n-au plecat încă
    select distinct on (stop_id) stop_id, arrival_at from sched where not started order by stop_id, arrival_at
  ), best_ghost as (            -- cursele care ar fi trebuit să plece, dar n-au autobuz: doar dacă nu e nimic altceva
    select distinct on (stop_id) stop_id, arrival_at from sched where started order by stop_id, arrival_at
  ), pick as (
    select coalesce(l.stop_id, s.stop_id, g.stop_id) as stop_id,
           case when l.stop_id is not null and (s.arrival_at is null or l.arrival_at <= s.arrival_at + interval '2 minutes') then 'gps'
                when s.stop_id is not null then 'orar' else 'neconfirmat' end as source,
           l.arrival_at as la, l.vehicle_id, s.arrival_at as sa, g.arrival_at as ga
      from best_live l
      full join best_sched s on s.stop_id = l.stop_id
      full join best_ghost g on g.stop_id = coalesce(l.stop_id, s.stop_id)
  )
  select stop_id,
         case source when 'gps' then la when 'orar' then sa else ga end,
         source,
         case when source = 'gps' then vehicle_id end
    from pick
$$;
grant execute on function public.line_eta(text, integer) to anon, authenticated;
