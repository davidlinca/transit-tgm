-- API pentru pagina „Km și viteză” (10 dec 2026)
--
-- ops_overview(de, până, tip zi)  – tot ce arată pagina, pentru perioada aleasă și pentru perioada de aceeași lungime
--                                   de dinainte (ca să comparăm). Zilele excluse (colectare sub 90%) nu intră.
-- ops_speed_map(de, până, interval, tip zi) – porțiunile rețelei cu viteza din intervalul orar ales, ca GeoJSON.
--
-- Definiții (aceleași peste tot):
--   viteza comercială  = distanța parcursă pe cursă / timpul de la prima la ultima stație, cu tot cu opririle;
--                        viteza din orar = aceeași distanță / timpul din orar pe aceeași porțiune;
--   ore pierdute       = pe fiecare porțiune stație → stație, timpul în plus față de intervalul orar cel mai rapid
--                        al aceleiași porțiuni (de obicei dimineața devreme sau seara), adunat pe toate trecerile.
--                        Reperul („cât durează când e liber”) se ia din ultimele 28 de zile până la sfârșitul perioadei,
--                        oricare ar fi perioada aleasă: așa ziua de ieri, săptămâna și luna se pot compara și aduna;
--   curse simultane    = câte curse sunt în desfășurare în același timp, în medie, într-o oră:
--                        după orar, și „la viteza reală” = după orar × (durata reală / durata din orar a curselor din ora aceea).

create or replace function public.ops_days(p_from date, p_to date, p_day_type text default null)
returns date[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(d order by d), '{}'::date[]) from (
    select distinct v.service_date as d from rpt_vehicle_day v
     where v.service_date between p_from and p_to
       and not exists (select 1 from rpt_day_quality q where q.service_date = v.service_date and q.excluded)
       and (p_day_type is null or rpt_day_type(v.service_date) = p_day_type)) x
$$;

-- Reperul fiecărei porțiuni: timpul mediu în intervalul orar cel mai rapid (cu cel puțin 20 de treceri),
-- din ultimele 28 de zile cu date până la p_to.
create or replace function public.ops_seg_ref(p_to date)
returns table(from_stop text, to_stop text, tref numeric)
language sql stable security definer set search_path = public as $$
  with sg as (
    select s.from_stop, s.to_stop, s.band, sum(s.n) as n, sum(s.act_s)::numeric as act
      from rpt_segment_day s where s.service_date = any(ops_days(p_to - 27, p_to, null)) group by 1, 2, 3
  )
  select sg.from_stop, sg.to_stop, min(sg.act / sg.n) filter (where sg.n >= 20) from sg group by 1, 2
$$;

create or replace function public.ops_summary(p_days date[], p_ref_to date) returns jsonb
language sql stable security definer set search_path = public as $$
  with v as (
    select count(distinct service_date) as nd, sum(km_gps) as km_gps, sum(km_trip) as km_trip, count(*) as bus_days,
           sum(h_span) as h_span, sum(h_trip) as h_trip, sum(h_nogps) as h_nogps
      from rpt_vehicle_day where service_date = any(p_days)
  ),
  t as (
    select sum(km_sched) as km_sched, sum(km_realized) as km_real, count(*) as trips_sched,
           count(*) filter (where status = 'realizata') as trips_real, count(*) filter (where status <> 'neobservata') as trips_seen
      from rpt_trip_day where service_date = any(p_days)
  ),
  s as (select sum(dist_m)::numeric as dist, sum(act_s)::numeric as act, sum(sched_s)::numeric as sch, sum(trips) as trips
          from rpt_speed_rh_day where service_date = any(p_days)),
  rf as (select * from ops_seg_ref(p_ref_to)),
  -- pierderea se socotește pe fiecare zi, apoi se adună: media perioadei = media zilelor ei
  lo as (select sum(greatest(0, d.act_s - d.n * rf.tref)) as lost_s
           from rpt_segment_day d join rf using (from_stop, to_stop)
          where d.service_date = any(p_days) and rf.tref is not null)
  select case when v.nd = 0 then null else jsonb_build_object(
    'days', v.nd,
    'km_gps_day', round(v.km_gps / v.nd), 'km_trip_day', round(v.km_trip / v.nd),
    'km_dead_day', round((v.km_gps - v.km_trip) / v.nd), 'dead_pct', round(100 * (v.km_gps - v.km_trip) / nullif(v.km_gps, 0), 1),
    'km_sched_day', round(t.km_sched / v.nd), 'km_real_day', round(t.km_real / v.nd),
    'real_pct', round(100 * t.km_real / nullif(t.km_sched, 0), 1),
    'trips_sched_day', round(t.trips_sched::numeric / v.nd), 'trips_seen_pct', round(100.0 * t.trips_seen / nullif(t.trips_sched, 0), 1),
    'buses_day', round(v.bus_days::numeric / v.nd, 1), 'km_per_bus', round(v.km_gps / nullif(v.bus_days, 0)),
    'h_span_bus', round(v.h_span / nullif(v.bus_days, 0), 1), 'h_trip_bus', round(v.h_trip / nullif(v.bus_days, 0), 1),
    'nogps_pct', round(100 * v.h_nogps / nullif(v.h_span, 0), 1),
    'speed_act', round(s.dist / nullif(s.act, 0) * 3.6, 1), 'speed_sched', round(s.dist / nullif(s.sch, 0) * 3.6, 1),
    'time_extra_pct', round((s.act / nullif(s.sch, 0) - 1) * 100, 1), 'speed_trips', s.trips,
    'lost_h_day', round(lo.lost_s / 3600 / v.nd, 1)) end
    from v, t, s, lo
$$;

create or replace function public.ops_overview(p_from date, p_to date, p_day_type text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_len   int := p_to - p_from + 1;
  v_days  date[] := ops_days(p_from, p_to, p_day_type);
  v_pdays date[] := ops_days(p_from - (p_to - p_from + 1), p_from - 1, p_day_type);
  v_nd    int;
  v_cost  numeric := nullif((select value from rpt_settings where key = 'cost_bus_hour_lei'), 0);
  r jsonb;
begin
  v_nd := cardinality(v_days);
  with
  hs as (
    select hour, sum(dist_m)::numeric as dist, sum(act_s)::numeric as act, sum(sched_s)::numeric as sch, sum(trips) as trips
      from rpt_speed_rh_day where service_date = any(v_days) group by hour
  ),
  hf as (
    select hour, avg(sched_conc) as conc, avg(veh_moving) as moving, avg(veh_trip) as in_trip
      from rpt_fleet_hour_day where service_date = any(v_days) group by hour
  ),
  hours as (
    select coalesce(hf.hour, hs.hour) as hour, hs.trips,
           round(hs.dist / nullif(hs.act, 0) * 3.6, 1) as act_kmh, round(hs.dist / nullif(hs.sch, 0) * 3.6, 1) as sched_kmh,
           round(hf.conc, 1) as conc, round(hf.conc * hs.act / nullif(hs.sch, 0), 1) as need_real,
           round(hf.moving, 1) as moving, round(hf.in_trip, 1) as in_trip
      from hf full join hs on hs.hour = hf.hour
  ),
  sg as (
    select from_stop, to_stop, band, sum(n) as n, sum(act_s)::numeric as act, sum(sched_s)::numeric as sch, avg(dist_m)::numeric as dist
      from rpt_segment_day where service_date = any(v_days) group by 1, 2, 3
  ),
  rf as (
    select r.from_stop, r.to_stop, r.tref, d.dist
      from ops_seg_ref(p_to) r
      join (select from_stop, to_stop, avg(dist) as dist from sg group by 1, 2) d using (from_stop, to_stop)
  ),
  dl as (
    select d.from_stop, d.to_stop, d.band, greatest(0, d.act_s - d.n * rf.tref) as lost_s
      from rpt_segment_day d join rf using (from_stop, to_stop)
     where d.service_date = any(v_days) and rf.tref is not null
  ),
  dlb as (select band, sum(lost_s) as lost_s from dl group by band),
  dls as (select from_stop, to_stop, sum(lost_s) as lost_s from dl group by 1, 2),
  sgn as (select from_stop, to_stop, sum(n) as n from sg group by 1, 2),
  bands as (
    select sg.band, round(sum(sg.n * sg.dist) / nullif(sum(sg.act), 0) * 3.6, 1) as kmh,
           round(max(dlb.lost_s) / 3600 / greatest(v_nd, 1), 1) as lost_h_day
      from sg left join dlb using (band) group by sg.band
  ),
  segl as (
    select rf.from_stop, rf.to_stop, rf.dist, rf.tref,
           dls.lost_s / 3600 / greatest(v_nd, 1) as lost_h_day, sgn.n::numeric / greatest(v_nd, 1) as n_day
      from rf join dls using (from_stop, to_stop) join sgn using (from_stop, to_stop) where rf.tref is not null
  ),
  worst as (
    select distinct on (from_stop, to_stop) from_stop, to_stop, band, dist / (act / n) * 3.6 as kmh, dist / (sch / n) * 3.6 as sched_kmh
      from sg where n >= 20 order by from_stop, to_stop, act / n / dist desc
  ),
  rts as (
    select d.from_stop, d.to_stop, array_agg(distinct gr.short_name order by gr.short_name) as names
      from rpt_segment_day d cross join unnest(d.routes) as u(route_id) left join gtfs_routes gr on gr.route_id = u.route_id
     where d.service_date = any(v_days) group by 1, 2
  ),
  top_seg as (
    select l.*, w.band, w.kmh, w.sched_kmh, fs.name as from_name, ts.name as to_name, rts.names
      from segl l
      join worst w using (from_stop, to_stop)
      left join gtfs_stops fs on fs.stop_id = l.from_stop
      left join gtfs_stops ts on ts.stop_id = l.to_stop
      left join rts using (from_stop, to_stop)
     order by l.lost_h_day desc limit 15
  ),
  lt as (
    select route_id, sum(km_sched) as km_sched, sum(km_realized) as km_real, count(*) as trips_sched,
           count(*) filter (where status = 'realizata') as trips_real
      from rpt_trip_day where service_date = any(v_days) group by route_id
  ),
  ls as (
    select route_id, sum(dist_m)::numeric as dist, sum(act_s)::numeric as act, sum(sched_s)::numeric as sch, sum(trips) as trips,
           sum(dist_m) filter (where hour between 14 and 17)::numeric as dist_pk, sum(act_s) filter (where hour between 14 and 17)::numeric as act_pk,
           sum(sched_s) filter (where hour between 14 and 17)::numeric as sch_pk
      from rpt_speed_rh_day where service_date = any(v_days) group by route_id
  ),
  lb as (
    select u.route_id, count(*)::numeric / greatest(v_nd, 1) as buses_day
      from rpt_vehicle_day v cross join unnest(v.routes) as u(route_id)
     where v.service_date = any(v_days) group by u.route_id
  ),
  lines as (
    select gr.route_id, gr.short_name, gr.sort_order,
           round(lt.km_sched / greatest(v_nd, 1)) as km_sched_day, round(lt.km_real / greatest(v_nd, 1)) as km_real_day,
           round(100 * lt.km_real / nullif(lt.km_sched, 0), 1) as real_pct,
           round(lt.trips_sched::numeric / greatest(v_nd, 1)) as trips_day,
           round(ls.dist / nullif(ls.act, 0) * 3.6, 1) as act_kmh, round(ls.dist / nullif(ls.sch, 0) * 3.6, 1) as sched_kmh,
           round((ls.act / nullif(ls.sch, 0) - 1) * 100, 1) as time_extra_pct,
           round(ls.dist_pk / nullif(ls.act_pk, 0) * 3.6, 1) as peak_kmh, round(ls.dist_pk / nullif(ls.sch_pk, 0) * 3.6, 1) as peak_sched_kmh,
           ls.trips as speed_trips, round(lb.buses_day, 1) as buses_day
      from gtfs_routes gr
      left join lt on lt.route_id = gr.route_id
      left join ls on ls.route_id = gr.route_id
      left join lb on lb.route_id = gr.route_id
     where lt.route_id is not null
  ),
  veh as (
    select vehicle_id, count(*) as days, avg(km_gps) as km_day, avg(km_trip) as km_trip_day, avg(h_span) as h_span,
           avg(trips) as trips_day, sum(km_gps) as km_total
      from rpt_vehicle_day where service_date = any(v_days) group by vehicle_id
  ),
  vroutes as (
    select vehicle_id, array_agg(distinct coalesce(gr.short_name, u.route_id) order by coalesce(gr.short_name, u.route_id)) as names
      from rpt_vehicle_day v cross join unnest(v.routes) as u(route_id) left join gtfs_routes gr on gr.route_id = u.route_id
     where v.service_date = any(v_days) group by vehicle_id
  ),
  vd as (select km_gps from rpt_vehicle_day where service_date = any(v_days)),
  excl as (select array_agg(service_date order by service_date) as d from rpt_day_quality
            where excluded and service_date between p_from and p_to)
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'day_type', p_day_type, 'days', to_jsonb(v_days), 'days_excluded', coalesce((select to_jsonb(d) from excl), '[]'::jsonb),
    'prev_from', p_from - v_len, 'prev_to', p_from - 1, 'prev_days', to_jsonb(v_pdays),
    'cost_bus_hour', v_cost,
    'summary', ops_summary(v_days, p_to),
    'prev', case when cardinality(v_pdays) > 0 then ops_summary(v_pdays, p_to) end,
    'hours', coalesce((select jsonb_agg(to_jsonb(h) order by h.hour) from hours h where h.conc > 0 or h.trips > 0), '[]'::jsonb),
    'bands', coalesce((select jsonb_agg(jsonb_build_object('band', b.band, 'label', rpt_band_label(b.band), 'kmh', b.kmh, 'lost_h_day', b.lost_h_day) order by b.band) from bands b), '[]'::jsonb),
    'segments', coalesce((select jsonb_agg(jsonb_build_object(
        'from_stop', t.from_stop, 'to_stop', t.to_stop, 'from_name', t.from_name, 'to_name', t.to_name, 'lines', t.names,
        'dist_m', round(t.dist), 'lost_h_day', round(t.lost_h_day, 2), 'n_day', round(t.n_day),
        'band', t.band, 'band_label', rpt_band_label(t.band), 'kmh', round(t.kmh, 1), 'sched_kmh', round(t.sched_kmh, 1),
        'ref_kmh', round(t.dist / t.tref * 3.6, 1)) order by t.lost_h_day desc) from top_seg t), '[]'::jsonb),
    'lines', coalesce((select jsonb_agg(to_jsonb(l) order by l.sort_order nulls last, l.short_name) from lines l), '[]'::jsonb),
    'vehicles', jsonb_build_object(
        'n', (select count(*) from veh),
        'p10', (select round(percentile_cont(0.1) within group (order by km_gps)) from vd),
        'p50', (select round(percentile_cont(0.5) within group (order by km_gps)) from vd),
        'p90', (select round(percentile_cont(0.9) within group (order by km_gps)) from vd),
        'top', coalesce((select jsonb_agg(x) from (
            select jsonb_build_object('vehicle_id', veh.vehicle_id, 'days', veh.days, 'km_day', round(veh.km_day), 'km_total', round(veh.km_total),
                     'km_trip_day', round(veh.km_trip_day), 'h_span', round(veh.h_span, 1), 'trips_day', round(veh.trips_day, 1), 'lines', vr.names) as x
              from veh left join vroutes vr using (vehicle_id) order by veh.km_day desc limit 10) y), '[]'::jsonb),
        'low', coalesce((select jsonb_agg(x) from (
            select jsonb_build_object('vehicle_id', veh.vehicle_id, 'days', veh.days, 'km_day', round(veh.km_day), 'km_total', round(veh.km_total),
                     'km_trip_day', round(veh.km_trip_day), 'h_span', round(veh.h_span, 1), 'trips_day', round(veh.trips_day, 1), 'lines', vr.names) as x
              from veh left join vroutes vr using (vehicle_id) where veh.km_day < 80 order by veh.km_day limit 10) y), '[]'::jsonb),
        'all', coalesce((select jsonb_agg(x order by (x->>'km_day')::numeric desc) from (
            select jsonb_build_object('vehicle_id', veh.vehicle_id, 'days', veh.days, 'km_day', round(veh.km_day), 'km_total', round(veh.km_total),
                     'km_trip_day', round(veh.km_trip_day), 'h_span', round(veh.h_span, 1), 'trips_day', round(veh.trips_day, 1), 'lines', vr.names) as x
              from veh left join vroutes vr using (vehicle_id)) y), '[]'::jsonb))
  ) into r;
  return r;
end $$;

create or replace function public.ops_speed_map(p_from date, p_to date, p_band text, p_day_type text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_days date[] := ops_days(p_from, p_to, p_day_type);
  v_nd int;
  r jsonb;
begin
  v_nd := greatest(cardinality(v_days), 1);
  with sg as (
    select from_stop, to_stop, band, sum(n) as n, sum(act_s)::numeric as act, sum(sched_s)::numeric as sch, avg(dist_m)::numeric as dist
      from rpt_segment_day where service_date = any(v_days) group by 1, 2, 3
  ),
  rf as (select * from ops_seg_ref(p_to)),
  b as (select * from sg where band = p_band),
  dl as (
    select d.from_stop, d.to_stop, sum(greatest(0, d.act_s - d.n * rf.tref)) as lost_s
      from rpt_segment_day d join rf using (from_stop, to_stop)
     where d.service_date = any(v_days) and d.band = p_band and rf.tref is not null group by 1, 2
  ),
  rts as (
    select d.from_stop, d.to_stop, array_agg(distinct gr.short_name order by gr.short_name) as names
      from rpt_segment_day d cross join unnest(d.routes) as u(route_id) left join gtfs_routes gr on gr.route_id = u.route_id
     where d.service_date = any(v_days) group by 1, 2
  )
  select jsonb_build_object('type', 'FeatureCollection', 'band', p_band, 'label', rpt_band_label(p_band), 'days', cardinality(v_days),
    'features', coalesce(jsonb_agg(jsonb_build_object(
      'type', 'Feature',
      'geometry', jsonb_build_object('type', 'LineString', 'coordinates', g.coords),
      'properties', jsonb_build_object(
        'from_stop', g.from_stop, 'to_stop', g.to_stop, 'from_name', fs.name, 'to_name', ts.name, 'lines', rts.names,
        'n_day', round(coalesce(b.n, 0)::numeric / v_nd, 1),
        'kmh', case when b.n >= 5 then round(b.dist / (b.act / b.n) * 3.6, 1) end,
        'sched_kmh', case when b.n >= 5 then round(b.dist / (b.sch / b.n) * 3.6, 1) end,
        'ref_kmh', case when rf.tref is not null then round(b.dist / rf.tref * 3.6, 1) end,
        'lost_h_day', case when b.n >= 5 and rf.tref is not null then round(coalesce(dl.lost_s, 0) / 3600 / v_nd, 2) end))), '[]'::jsonb))
    into r
    from rpt_segment_geom g
    left join b on b.from_stop = g.from_stop and b.to_stop = g.to_stop
    left join rf on rf.from_stop = g.from_stop and rf.to_stop = g.to_stop
    left join dl on dl.from_stop = g.from_stop and dl.to_stop = g.to_stop
    left join rts on rts.from_stop = g.from_stop and rts.to_stop = g.to_stop
    left join gtfs_stops fs on fs.stop_id = g.from_stop
    left join gtfs_stops ts on ts.stop_id = g.to_stop;
  return r;
end $$;

revoke all on function public.ops_days(date, date, text) from public, anon, authenticated;
revoke all on function public.ops_seg_ref(date) from public, anon, authenticated;
revoke all on function public.ops_summary(date[], date) from public, anon, authenticated;
grant execute on function public.ops_overview(date, date, text) to anon, authenticated;
grant execute on function public.ops_speed_map(date, date, text, text) to anon, authenticated;
