-- API pentru Panou (11 dec 2026): panel_overview(de, până)
--
-- Tot ce are nevoie conducerea pe un singur ecran, pentru perioada aleasă și pentru perioada de aceeași lungime
-- de dinainte: indicatorii din Raport, km și viteza, seriile pe ultimele 30 de zile (pentru tendințe), cauzele
-- întârzierilor, schimbările pe linii, coridoarele urmărite, starea sursei GPS, joburile de noapte și costurile.
-- Zilele excluse (colectare sub 90%) nu intră în cifre și apar ca goluri în serii.

create or replace function public.panel_overview(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public set enable_nestloop = off as $$
declare
  v_pfrom date := p_from - (p_to - p_from + 1);
  v_pto   date := p_from - 1;
  v_days  date[] := ops_days(p_from, p_to, null);
  v_pdays date[] := ops_days(p_from - (p_to - p_from + 1), p_from - 1, null);
  v_nd    int;
  v_pnd   int;
  v_e     int := coalesce((select value from rpt_settings where key = 'early_s'), 60);
  v_l     int := coalesce((select value from rpt_settings where key = 'late_s'), 180);
  v_s0    date := p_to - 29;
  r jsonb;
begin
  v_nd := greatest(cardinality(v_days), 1);
  v_pnd := greatest(cardinality(v_pdays), 1);
  with
  -- ——— serii pe ultimele 30 de zile ———
  sd as (select x::date as day from generate_series(v_s0, p_to, interval '1 day') x),
  sq as (select service_date, excluded, (metrics->>'gps_coverage_pct')::numeric as gps
           from rpt_day_quality where service_date between v_s0 and p_to),
  spu as (select r.service_date, sum(h.on_time) as ok, sum(h.total) as tot
            from rpt_route_hour_day r cross join lateral rpt_hist_split(r.hist, v_e, v_l) h
           where r.service_date between v_s0 and p_to group by 1),
  str as (select service_date, 100.0 * count(*) filter (where status = 'realizata') / nullif(count(*), 0) as real_pct
            from rpt_trip_day where service_date between v_s0 and p_to group by 1),
  ssp as (select service_date, sum(dist_m)::numeric / nullif(sum(act_s), 0) * 3.6 as kmh, sum(dist_m)::numeric / nullif(sum(sched_s), 0) * 3.6 as kmh_s
            from rpt_speed_rh_day where service_date between v_s0 and p_to group by 1),
  svd as (select service_date, 100 * (sum(km_gps) - sum(km_trip)) / nullif(sum(km_gps), 0) as dead_pct, sum(km_gps) as km
            from rpt_vehicle_day where service_date between v_s0 and p_to group by 1),
  srf as (select * from ops_seg_ref(p_to)),
  slo as (select d.service_date, sum(greatest(0, d.act_s - d.n * srf.tref)) / 3600 as lost_h
            from rpt_segment_day d join srf using (from_stop, to_stop)
           where srf.tref is not null and d.service_date between v_s0 and p_to group by 1),
  sdl as (select service_date, 100.0 * sum(arr_late) / nullif(sum(trips), 0) as arr_late_pct,
                 100.0 * sum(late_from_start) / nullif(sum(arr_late), 0) as from_start_pct
            from rpt_trip_delay_day where service_date between v_s0 and p_to group by 1),
  series as (
    select jsonb_agg(jsonb_build_object(
             'day', sd.day, 'excluded', coalesce(sq.excluded, false),
             'on_time', case when not coalesce(sq.excluded, false) then round(100.0 * spu.ok / nullif(spu.tot, 0), 1) end,
             'real_pct', case when not coalesce(sq.excluded, false) then round(str.real_pct, 1) end,
             'gps', case when not coalesce(sq.excluded, false) then sq.gps end,
             'kmh', round(ssp.kmh, 1), 'kmh_sched', round(ssp.kmh_s, 1),
             'dead_pct', round(svd.dead_pct, 1), 'km', round(svd.km),
             'lost_h', round(slo.lost_h, 1),
             'arr_late_pct', case when not coalesce(sq.excluded, false) then round(sdl.arr_late_pct, 1) end,
             'from_start_pct', case when not coalesce(sq.excluded, false) then round(sdl.from_start_pct, 1) end) order by sd.day) as j
      from sd
      left join sq on sq.service_date = sd.day left join spu on spu.service_date = sd.day
      left join str on str.service_date = sd.day left join ssp on ssp.service_date = sd.day
      left join svd on svd.service_date = sd.day left join slo on slo.service_date = sd.day
      left join sdl on sdl.service_date = sd.day
  ),
  -- ——— cauzele întârzierilor ———
  dl as (select * from rpt_trip_delay_day where service_date = any(v_days)),
  dlp as (select * from rpt_trip_delay_day where service_date = any(v_pdays)),
  delay as (
    select jsonb_build_object(
      'trips', sum(trips), 'trips_day', round(sum(trips)::numeric / v_nd),
      'dep_avg_s', round(sum(dep_sum)::numeric / nullif(sum(trips), 0)), 'arr_avg_s', round(sum(arr_sum)::numeric / nullif(sum(trips), 0)),
      'dep_late', sum(dep_late), 'dep_early', sum(dep_early), 'arr_late', sum(arr_late),
      'late_from_start', sum(late_from_start), 'late_en_route', sum(late_en_route), 'fixable_start', sum(fixable_start)) as j from dl
  ),
  delay_prev as (
    select case when count(*) > 0 then jsonb_build_object(
      'trips', sum(trips), 'arr_avg_s', round(sum(arr_sum)::numeric / nullif(sum(trips), 0)),
      'arr_late', sum(arr_late), 'late_from_start', sum(late_from_start), 'fixable_start', sum(fixable_start)) end as j from dlp
  ),
  delay_bands as (
    select jsonb_agg(jsonb_build_object('band', band, 'label', rpt_band_label(band), 'trips', t, 'arr_late', al, 'late_from_start', fs,
                                        'fixable_start', fx, 'dep_late', dlt,
                                        'dep_avg_s', round(ds::numeric / nullif(t, 0)), 'arr_avg_s', round(asum::numeric / nullif(t, 0))) order by band) as j
      from (select band, sum(trips) t, sum(arr_late) al, sum(late_from_start) fs, sum(fixable_start) fx, sum(dep_late) dlt,
                   sum(dep_sum) ds, sum(arr_sum) asum from dl group by band) b
  ),
  delay_lines as (
    select jsonb_agg(jsonb_build_object('route_id', x.route_id, 'name', gr.short_name, 'trips', x.t, 'arr_late', x.al,
                                        'late_from_start', x.fs, 'late_en_route', x.er, 'dep_early', x.de, 'dep_late', x.dlate, 'fixable_start', x.fx,
                                        'dep_avg_s', round(x.ds::numeric / nullif(x.t, 0)), 'arr_avg_s', round(x.asum::numeric / nullif(x.t, 0)))) as j
      from (select route_id, sum(trips) t, sum(arr_late) al, sum(late_from_start) fs, sum(late_en_route) er, sum(dep_early) de,
                   sum(dep_late) dlate, sum(fixable_start) fx, sum(dep_sum) ds, sum(arr_sum) asum
              from dl group by route_id having sum(trips) >= 20) x
      left join gtfs_routes gr on gr.route_id = x.route_id
  ),
  -- ——— curse din orar, după ce s-a văzut prin GPS ———
  tstat as (
    select jsonb_build_object(
      'sched_day', round(count(*)::numeric / v_nd), 'realized_day', round((count(*) filter (where status = 'realizata'))::numeric / v_nd),
      'partial_day', round((count(*) filter (where status = 'partiala'))::numeric / v_nd),
      'unobserved_day', round((count(*) filter (where status = 'neobservata'))::numeric / v_nd),
      'km_sched_day', round(sum(km_sched) / v_nd), 'km_realized_day', round(sum(km_realized) / v_nd),
      'km_partial_day', round(coalesce(sum(km_sched) filter (where status = 'partiala'), 0) / v_nd),
      'km_unobserved_day', round(coalesce(sum(km_sched) filter (where status = 'neobservata'), 0) / v_nd)) as j
      from rpt_trip_day where service_date = any(v_days)
  ),
  -- ——— schimbări pe linii față de perioada de dinainte ———
  cpn as (select r.route_id, sum(h.on_time) as ok, sum(h.total) as tot
            from rpt_route_hour_day r cross join lateral rpt_hist_split(r.hist, v_e, v_l) h where r.service_date = any(v_days) group by 1),
  cpp as (select r.route_id, sum(h.on_time) as ok, sum(h.total) as tot
            from rpt_route_hour_day r cross join lateral rpt_hist_split(r.hist, v_e, v_l) h where r.service_date = any(v_pdays) group by 1),
  csn as (select route_id, sum(dist_m)::numeric / nullif(sum(act_s), 0) * 3.6 as kmh, sum(trips) as n from rpt_speed_rh_day where service_date = any(v_days) group by 1),
  csp as (select route_id, sum(dist_m)::numeric / nullif(sum(act_s), 0) * 3.6 as kmh, sum(trips) as n from rpt_speed_rh_day where service_date = any(v_pdays) group by 1),
  changes as (
    select jsonb_agg(jsonb_build_object('route_id', gr.route_id, 'name', gr.short_name,
             'on_time', round(100.0 * cpn.ok / nullif(cpn.tot, 0), 1), 'on_time_prev', round(100.0 * cpp.ok / nullif(cpp.tot, 0), 1),
             'passages_day', round(cpn.tot::numeric / v_nd), 'kmh', round(csn.kmh, 1), 'kmh_prev', round(csp.kmh, 1))) as j
      from cpn join cpp using (route_id) join gtfs_routes gr on gr.route_id = cpn.route_id
      left join csn on csn.route_id = cpn.route_id left join csp on csp.route_id = cpn.route_id
     where cpn.tot >= 100 * v_nd and cpp.tot >= 100 * v_pnd
  ),
  -- ——— coridoare urmărite ———
  cs as (select c.id, s.direction, s.seq, s.from_stop, s.to_stop from rpt_corridor c join rpt_corridor_segment s on s.corridor_id = c.id),
  cnseg as (select cs.id, cs.direction, count(*) as nseg, sum(srf.tref) as tfree, bool_and(srf.tref is not null) as ref_ok,
                   (array_agg(cs.from_stop order by cs.seq))[1] as first_stop, (array_agg(cs.to_stop order by cs.seq desc))[1] as last_stop
              from cs left join srf on srf.from_stop = cs.from_stop and srf.to_stop = cs.to_stop group by 1, 2),
  csg as (select cs.id, cs.direction, cs.seq, d.band, sum(d.n) as n, sum(d.act_s)::numeric as act
            from cs join rpt_segment_day d on d.from_stop = cs.from_stop and d.to_stop = cs.to_stop
           where d.service_date = any(v_days) group by 1, 2, 3, 4),
  cband as (select id, direction, band, sum(act / n) as t_s, count(*) as segs from csg group by 1, 2, 3),
  clost as (select cs.id, cs.direction, sum(greatest(0, d.act_s - d.n * srf.tref)) / 3600 / v_nd as lost_h_day
              from cs join rpt_segment_day d on d.from_stop = cs.from_stop and d.to_stop = cs.to_stop
              join srf on srf.from_stop = cs.from_stop and srf.to_stop = cs.to_stop
             where d.service_date = any(v_days) and srf.tref is not null group by 1, 2),
  cpass as (select id, direction, avg(npd) as trips_day from (
              select cs.id, cs.direction, cs.seq, sum(d.n)::numeric / v_nd as npd
                from cs join rpt_segment_day d on d.from_stop = cs.from_stop and d.to_stop = cs.to_stop
               where d.service_date = any(v_days) group by 1, 2, 3) z group by 1, 2),
  clines as (select z.id, z.direction, array_agg(z.name order by z.name) as names,
                    array_agg(z.name order by z.name) filter (where z.k = n.nseg) as names_full
               from (select cs.id, cs.direction, coalesce(gr.short_name, u.route_id) as name, count(distinct cs.seq) as k
                       from cs join rpt_segment_day d on d.from_stop = cs.from_stop and d.to_stop = cs.to_stop
                       cross join unnest(d.routes) as u(route_id) left join gtfs_routes gr on gr.route_id = u.route_id
                      where d.service_date = any(v_days) group by 1, 2, 3) z
               join cnseg n on n.id = z.id and n.direction = z.direction
              group by 1, 2),
  clen as (select cs.id, cs.direction, sum(g.dist) as len_m
             from cs join (select from_stop, to_stop, avg(dist_m) as dist from rpt_segment_day
                            where service_date between v_s0 and p_to group by 1, 2) g
               on g.from_stop = cs.from_stop and g.to_stop = cs.to_stop
            group by 1, 2),
  cday as (select cs.id, cs.direction, d.service_date, d.band, sum(d.act_s::numeric / d.n) as t_s, count(*) as segs
             from cs join rpt_segment_day d on d.from_stop = cs.from_stop and d.to_stop = cs.to_stop
            where d.service_date between v_s0 and p_to and d.band in ('07-09', '14-18')
              and not exists (select 1 from rpt_day_quality q where q.service_date = d.service_date and q.excluded)
            group by 1, 2, 3, 4),
  cdir as (
    select n.id, jsonb_agg(jsonb_build_object(
             'direction', n.direction, 'from_name', fs.name, 'to_name', ts.name, 'segments', n.nseg,
             'free_s', case when n.ref_ok then round(n.tfree) end,
             'bands', (select jsonb_agg(jsonb_build_object('band', b.band, 'label', rpt_band_label(b.band), 't_s', round(b.t_s)) order by b.band)
                         from cband b where b.id = n.id and b.direction = n.direction and b.segs = n.nseg),
             'lost_h_day', round((select l.lost_h_day from clost l where l.id = n.id and l.direction = n.direction), 2),
             'trips_day', round((select p.trips_day from cpass p where p.id = n.id and p.direction = n.direction)),
             'lines', (select to_jsonb(l.names) from clines l where l.id = n.id and l.direction = n.direction),
             'lines_full', (select to_jsonb(l.names_full) from clines l where l.id = n.id and l.direction = n.direction),
             'length_m', (select round(c.len_m) from clen c where c.id = n.id and c.direction = n.direction),
             'daily', (select jsonb_agg(jsonb_build_object('day', x.service_date, 'band', x.band, 't_s', round(x.t_s)) order by x.service_date, x.band)
                         from cday x where x.id = n.id and x.direction = n.direction and x.segs = n.nseg)) order by n.direction) as j
      from cnseg n left join gtfs_stops fs on fs.stop_id = n.first_stop left join gtfs_stops ts on ts.stop_id = n.last_stop
     group by n.id
  ),
  corridors as (
    select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'description', c.description, 'project', c.project,
             'source_url', c.source_url, 'works_start', c.works_start, 'works_end', c.works_end, 'directions', cdir.j) order by c.sort) as j
      from rpt_corridor c left join cdir on cdir.id = c.id
  ),
  -- ——— sursa GPS, joburile de noapte, colectorul ———
  feed as (select jsonb_agg(to_jsonb(f) - 'computed_at' order by f.service_date) as j
             from rpt_feed_day f where f.service_date between p_to - 13 and p_to),
  jobs as (
    select jsonb_agg(jsonb_build_object('job', jobname, 'status', status, 'end', end_time) order by jobname) as j from (
      select distinct on (jb.jobname) jb.jobname, d.status, d.end_time
        from cron.job_run_details d join cron.job jb on jb.jobid = d.jobid
       where jb.jobname in ('rpt-rollup', 'rpt-ops-rollup', 'rpt-opportunities', 'tgm-quality', 'tgm-import-gtfs', 'tgm-cleanup')
       order by jb.jobname, d.start_time desc) x
  ),
  coll as (
    select jsonb_build_object('last_run', max(ran_at), 'ok_pct_24h', round(100.0 * avg(ok::int), 1), 'runs_24h', count(*)) as j
      from collector_runs where ran_at > now() - interval '24 hours'
  )
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'days', to_jsonb(v_days), 'prev_from', v_pfrom, 'prev_to', v_pto, 'prev_days', to_jsonb(v_pdays),
    'days_excluded', coalesce((select to_jsonb(array_agg(service_date order by service_date)) from rpt_day_quality
                               where excluded and service_date between p_from and p_to), '[]'::jsonb),
    'kpis', case when cardinality(v_days) > 0 then rpt_kpis(p_from, p_to)->'indicators' end,
    'kpis_prev', case when cardinality(v_pdays) > 0 then rpt_kpis(v_pfrom, v_pto)->'indicators' end,
    'ops', case when cardinality(v_days) > 0 then ops_summary(v_days, p_to) end,
    'ops_prev', case when cardinality(v_pdays) > 0 then ops_summary(v_pdays, p_to) end,
    'series', (select j from series),
    'delay', (select j from delay), 'delay_prev', (select j from delay_prev), 'trips', (select j from tstat),
    'delay_bands', coalesce((select j from delay_bands), '[]'::jsonb),
    'delay_lines', coalesce((select j from delay_lines), '[]'::jsonb),
    'changes', coalesce((select j from changes), '[]'::jsonb),
    'corridors', coalesce((select j from corridors), '[]'::jsonb),
    'feed', coalesce((select j from feed), '[]'::jsonb),
    'jobs', coalesce((select j from jobs), '[]'::jsonb),
    'collector', (select j from coll),
    'costs', jsonb_build_object(
       'km_lei', nullif((select value from rpt_settings where key = 'cost_km_lei'), 0),
       'km_ref', (select contract_ref from rpt_settings where key = 'cost_km_lei'),
       'bus_hour_lei', nullif((select value from rpt_settings where key = 'cost_bus_hour_lei'), 0)),
    'late_s', v_l, 'early_s', v_e,
    'term_late_s', coalesce((select value from rpt_settings where key = 'term_late_s'), 180),
    'term_early_s', coalesce((select value from rpt_settings where key = 'term_early_s'), 60)
  ) into r;
  return r;
end $$;

grant execute on function public.panel_overview(date, date) to anon, authenticated;
