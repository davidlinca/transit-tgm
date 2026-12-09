-- Transit TGM – modulul de raportare, partea 2: agregarea zilnică (rollup) a unei zile de serviciu.
--
-- Ce produce, pentru ziua p_day:
--   rpt_trip_day        – fiecare cursă programată (+ cele observate dar neprogramate): stare, acoperire, km, plecarea de la capăt
--   rpt_route_hour_day  – linie × sens × oră: histograma întârzierilor + regularitatea intervalelor
--   rpt_stop_day        – linie × sens × stație: histograma întârzierilor
--   rpt_day_quality     – calitatea datelor în ziua respectivă
--
-- Reguli de business:
--   * O zi marcată finală nu se recalculează (cifrele dintr-un raport deja trimis nu se schimbă) – doar cu p_force.
--   * Stările cursei: realizata (≥ trip_complete_ratio din stații observate) · partiala · neobservata · extra (observată, dar
--     nu era programată în ziua respectivă). „suspect” = neobservată între două curse realizate ale aceleiași linii și
--     aceluiași sens: de verificat cu operatorul, NU raportată ca anulată.
--   * Ora unei treceri = ora reală (Europe/Bucharest), la fel ca pagina Punctualitate.
--   * Regularitatea se măsoară doar între două curse consecutive din orar, ambele observate în aceeași stație.

create or replace function public.rpt_rollup_day(p_day date, p_final boolean default false, p_force boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_gap    int     := rpt_setting('max_gap_s');
  v_inf    boolean := rpt_setting('include_inferred') = 1;
  v_ratio  numeric := rpt_setting('trip_complete_ratio');
  v_hwmax  int     := rpt_setting('headway_max_s');
  v_lo     numeric := rpt_setting('regular_low');
  v_hi     numeric := rpt_setting('regular_high');
  v_dt     text    := rpt_day_type(p_day);
  v_base   timestamptz := p_day::timestamp at time zone 'Europe/Bucharest';
  v_trips  int; v_rh int; v_st int;
  v_q      jsonb;
begin
  if not p_force and exists (select 1 from rpt_day_quality where service_date = p_day and is_final) then
    return jsonb_build_object('day', p_day, 'skipped', 'zi finală – folosește p_force pentru recalculare');
  end if;

  delete from rpt_trip_day       where service_date = p_day;
  delete from rpt_route_hour_day where service_date = p_day;
  delete from rpt_stop_day       where service_date = p_day;

  drop table if exists _sp; drop table if exists _sched;

  -- trecerile zilei, cu indicatorul de eligibilitate pentru punctualitate
  create temp table _sp on commit drop as
  select sp.*, (sp.gps_gap_s <= v_gap) as e,
         extract(hour from sp.actual_at at time zone 'Europe/Bucharest')::smallint as h,
         coalesce(sp.direction_id, -1)::smallint as dir
    from stop_passages sp
   where sp.service_date = p_day and (v_inf or sp.match = 'gtfs');
  create index on _sp (trip_id, stop_sequence);
  analyze _sp;

  -- cursele programate
  create temp table _sched on commit drop as
  select t.trip_id, t.route_id, coalesce(t.direction_id, -1)::smallint as dir, t.shape_id, t.start_sec,
         st.n as stops_total, st.first_seq, s.length_m
    from gtfs_trips t
    join lateral (select count(*)::int as n, min(stop_sequence) as first_seq
                    from gtfs_stop_times x where x.trip_id = t.trip_id) st on true
    left join gtfs_shapes s on s.shape_id = t.shape_id
   where t.service_id in (select rpt_service_ids(p_day));
  create index on _sched (trip_id);
  analyze _sched;

  -- 1. curse
  insert into rpt_trip_day (service_date, trip_id, route_id, direction_id, shape_id, sched_start, day_type,
                            stops_total, stops_observed, stops_eligible, coverage, status, vehicles, match,
                            km_sched, km_observed, km_realized, first_dep_delay_s, is_final, computed_at)
  with obs as (
    select sp.trip_id, count(*)::int as n, count(*) filter (where sp.e)::int as n_e,
           count(distinct sp.vehicle_id)::int as veh,
           case when bool_and(sp.match = 'gtfs') then 'gtfs' when bool_and(sp.match = 'inferat') then 'inferat' else 'mixt' end as m,
           min(st.along_m) as a0, max(st.along_m) as a1,
           min(sp.route_id) as route_id, min(sp.dir) as dir
      from _sp sp
      left join gtfs_stop_times st on st.trip_id = sp.trip_id and st.stop_sequence = sp.stop_sequence
     group by sp.trip_id
  )
  select p_day, coalesce(s.trip_id, o.trip_id), coalesce(s.route_id, o.route_id), coalesce(s.dir, o.dir),
         coalesce(s.shape_id, t.shape_id),
         case when s.trip_id is not null then v_base + make_interval(secs => s.start_sec) end,
         v_dt, s.stops_total, coalesce(o.n, 0), coalesce(o.n_e, 0),
         case when s.stops_total > 0 then round(least(coalesce(o.n, 0)::numeric / s.stops_total, 1), 3) end,
         case when s.trip_id is null then 'extra'
              when coalesce(o.n, 0) = 0 then 'neobservata'
              when o.n::numeric / s.stops_total >= v_ratio then 'realizata'
              else 'partiala' end,
         coalesce(o.veh, 0), o.m,
         round((s.length_m / 1000.0)::numeric, 3),
         round((greatest(coalesce(o.a1 - o.a0, 0), 0) / 1000.0)::numeric, 3),
         case when s.trip_id is not null and coalesce(o.n, 0)::numeric / s.stops_total >= v_ratio
              then round((s.length_m / 1000.0)::numeric, 3) else 0 end,
         (select x.delay_s from _sp x where x.trip_id = s.trip_id and x.stop_sequence = s.first_seq and x.e),
         p_final, now()
    from _sched s
    full join obs o on o.trip_id = s.trip_id
    left join gtfs_trips t on t.trip_id = o.trip_id;
  get diagnostics v_trips = row_count;

  -- curse „suspecte”: neobservate între două curse realizate (aceeași linie și același sens)
  update rpt_trip_day t set suspect = true
    from (select trip_id, status,
                 lag(status)  over w as prev_s,
                 lead(status) over w as next_s
            from rpt_trip_day
           where service_date = p_day and status <> 'extra'
          window w as (partition by route_id, direction_id order by sched_start)) x
   where t.service_date = p_day and t.trip_id = x.trip_id
     and x.status = 'neobservata' and x.prev_s = 'realizata' and x.next_s = 'realizata';

  -- 2. linie × sens × oră: histogramă + regularitate
  insert into rpt_route_hour_day (service_date, route_id, direction_id, hour, day_type, n_passages, n_eligible, n_inferred, hist,
                                  hw_pairs, hw_regular, hw_sum_act, hw_sum_act2, hw_sum_sch, hw_sum_sch2, is_final)
  with cnt as (
    select route_id, dir, h, count(*)::int as n, count(*) filter (where e)::int as ne,
           count(*) filter (where match = 'inferat')::int as ninf
      from _sp group by 1, 2, 3
  ),
  g as (
    select route_id, dir, h, rpt_bin(delay_s) as b, count(*)::int as c
      from _sp where e group by 1, 2, 3, 4
  ),
  hist as (
    select k.route_id, k.dir, k.h, array_agg(coalesce(g.c, 0)::smallint order by i) as hist
      from cnt k cross join generate_series(1, 83) i
      left join g on g.route_id = k.route_id and g.dir = k.dir and g.h = k.h and g.b = i
     group by 1, 2, 3
  ),
  ss as (   -- ordinea din orar în fiecare stație, pe linie și sens
    select st.trip_id, st.stop_sequence, s.route_id, s.dir,
           st.stop_id, coalesce(st.departure_sec, st.arrival_sec) as sec
      from gtfs_stop_times st join _sched s on s.trip_id = st.trip_id
  ),
  sp_pairs as (
    select trip_id, stop_sequence, route_id, dir, sec,
           lag(trip_id)       over w as ptrip,
           lag(stop_sequence) over w as pseq,
           sec - lag(sec)     over w as shw
      from ss
    window w as (partition by route_id, dir, stop_id order by sec)
  ),
  pairs as (
    select p.route_id, p.dir, a.h, p.shw,
           greatest(round(extract(epoch from a.actual_at - b.actual_at)), 0)::bigint as ahw
      from sp_pairs p
      join _sp a on a.trip_id = p.trip_id and a.stop_sequence = p.stop_sequence and a.e
      join _sp b on b.trip_id = p.ptrip   and b.stop_sequence = p.pseq          and b.e
     where p.shw > 0 and p.shw <= v_hwmax
  ),
  hw as (
    select route_id, dir, h, count(*)::int as n,
           count(*) filter (where ahw between v_lo * shw and v_hi * shw)::int as reg,
           sum(ahw) as sa, sum(ahw * ahw) as sa2, sum(shw)::bigint as ss_, sum(shw::bigint * shw) as ss2
      from pairs group by 1, 2, 3
  )
  select p_day, c.route_id, c.dir, c.h, v_dt, c.n, c.ne, c.ninf, hs.hist,
         coalesce(hw.n, 0), coalesce(hw.reg, 0), coalesce(hw.sa, 0), coalesce(hw.sa2, 0), coalesce(hw.ss_, 0), coalesce(hw.ss2, 0),
         p_final
    from cnt c
    join hist hs using (route_id, dir, h)
    left join hw using (route_id, dir, h);
  get diagnostics v_rh = row_count;

  -- 3. linie × sens × stație
  insert into rpt_stop_day (service_date, route_id, direction_id, stop_id, day_type, n_eligible, hist, is_final)
  with g as (
    select route_id, dir, stop_id, rpt_bin(delay_s) as b, count(*)::int as c from _sp where e group by 1, 2, 3, 4
  ),
  k as (select route_id, dir, stop_id, sum(c)::int as n from g group by 1, 2, 3)
  select p_day, k.route_id, k.dir, k.stop_id, v_dt, k.n,
         array_agg(coalesce(g.c, 0)::smallint order by i), p_final
    from k cross join generate_series(1, 83) i
    left join g on g.route_id = k.route_id and g.dir = k.dir and g.stop_id = k.stop_id and g.b = i
   group by k.route_id, k.dir, k.stop_id, k.n;
  get diagnostics v_st = row_count;

  -- 4. calitatea datelor
  with win as (   -- fereastra de serviciu a zilei (prima plecare → ultima sosire din orar)
    select v_base + make_interval(secs => min(t.start_sec)) as t0,
           v_base + make_interval(secs => max(t.end_sec))   as t1
      from gtfs_trips t where t.service_id in (select rpt_service_ids(p_day))
  ),
  coll as (       -- minutele din fereastră cu cel puțin o colectare reușită
    select count(distinct date_trunc('minute', r.ran_at))::numeric as ok_min,
           (select greatest(extract(epoch from t1 - t0) / 60, 1) from win) as win_min,
           count(*) as runs
      from collector_runs r, win
     where r.ok and r.ran_at between win.t0 and win.t1
  ),
  feed as (       -- timpul în care sursa n-a trimis nicio poziție nouă, deși colectorul a mers (sursa „îngheață”),
                  -- ponderat cu intervalul până la colectarea următoare (max. 60 s)
    select round(coalesce(sum(least(extract(epoch from nxt - ran_at), 60)) filter (where inserted = 0), 0) / 60.0)::int as stale_min,
           count(*)::int as min_total
      from (select r.ran_at, coalesce(r.inserted, 0) as inserted, lead(r.ran_at) over (order by r.ran_at) as nxt
              from collector_runs r, win
             where r.ok and r.ran_at between win.t0 and win.t1) x
  ),
  tr as (
    select count(*) filter (where status <> 'extra') as sched,
           count(*) filter (where status in ('realizata', 'partiala')) as observed,
           count(*) filter (where status = 'realizata') as realized,
           count(*) filter (where status = 'extra') as extra,
           count(*) filter (where suspect) as suspect,
           count(*) filter (where vehicles > 1) as multi_vehicle
      from rpt_trip_day where service_date = p_day
  ),
  ps as (
    select count(*) as n, count(*) filter (where e) as ne, count(*) filter (where match = 'inferat') as ninf from _sp
  )
  select jsonb_build_object(
           'trips_scheduled', tr.sched, 'trips_observed', tr.observed, 'trips_realized', tr.realized,
           'trips_extra', tr.extra, 'trips_suspect', tr.suspect, 'trips_multi_vehicle', tr.multi_vehicle,
           'passages', ps.n, 'passages_eligible', ps.ne, 'passages_inferred', ps.ninf,
           'gps_coverage_pct', case when tr.sched > 0 then round(100.0 * tr.observed / tr.sched, 1) end,
           'eligible_pct',     case when ps.n > 0 then round(100.0 * ps.ne / ps.n, 1) end,
           'inferred_pct',     case when ps.n > 0 then round(100.0 * ps.ninf / ps.n, 1) end,
           'multi_vehicle_pct', case when tr.observed > 0 then round(100.0 * tr.multi_vehicle / tr.observed, 1) end,
           'collector_uptime_pct', case when coll.runs > 0 then round(least(100.0 * coll.ok_min / coll.win_min, 100), 1) end,
           'feed_stale_min', case when feed.min_total > 0 then feed.stale_min end,
           'service_window', (select jsonb_build_object('from', t0, 'to', t1) from win),
           'settings', jsonb_build_object('max_gap_s', v_gap, 'include_inferred', v_inf, 'trip_complete_ratio', v_ratio)
         )
    into v_q
    from tr, ps, coll, feed;

  insert into rpt_day_quality (service_date, day_type, metrics, is_final, computed_at)
  values (p_day, v_dt, v_q, p_final, now())
  on conflict (service_date) do update set day_type = excluded.day_type, metrics = excluded.metrics,
                                           is_final = excluded.is_final, computed_at = excluded.computed_at;

  return jsonb_build_object('day', p_day, 'final', p_final, 'trips', v_trips, 'route_hours', v_rh, 'stops', v_st, 'quality', v_q);
end $$;

revoke all on function public.rpt_rollup_day(date, boolean, boolean) from public, anon, authenticated;

-- Păstrarea datelor: trecerile brute 90 de zile, dar numai pentru zilele care au deja agregarea finală.
create or replace function public.rpt_retention() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_keep int := rpt_setting('passages_keep_days'); n int;
begin
  delete from stop_passages sp
   where sp.service_date < (now() at time zone 'Europe/Bucharest')::date - v_keep
     and exists (select 1 from rpt_day_quality q where q.service_date = sp.service_date and q.is_final);
  get diagnostics n = row_count;
  return jsonb_build_object('deleted_passages', n, 'keep_days', v_keep);
end $$;
revoke all on function public.rpt_retention() from public, anon, authenticated;
