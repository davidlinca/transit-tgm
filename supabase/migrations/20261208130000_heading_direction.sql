-- Sensul de mers corect (tur/retur) pentru fiecare autobuz.
--
-- Problema (audit 8 dec): ~2/3 din pozițiile din feed vin fără viteză/direcție de mers, iar trip_id-ul din feed
-- e adesea vechi (38% din poziții indică o cursă terminată de peste 30 min). Fără direcție, potrivirea pe cursă
-- alegea doar după întârziere și, unde tur și retur merg pe aceeași stradă, punea autobuzul pe sensul opus
-- (15% din cazuri la pornire „la rece", 59 din 397 într-un test pe date reale).
--
-- Soluția:
-- 1. Direcția de mers o calculăm noi din deplasarea reală: ultima poziție a aceluiași autobuz de acum ≤ 90 s,
--    aflată la ≥ 25 m. Pe același test: 0 din 397 pe sensul greșit, nicio potrivire pierdută.
-- 2. vehicles_live: traseul și sensul vin din potrivirea noastră; câmpurile din feed sunt folosite doar dacă
--    cursa din feed e în desfășurare acum (nu una veche).
-- 3. La capăt de linie (cursa terminată, autobuzul așteaptă) nu mai afișăm întârzierea cursei încheiate: at_terminus.

create or replace function public.refresh_vehicle_progress()
 returns integer
 language plpgsql
 set search_path to 'public', 'extensions'
as $function$
declare
  v record; prev record; best record; mv record;
  n int := 0;
  new_along real;
  use_speed real; use_bearing real;
begin
  for v in select * from vehicles_latest vl where vl.gps_ts > now() - interval '3 minutes' loop
    select * into prev from vehicle_progress p where p.vehicle_id = v.vehicle_id;
    if prev.gps_ts = v.gps_ts then continue; end if;

    -- direcția de mers din deplasarea reală (feed-ul o trimite rar)
    select degrees(ST_Azimuth(ST_Transform(ST_SetSRID(ST_MakePoint(p.lon, p.lat), 4326), 32635),
                              ST_Transform(ST_SetSRID(ST_MakePoint(v.lon, v.lat), 4326), 32635)))::real as az
      into mv
      from positions p
     where p.vehicle_id = v.vehicle_id and p.gps_ts < v.gps_ts and p.gps_ts > v.gps_ts - interval '90 seconds'
       and ST_DistanceSphere(ST_MakePoint(p.lon, p.lat), ST_MakePoint(v.lon, v.lat)) >= 25
     order by p.gps_ts desc
     limit 1;
    if mv.az is not null then
      use_speed := greatest(coalesce(v.speed, 0), 10); use_bearing := mv.az;
    else
      use_speed := v.speed; use_bearing := v.bearing;
    end if;

    select * into best from match_vehicle(v.trip_id, v.route_id, v.route_short_name, v.lon, v.lat, use_speed, use_bearing, v.gps_ts,
                                          prev.trip_id, prev.shape_id, prev.along_m, prev.gps_ts);
    if best.trip_id is null then
      delete from vehicle_progress where vehicle_id = v.vehicle_id;
      continue;
    end if;

    new_along := best.along;
    if prev.trip_id = best.trip_id and new_along < prev.along_m and prev.along_m - new_along < 200 then
      new_along := prev.along_m;
    end if;

    if prev.trip_id = best.trip_id and prev.service_date = best.day then
      perform record_passages(v.vehicle_id, best.trip_id, best.day, best.match, prev.along_m, prev.gps_ts, new_along, v.gps_ts);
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
$function$;

-- Cursa din feed e „în desfășurare" dacă ora curentă e între începutul ei −20 min și sfârșitul +45 min
-- (aceeași fereastră ca la potrivire).
create or replace function public.trip_is_current(p_trip_id text, p_ts timestamptz)
 returns boolean language sql stable set search_path to 'public', 'extensions' as $$
  select exists (
    select 1 from gtfs_trips t join active_service_days(p_ts) s on s.service_id = t.service_id
     where t.trip_id = p_trip_id
       and extract(epoch from p_ts - s.base) between t.start_sec - 1200 and t.end_sec + 2700)
$$;

create or replace view public.vehicles_live with (security_invoker = true) as
 select v.vehicle_id,
    coalesce(v.route_id, vp.route_id, r.route_id) as route_id,
    v.route_short_name,
    case when vp.trip_id is not null then vp.trip_id when fc.ok then v.trip_id end as trip_id,
    -- traseul pe care desenăm autobuzul: al cursei potrivite; al feed-ului doar dacă acea cursă e în desfășurare
    case when vp.shape_id is not null then vp.shape_id when fc.ok then v.shape_id end as shape_id,
    case when vp.trip_id is not null then t.direction_id when fc.ok then v.direction_id end as direction_id,
    coalesce(t.headsign, case when fc.ok then v.headsign end) as headsign,
    v.trip_start_time,
    v.lat, v.lon, v.speed, v.bearing, v.gps_ts, v.updated_at,
    r.display_color as route_color,
    r.display_text_color as route_text_color,
    vp.trip_id as match_trip_id,
    vp.shape_id as match_shape_id,
    -- la capătul cursei autobuzul așteaptă următoarea plecare: întârzierea cursei încheiate nu mai înseamnă nimic
    case when tm.at_end then null else vp.delay_s end as delay_s,
    vp.match,
    ns.stop_id as next_stop_id,
    v.trip_id as feed_trip_id,
    v.shape_id as feed_shape_id,
    coalesce(tm.at_end, false) as at_terminus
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
  where v.gps_ts > now() - interval '3 minutes';

grant select on public.vehicles_live to anon, authenticated;
