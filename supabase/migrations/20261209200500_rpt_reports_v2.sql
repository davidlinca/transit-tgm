-- Transit TGM – modulul de raportare, partea 6: rapoartele rescrise pe sursele sigure (rpt_*_src + unnest).
-- Înlocuiește rpt_kpis, rpt_report și rpt_weekly_digest din partea 3. Logica de business e aceeași.

-- agregarea zilei reconstruiește și luna ei
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_rollup_day(date,boolean,boolean)'::regprocedure);
  if strpos(d, 'perform rpt_rollup_month(p_day);') = 0 then
    d := replace(d, '  return jsonb_build_object(''day'', p_day, ''final'', p_final,',
                    '  perform rpt_rollup_month(p_day);' || chr(10) || '  return jsonb_build_object(''day'', p_day, ''final'', p_final,');
    execute d;
  end if;
end $do$;

create or replace function public.rpt_kpis(p_from date, p_to date, p_route text default null,
  p_direction int default null, p_day_type text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  e int := rpt_setting('early_s'); l int := rpt_setting('late_s');
  te int := rpt_setting('term_early_s'); tl int := rpt_setting('term_late_s');
  h int[]; ne numeric; np numeric; ninf numeric; hp numeric; hr numeric; sa numeric; sa2 numeric; ss numeric; ss2 numeric;
  sp record; t record; dsp record; c jsonb; days_data int;
begin
  with src as materialized (
    select * from rpt_rh_src(p_from, p_to) r
     where (p_route is null or r.route_id = p_route) and (p_direction is null or r.direction_id = p_direction)
       and (p_day_type is null or r.day_type = p_day_type)
  ),
  tot as (
    select sum(n_eligible) ne, sum(n_passages) np, sum(n_inferred) ninf, sum(hw_pairs) hp, sum(hw_regular) hr,
           sum(hw_sum_act) sa, sum(hw_sum_act2) sa2, sum(hw_sum_sch) ss, sum(hw_sum_sch2) ss2
      from src
  ),
  hh as (
    select array_agg(s order by i) h
      from (select u.i, sum(u.v)::int s from src, unnest(src.hist) with ordinality u(v, i) group by u.i) z
  )
  select hh.h, tot.ne, tot.np, tot.ninf, tot.hp, tot.hr, tot.sa, tot.sa2, tot.ss, tot.ss2
    into h, ne, np, ninf, hp, hr, sa, sa2, ss, ss2
    from tot, hh;
  select * into sp from rpt_hist_split(h, e, l);

  with src as materialized (
    select * from rpt_trip_src(p_from, p_to) x
     where (p_route is null or x.route_id = p_route) and (p_direction is null or x.direction_id = p_direction)
       and (p_day_type is null or x.day_type = p_day_type)
  ),
  tot as (
    select coalesce(sum(sched), 0) sched, coalesce(sum(realized), 0) realized, coalesce(sum(partial), 0) partial,
           coalesce(sum(unobserved), 0) unobserved, coalesce(sum(suspect), 0) suspect, coalesce(sum(observed), 0) observed,
           coalesce(sum(extra), 0) extra, coalesce(sum(multi), 0) multi,
           coalesce(sum(km_sched), 0) km_sched, coalesce(sum(km_real), 0) km_real, coalesce(sum(km_obs), 0) km_obs
      from src
  ),
  dh as (
    select array_agg(s order by i) h
      from (select u.i, sum(u.v)::int s from src, unnest(src.dep_hist) with ordinality u(v, i) group by u.i) z
  )
  select tot.*, dh.h as dep_h into t from tot, dh;
  select * into dsp from rpt_hist_split(t.dep_h, te, tl);

  c := rpt_complaints_kpi(p_from, p_to, p_route);
  select count(*) into days_data from rpt_day_quality q
   where q.service_date between p_from and p_to and (p_day_type is null or q.day_type = p_day_type);

  return jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'days', p_to - p_from + 1, 'days_with_data', days_data),
    'indicators', jsonb_build_object(
      'punctualitate', jsonb_build_object(
          'value', round(100.0 * sp.on_time / nullif(sp.total, 0), 1), 'numerator', sp.on_time, 'denominator', sp.total,
          'coverage', round(100.0 * t.observed / nullif(t.sched, 0), 1),
          'extra', jsonb_build_object('pct_devreme', round(100.0 * sp.early / nullif(sp.total, 0), 1),
                                      'pct_tarziu',  round(100.0 * sp.late  / nullif(sp.total, 0), 1),
                                      'treceri_toate', np)),
      'intarziere_mediana', jsonb_build_object('value', rpt_hist_pct(h, 0.5), 'denominator', sp.total),
      'intarziere_p90',     jsonb_build_object('value', rpt_hist_pct(h, 0.9), 'denominator', sp.total),
      'curse_realizate', jsonb_build_object(
          'value', round(100.0 * t.realized / nullif(t.sched, 0), 1), 'numerator', t.realized, 'denominator', t.sched,
          'extra', jsonb_build_object('partiale', t.partial, 'neobservate', t.unobserved,
                                      'neobservate_de_verificat', t.suspect, 'neprogramate_observate', t.extra)),
      'km_realizati', jsonb_build_object(
          'value', round(100.0 * t.km_real / nullif(t.km_sched, 0), 1), 'numerator', round(t.km_real, 1), 'denominator', round(t.km_sched, 1),
          'extra', jsonb_build_object('km_observati', round(t.km_obs, 1))),
      'plecari_capat', jsonb_build_object(
          'value', round(100.0 * dsp.on_time / nullif(dsp.total, 0), 1), 'numerator', dsp.on_time, 'denominator', dsp.total,
          'coverage', round(100.0 * dsp.total / nullif(t.sched, 0), 1),
          'extra', jsonb_build_object('pct_plecari_devreme', round(100.0 * dsp.early / nullif(dsp.total, 0), 1))),
      'regularitate', jsonb_build_object(
          'value', round(100.0 * hr / nullif(hp, 0), 1), 'numerator', hr, 'denominator', hp,
          'extra', jsonb_build_object(
             'ewt_s', case when sa > 0 and ss > 0 then round(sa2 / (2 * sa) - ss2 / (2 * ss)) end,
             'interval_mediu_programat_s', round(ss / nullif(hp, 0)))),
      'acoperire_gps', jsonb_build_object(
          'value', round(100.0 * t.observed / nullif(t.sched, 0), 1), 'numerator', t.observed, 'denominator', t.sched),
      'reclamatii_termen', jsonb_build_object(
          'value', round(100.0 * (c->>'answered_on_time')::int
                         / nullif((c->>'answered_on_time')::int + (c->>'answered_late')::int + (c->>'open_overdue')::int, 0), 1),
          'numerator', (c->>'answered_on_time')::int,
          'denominator', (c->>'answered_on_time')::int + (c->>'answered_late')::int + (c->>'open_overdue')::int,
          'extra', c)
    ),
    'quality', jsonb_build_object(
      'passages', np, 'passages_eligible', ne,
      'eligible_pct', round(100.0 * ne / nullif(np, 0), 1),
      'inferred_pct', round(100.0 * ninf / nullif(np, 0), 1),
      'multi_vehicle_pct', round(100.0 * t.multi / nullif(t.observed, 0), 1))
  );
end $$;

create or replace function public.rpt_report(p_from date, p_to date, p_route text default null,
  p_direction int default null, p_day_type text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  t0 timestamptz := clock_timestamp();
  e int := rpt_setting('early_s'); l int := rpt_setting('late_s');
  minr int := rpt_setting('min_passages_rank'); mins int := rpt_setting('min_passages_stop');
  today date := (now() at time zone 'Europe/Bucharest')::date;
  pv record; cur jsonb; prev jsonb; kpis jsonb; by_route jsonb; by_hour jsonb; by_month jsonb;
  top_stops jsonb; dq jsonb; warnings jsonb := '[]'::jsonb; method jsonb; provisional boolean;
  expected int; q record;
begin
  if p_to < p_from then raise exception 'Interval invalid: % > %', p_from, p_to; end if;
  if p_to - p_from > 400 then raise exception 'Intervalul maxim este de 400 de zile'; end if;
  select * into pv from rpt_prev_period(p_from, p_to);
  cur  := rpt_kpis(p_from, p_to, p_route, p_direction, p_day_type);
  prev := rpt_kpis(pv.prev_from, pv.prev_to, p_route, p_direction, p_day_type);

  select jsonb_agg(jsonb_build_object(
           'code', i.code, 'name', i.name, 'formula', i.formula, 'source', i.source, 'unit', i.unit,
           'higher_is_better', i.higher_is_better, 'contract_ref', i.contract_ref, 'target', i.target, 'note', i.note,
           'value', x.v, 'previous', x.pv,
           'delta', round(x.v - x.pv, 1),
           'delta_unit', case i.unit when '%' then 'pp' else i.unit end,
           'trend', case when x.v is null or x.pv is null then null
                         when abs(x.v - x.pv) < 0.05 then 'egal'
                         when (x.v > x.pv) = i.higher_is_better then 'mai_bine' else 'mai_rau' end,
           'meets_target', case when i.target is null or x.v is null then null
                                when i.higher_is_better then x.v >= i.target else x.v <= i.target end,
           'numerator',   cur->'indicators'->i.code->'numerator',
           'denominator', cur->'indicators'->i.code->'denominator',
           'coverage',    cur->'indicators'->i.code->'coverage',
           'extra',       cur->'indicators'->i.code->'extra')
         order by i.sort)
    into kpis
    from rpt_indicators i
    cross join lateral (select (cur->'indicators'->i.code->>'value')::numeric as v,
                               (prev->'indicators'->i.code->>'value')::numeric as pv) x
   where i.active;

  -- pe linii și pe ore (o singură citire a sursei)
  with src as materialized (
    select * from rpt_rh_src(p_from, p_to) r
     where (p_route is null or r.route_id = p_route) and (p_direction is null or r.direction_id = p_direction)
       and (p_day_type is null or r.day_type = p_day_type)
  ),
  rh as (
    select a.route_id, a.ne, a.hp, a.hr, hh.h
      from (select route_id, sum(n_eligible) ne, sum(hw_pairs) hp, sum(hw_regular) hr from src group by 1) a
      join (select route_id, array_agg(sv order by i) h
              from (select route_id, u.i, sum(u.v)::int sv from src, unnest(src.hist) with ordinality u(v, i) group by 1, 2) z
             group by 1) hh using (route_id)
  ),
  tr as (
    select route_id, sum(sched) sched, sum(realized) realized, sum(observed) observed, sum(km_real) km_real, sum(km_sched) km_sched
      from rpt_trip_src(p_from, p_to) x
     where (p_route is null or x.route_id = p_route) and (p_direction is null or x.direction_id = p_direction)
       and (p_day_type is null or x.day_type = p_day_type)
     group by 1
  ),
  stops_src as materialized (
    select * from rpt_stop_src(p_from, p_to) s
     where (p_route is null or s.route_id = p_route) and (p_direction is null or s.direction_id = p_direction)
       and (p_day_type is null or s.day_type = p_day_type)
  ),
  stops as materialized (
    select a.route_id, a.stop_id, a.n, hh.h
      from (select route_id, stop_id, sum(n_eligible) n from stops_src group by 1, 2 having sum(n_eligible) >= mins) a
      join (select route_id, stop_id, array_agg(sv order by i) h
              from (select route_id, stop_id, u.i, sum(u.v)::int sv
                      from stops_src, unnest(stops_src.hist) with ordinality u(v, i) group by 1, 2, 3) z
             group by 1, 2) hh using (route_id, stop_id)
  ),
  ws as (
    select distinct on (route_id) route_id, stop_id, rpt_hist_pct(h, 0.5) med
      from stops order by route_id, rpt_hist_pct(h, 0.5) desc
  ),
  hours as (
    select a.hour, a.ne, hh.h
      from (select hour, sum(n_eligible) ne from src group by 1) a
      join (select hour, array_agg(sv order by i) h
              from (select hour, u.i, sum(u.v)::int sv from src, unnest(src.hist) with ordinality u(v, i) group by 1, 2) z
             group by 1) hh using (hour)
  )
  select
    (select jsonb_agg(jsonb_build_object(
             'route_id', coalesce(rh.route_id, tr.route_id), 'short_name', r.short_name, 'color', r.display_color,
             'passages', coalesce(rh.ne, 0),
             'pct_on_time', round(100.0 * s.on_time / nullif(s.total, 0), 1),
             'pct_early', round(100.0 * s.early / nullif(s.total, 0), 1),
             'pct_late', round(100.0 * s.late / nullif(s.total, 0), 1),
             'median_delay_s', rpt_hist_pct(rh.h, 0.5), 'p90_delay_s', rpt_hist_pct(rh.h, 0.9),
             'trips_scheduled', tr.sched, 'trips_realized', tr.realized,
             'pct_realized', round(100.0 * tr.realized / nullif(tr.sched, 0), 1),
             'gps_coverage_pct', round(100.0 * tr.observed / nullif(tr.sched, 0), 1),
             'km_realized', round(tr.km_real, 1), 'km_scheduled', round(tr.km_sched, 1),
             'pct_regular', round(100.0 * rh.hr / nullif(rh.hp, 0), 1),
             'worst_stop', st.name, 'worst_stop_median_s', ws.med,
             'rankable', coalesce(rh.ne, 0) >= minr)
           order by r.sort_order nulls last, coalesce(rh.route_id, tr.route_id))
       from rh
       full join tr using (route_id)
       left join lateral rpt_hist_split(rh.h, e, l) s on true
       left join routes_styled r on r.route_id = coalesce(rh.route_id, tr.route_id)
       left join ws on ws.route_id = coalesce(rh.route_id, tr.route_id)
       left join gtfs_stops st on st.stop_id = ws.stop_id),
    (select jsonb_agg(jsonb_build_object(
             'hour', hours.hour, 'passages', hours.ne,
             'pct_on_time', round(100.0 * s.on_time / nullif(s.total, 0), 1),
             'pct_early', round(100.0 * s.early / nullif(s.total, 0), 1),
             'pct_late', round(100.0 * s.late / nullif(s.total, 0), 1),
             'median_delay_s', rpt_hist_pct(hours.h, 0.5),
             'rankable', hours.ne >= minr) order by hours.hour)
       from hours cross join lateral rpt_hist_split(hours.h, e, l) s),
    (select jsonb_agg(z order by z.median_delay_s desc)
       from (select stops.stop_id, g.name, stops.route_id, r.short_name, stops.n as passages,
                    rpt_hist_pct(stops.h, 0.5) as median_delay_s
               from stops
               left join gtfs_stops g on g.stop_id = stops.stop_id
               left join routes_styled r on r.route_id = stops.route_id
              order by 6 desc limit 5) z)
    into by_route, by_hour, top_stops;

  if date_trunc('month', p_from) <> date_trunc('month', p_to) then
    select jsonb_agg(jsonb_build_object(
             'month', to_char(m, 'YYYY-MM'),
             'from', greatest(m::date, p_from), 'to', least((m + interval '1 month - 1 day')::date, p_to),
             'indicators', rpt_kpis(greatest(m::date, p_from), least((m + interval '1 month - 1 day')::date, p_to),
                                    p_route, p_direction, p_day_type)->'indicators') order by m)
      into by_month
      from generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month') m;
  end if;

  expected := greatest(least(p_to, today - 1) - p_from + 1, 0);
  select count(*) as days_data,
         count(*) filter (where is_final) as days_final,
         round(100.0 * sum((metrics->>'trips_observed')::int) / nullif(sum((metrics->>'trips_scheduled')::int), 0), 1) as gps_cov,
         round(avg((metrics->>'collector_uptime_pct')::numeric), 1) as uptime,
         sum((metrics->>'feed_stale_min')::int) as stale,
         round(100.0 * sum((metrics->>'trips_multi_vehicle')::int) / nullif(sum((metrics->>'trips_observed')::int), 0), 1) as multi,
         round(100.0 * sum((metrics->>'passages_inferred')::int) / nullif(sum((metrics->>'passages')::int), 0), 1) as inferred,
         round(100.0 * sum((metrics->>'passages_eligible')::int) / nullif(sum((metrics->>'passages')::int), 0), 1) as eligible,
         array_agg(service_date order by service_date) filter (where (metrics->>'gps_coverage_pct')::numeric < 50) as weak_days
    into q
    from rpt_day_quality
   where service_date between p_from and p_to and (p_day_type is null or day_type = p_day_type);

  if q.days_data < expected then
    warnings := warnings || to_jsonb(format('Lipsesc datele pentru %s din %s zile ale perioadei (colectarea a început pe 7 dec 2026 sau a fost întreruptă).',
                                           expected - q.days_data, expected));
  end if;
  if p_to >= today then
    warnings := warnings || to_jsonb('Perioada include ziua curentă sau zile viitoare: o zi intră în raport după agregarea de noapte (03:35). Pentru azi, vezi pagina Punctualitate.'::text);
  end if;
  if q.weak_days is not null then
    warnings := warnings || to_jsonb(format('Zile cu acoperire GPS sub 50%%: %s – cifrele lor sunt puțin reprezentative.', array_to_string(q.weak_days, ', ')));
  end if;
  if q.gps_cov < 95 then
    warnings := warnings || to_jsonb(format('Acoperirea GPS este %s%%: cursele fără GPS sunt raportate ca neobservate, nu ca anulate. „Curse realizate” și „Km realizați” sunt limite inferioare.', q.gps_cov));
  end if;
  if q.inferred > 20 then
    warnings := warnings || to_jsonb(format('%s%% din treceri sunt pe curse atribuite de Transit TGM (feed-ul operatorului nu indică mereu cursa corectă). Metoda e documentată; se recomandă validarea ei cu operatorul.', q.inferred));
  end if;
  if q.multi > 5 then
    warnings := warnings || to_jsonb(format('%s%% din cursele observate au treceri de la mai multe autobuze – posibile erori de atribuire, în curs de corectare.', q.multi));
  end if;
  if q.uptime < 98 then
    warnings := warnings || to_jsonb(format('Colectarea a funcționat în medie %s%% din timpul de serviciu.', q.uptime));
  end if;
  if q.stale > 0 then
    warnings := warnings || to_jsonb(format('Sursa operatorului a trimis poziții neactualizate în %s minute din perioadă.', q.stale));
  end if;
  if exists (select 1 from rpt_indicators where active and contract_ref is null) then
    warnings := warnings || to_jsonb('Setul de indicatori este o propunere; denumirile, formulele și țintele se aliniază la Anexa 10 a contractului de delegare când e disponibilă.'::text);
  end if;

  provisional := q.days_final < expected or p_to >= today;

  dq := jsonb_build_object('days_expected', expected, 'days_with_data', q.days_data, 'days_final', q.days_final,
                           'gps_coverage_pct', q.gps_cov, 'collector_uptime_pct', q.uptime, 'feed_stale_min', q.stale,
                           'multi_vehicle_pct', q.multi, 'inferred_pct', q.inferred, 'eligible_pct', q.eligible,
                           'warnings', warnings);

  select jsonb_build_object(
           'settings', (select jsonb_object_agg(key, value) from rpt_settings),
           'rules', jsonb_build_array(
             'Trecerea prin stație: pozițiile GPS sunt proiectate pe traseul cursei, iar momentul trecerii e interpolat între ultima poziție dinaintea stației și prima de după ea. La prima stație se măsoară plecarea.',
             format('O trecere intră în punctualitate doar dacă cele două poziții GPS sunt la cel mult %s s una de alta.', rpt_setting('max_gap_s')),
             format('La timp = între −%s s și +%s s față de orar (ambele capete incluse). Devreme / târziu = în afara intervalului.', e, l),
             'Ziua de serviciu: fus orar Europe/Bucharest; o cursă aparține zilei de serviciu în care a început. Ora unei treceri = ora reală.',
             format('Cursă realizată = cel puțin %s%% din stațiile ei observate prin GPS. Cursele fără nicio trecere sunt „neobservate”, nu „anulate”.', round(rpt_setting('trip_complete_ratio') * 100)),
             'Curse „de verificat”: neobservate, dar aflate între două curse realizate ale aceleiași linii și aceluiași sens. Se verifică împreună cu operatorul înainte de orice concluzie.',
             'Km realizați = lungimea traseului din GTFS pentru cursele realizate.',
             format('Regularitatea se măsoară între două curse consecutive din orar, ambele observate în aceeași stație, unde intervalul programat e de cel mult %s min.', round(rpt_setting('headway_max_s') / 60)),
             'Mediana și p90 pe perioade agregate se calculează dintr-o histogramă cu pas de 30 s; numerele de treceri (la timp / devreme / târziu) sunt exacte.',
             'Zilele încheiate sunt agregate o singură dată, noaptea, și nu se mai modifică – cifrele unui raport trimis rămân aceleași.'),
           'sources', jsonb_build_array('GTFS static Transport Local (orar, trasee, stații)', 'Poziții GPS publice ale vehiculelor (live.transportlocal.ro), colectate la 10 s'))
    into method;

  return jsonb_build_object(
    'meta', jsonb_build_object(
      'generated_at', now(), 'compute_ms', round(extract(epoch from clock_timestamp() - t0) * 1000),
      'provisional', provisional,
      'period', jsonb_build_object('from', p_from, 'to', p_to, 'days', p_to - p_from + 1),
      'previous_period', jsonb_build_object('from', pv.prev_from, 'to', pv.prev_to, 'kind', pv.kind),
      'filters', jsonb_build_object('route_id', p_route, 'direction_id', p_direction, 'day_type', p_day_type)),
    'kpis', coalesce(kpis, '[]'::jsonb),
    'by_route', coalesce(by_route, '[]'::jsonb),
    'by_hour', coalesce(by_hour, '[]'::jsonb),
    'by_month', by_month,
    'top_routes', coalesce((select jsonb_agg(x order by (x->>'pct_on_time')::numeric) from (
                     select x from jsonb_array_elements(coalesce(by_route, '[]')) x
                      where (x->>'rankable')::boolean and x->>'pct_on_time' is not null
                      order by (x->>'pct_on_time')::numeric limit 5) z), '[]'::jsonb),
    'top_hours', coalesce((select jsonb_agg(x order by (x->>'pct_on_time')::numeric) from (
                     select x from jsonb_array_elements(coalesce(by_hour, '[]')) x
                      where (x->>'rankable')::boolean
                      order by (x->>'pct_on_time')::numeric limit 5) z), '[]'::jsonb),
    'top_stops', coalesce(top_stops, '[]'::jsonb),
    'data_quality', dq,
    'methodology', method);
end $$;

create or replace function public.rpt_weekly_digest(p_week_start date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  ws date := coalesce(p_week_start, (date_trunc('week', now() at time zone 'Europe/Bucharest') - interval '7 days')::date);
  we date; pws date; pwe date;
  e int := rpt_setting('early_s'); l int := rpt_setting('late_s');
  minr int := rpt_setting('min_passages_rank'); dpp numeric := rpt_setting('degrade_pp');
  cur jsonb; prev jsonb; routes jsonb; hours jsonb; head jsonb := '[]'::jsonb;
  v numeric; pv numeric;
begin
  ws := date_trunc('week', ws)::date; we := ws + 6; pws := ws - 7; pwe := ws - 1;
  cur  := rpt_kpis(ws, we);
  prev := rpt_kpis(pws, pwe);

  with s as materialized (
    select 'cur'::text as w, * from rpt_rh_src(ws, we)
    union all
    select 'prev'::text, * from rpt_rh_src(pws, pwe)
  ),
  ra as (
    select a.route_id, a.w, a.ne, hh.h
      from (select route_id, w, sum(n_eligible) ne from s group by 1, 2) a
      join (select route_id, w, array_agg(sv order by i) h
              from (select route_id, w, u.i, sum(u.v)::int sv from s, unnest(s.hist) with ordinality u(v, i) group by 1, 2, 3) z
             group by 1, 2) hh using (route_id, w)
  ),
  rb as (
    select ra.route_id, ra.w, ra.ne, round(100.0 * x.on_time / nullif(x.total, 0), 1) as pct, rpt_hist_pct(ra.h, 0.5) as med
      from ra cross join lateral rpt_hist_split(ra.h, e, l) x
  ),
  rc as (
    select cu.route_id, rs.short_name, cu.pct, pr.pct as prev_pct, round(cu.pct - pr.pct, 1) as delta_pp,
           cu.med as median_delay_s, pr.med as prev_median_delay_s, cu.ne as passages
      from rb cu join rb pr on pr.route_id = cu.route_id and pr.w = 'prev'
      left join routes_styled rs on rs.route_id = cu.route_id
     where cu.w = 'cur' and cu.ne >= minr and pr.ne >= minr
  ),
  ha as (
    select a.hour, a.w, a.ne, hh.h
      from (select hour, w, sum(n_eligible) ne from s group by 1, 2) a
      join (select hour, w, array_agg(sv order by i) h
              from (select hour, w, u.i, sum(u.v)::int sv from s, unnest(s.hist) with ordinality u(v, i) group by 1, 2, 3) z
             group by 1, 2) hh using (hour, w)
  ),
  hb as (
    select ha.hour, ha.w, ha.ne, round(100.0 * x.on_time / nullif(x.total, 0), 1) as pct
      from ha cross join lateral rpt_hist_split(ha.h, e, l) x
  ),
  hc as (
    select cu.hour, cu.pct, pr.pct as prev_pct, round(cu.pct - pr.pct, 1) as delta_pp, cu.ne as passages
      from hb cu join hb pr on pr.hour = cu.hour and pr.w = 'prev'
     where cu.w = 'cur' and cu.ne >= minr and pr.ne >= minr
  )
  select jsonb_build_object(
           'degraded', coalesce((select jsonb_agg(to_jsonb(rc) order by delta_pp) from rc where delta_pp <= -dpp), '[]'),
           'improved', coalesce((select jsonb_agg(to_jsonb(rc) order by delta_pp desc) from rc where delta_pp >= dpp), '[]')),
         jsonb_build_object(
           'degraded', coalesce((select jsonb_agg(to_jsonb(hc) order by delta_pp) from hc where delta_pp <= -dpp), '[]'),
           'improved', coalesce((select jsonb_agg(to_jsonb(hc) order by delta_pp desc) from hc where delta_pp >= dpp), '[]'))
    into routes, hours;

  v  := (cur->'indicators'->'punctualitate'->>'value')::numeric;
  pv := (prev->'indicators'->'punctualitate'->>'value')::numeric;
  if v is not null and pv is not null then
    head := head || to_jsonb(format('Punctualitatea a fost %s%% (%s%s pp față de săptămâna anterioară).',
                                    v, case when v >= pv then '+' else '−' end, abs(round(v - pv, 1))));
  elsif v is not null then
    head := head || to_jsonb(format('Punctualitatea a fost %s%%. Nu există date pentru săptămâna anterioară.', v));
  else
    head := head || to_jsonb('Nu există date pentru această săptămână.'::text);
  end if;
  if jsonb_array_length(routes->'degraded') > 0 then
    head := head || to_jsonb(format('Linii degradate (≥ %s pp): %s.', dpp,
              (select string_agg(format('%s (%s pp)', x->>'short_name', x->>'delta_pp'), ', ') from jsonb_array_elements(routes->'degraded') x)));
  end if;
  if jsonb_array_length(hours->'degraded') > 0 then
    head := head || to_jsonb(format('Ore degradate: %s.',
              (select string_agg(format('%s:00 (%s pp)', x->>'hour', x->>'delta_pp'), ', ') from jsonb_array_elements(hours->'degraded') x)));
  end if;
  v := (cur->'indicators'->'curse_realizate'->>'value')::numeric;
  if v is not null then
    head := head || to_jsonb(format('Curse realizate confirmate GPS: %s%% (%s din %s).', v,
              cur->'indicators'->'curse_realizate'->>'numerator', cur->'indicators'->'curse_realizate'->>'denominator'));
  end if;

  return jsonb_build_object(
    'week', jsonb_build_object('from', ws, 'to', we), 'previous_week', jsonb_build_object('from', pws, 'to', pwe),
    'headlines', head, 'current', cur, 'previous', prev, 'routes', routes, 'hours', hours,
    'generated_at', now());
end $$;

revoke all on function public.rpt_rh_src(date, date) from public, anon;
revoke all on function public.rpt_stop_src(date, date) from public, anon;
revoke all on function public.rpt_trip_src(date, date, boolean) from public, anon;
revoke all on function public.rpt_full_months(date, date) from public, anon;
grant execute on function public.rpt_kpis(date, date, text, int, text) to anon, authenticated;
grant execute on function public.rpt_report(date, date, text, int, text) to anon, authenticated;
grant execute on function public.rpt_weekly_digest(date) to anon, authenticated;
