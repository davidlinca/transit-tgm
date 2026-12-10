-- Transit TGM – zile excluse + raportul v3 (încrederea în cifre, explicată pentru personal).
--
-- Regula nouă: o zi în care colectarea NOASTRĂ a mers sub min_collect_pct (90%) din programul de circulație nu intră în
-- indicatori. Motiv: altfel cursele pe care nu le-am putut vedea ar apărea ca „neefectuate” (ex.: 7 dec 2026, colectarea a
-- pornit seara – 10,8% din program – și scădea „Curse efectuate” pe decembrie de la ~74% la ~53%). Ziua rămâne în baza de
-- date și în rapoartele de calitate; doar nu intră în cifre. Raportul spune mereu care zile au fost excluse și de ce.
--
-- Raportul v3 întoarce, în data_quality, un verdict (ridicată / medie / scăzută) și o listă de verificări scrise pentru
-- personal, fiecare cu nivel (ok / atentie / problema / info). Lista `warnings` rămâne (textele verificărilor care nu sunt ok).

insert into public.rpt_settings (key, value, unit, description) values
  ('min_collect_pct', 90, '%', 'O zi intră în indicatori doar dacă colectarea a funcționat cel puțin atât din programul de circulație')
on conflict (key) do nothing;

alter table public.rpt_day_quality add column if not exists excluded boolean not null default false;
update public.rpt_day_quality
   set excluded = coalesce((metrics->>'collector_uptime_pct')::numeric < rpt_setting('min_collect_pct'), false);

-- „7 decembrie”
create or replace function public.rpt_day_label(p_day date) returns text
language sql immutable set search_path = public as $$
  select extract(day from p_day)::int || ' ' || (array['ianuarie', 'februarie', 'martie', 'aprilie', 'mai', 'iunie', 'iulie', 'august',
           'septembrie', 'octombrie', 'noiembrie', 'decembrie'])[extract(month from p_day)::int]
$$;

-- agregarea zilei marchează ziua ca exclusă înainte să reconstruiască luna
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_rollup_day(date,boolean,boolean)'::regprocedure);
  if strpos(d, 'min_collect_pct') = 0 then
    d := replace(d, '  perform rpt_rollup_month(p_day);',
      '  update rpt_day_quality set excluded = coalesce((metrics->>''collector_uptime_pct'')::numeric < rpt_setting(''min_collect_pct''), false)' || chr(10) ||
      '   where service_date = p_day;' || chr(10) ||
      '  perform rpt_rollup_month(p_day);');
    if strpos(d, 'min_collect_pct') = 0 then raise exception 'rpt_rollup_day: marcaj negăsit'; end if;
    execute d;
  end if;
end $do$;

-- luna se construiește fără zilele excluse
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_rollup_month(date)'::regprocedure);
  if strpos(d, 'and q.excluded') = 0 then
    d := replace(d, 'with d as (select * from rpt_route_hour_day where service_date between m and m_end),',
      'with d as (select * from rpt_route_hour_day x where x.service_date between m and m_end' || chr(10) ||
      '               and not exists (select 1 from rpt_day_quality q where q.service_date = x.service_date and q.excluded)),');
    d := replace(d, 'with d as (select * from rpt_stop_day where service_date between m and m_end)',
      'with d as (select * from rpt_stop_day x where x.service_date between m and m_end' || chr(10) ||
      '               and not exists (select 1 from rpt_day_quality q where q.service_date = x.service_date and q.excluded))');
    if strpos(d, 'and q.excluded') = 0 then raise exception 'rpt_rollup_month: marcaj negăsit'; end if;
    execute d;
  end if;
end $do$;

-- sursele zilnice sar peste zilele excluse
create or replace function public.rpt_rh_src(p_from date, p_to date)
returns table (route_id text, direction_id smallint, hour smallint, day_type text,
               n_passages bigint, n_eligible bigint, n_inferred bigint, hist int[],
               hw_pairs bigint, hw_regular bigint, hw_sum_act bigint, hw_sum_act2 bigint, hw_sum_sch bigint, hw_sum_sch2 bigint)
language sql stable set search_path = public as $$
  with fm as (select rpt_full_months(p_from, p_to) as month)
  select route_id, direction_id, hour, day_type, n_passages, n_eligible, n_inferred, hist,
         hw_pairs, hw_regular, hw_sum_act, hw_sum_act2, hw_sum_sch, hw_sum_sch2
    from rpt_route_hour_month where month in (select month from fm)
  union all
  select route_id, direction_id, hour, day_type, n_passages, n_eligible, n_inferred, hist::int[],
         hw_pairs, hw_regular, hw_sum_act, hw_sum_act2, hw_sum_sch, hw_sum_sch2
    from rpt_route_hour_day d
   where d.service_date between p_from and p_to
     and date_trunc('month', d.service_date)::date not in (select month from fm)
     and not exists (select 1 from rpt_day_quality q where q.service_date = d.service_date and q.excluded)
$$;

create or replace function public.rpt_stop_src(p_from date, p_to date)
returns table (route_id text, direction_id smallint, stop_id text, day_type text, n_eligible bigint, hist int[])
language sql stable set search_path = public as $$
  with fm as (select rpt_full_months(p_from, p_to) as month)
  select route_id, direction_id, stop_id, day_type, n_eligible, hist
    from rpt_stop_month where month in (select month from fm)
  union all
  select route_id, direction_id, stop_id, day_type, n_eligible, hist::int[]
    from rpt_stop_day d
   where d.service_date between p_from and p_to
     and date_trunc('month', d.service_date)::date not in (select month from fm)
     and not exists (select 1 from rpt_day_quality q where q.service_date = d.service_date and q.excluded)
$$;

create or replace function public.rpt_trip_src(p_from date, p_to date, p_daily_only boolean default false)
returns table (route_id text, direction_id smallint, day_type text,
               sched bigint, realized bigint, partial bigint, unobserved bigint, suspect bigint, observed bigint,
               extra bigint, multi bigint, km_sched numeric, km_real numeric, km_obs numeric, dep_hist int[])
language sql stable set search_path = public as $$
  with fm as (select month from rpt_full_months(p_from, p_to) month where not p_daily_only),
  d as (
    select * from rpt_trip_day t
     where t.service_date between p_from and p_to
       and date_trunc('month', t.service_date)::date not in (select month from fm)
       and not exists (select 1 from rpt_day_quality q where q.service_date = t.service_date and q.excluded)
  ),
  agg as (
    select d.route_id, d.direction_id, d.day_type,
           count(*) filter (where status <> 'extra')                   as sched,
           count(*) filter (where status = 'realizata')                as realized,
           count(*) filter (where status = 'partiala')                 as partial,
           count(*) filter (where status = 'neobservata')              as unobserved,
           count(*) filter (where suspect)                             as suspect,
           count(*) filter (where status in ('realizata', 'partiala')) as observed,
           count(*) filter (where status = 'extra')                    as extra,
           count(*) filter (where vehicles > 1)                        as multi,
           coalesce(sum(km_sched) filter (where status <> 'extra'), 0) as km_sched,
           coalesce(sum(km_realized), 0)                               as km_real,
           coalesce(sum(km_observed), 0)                               as km_obs
      from d group by 1, 2, 3
  ),
  dep as (
    select d.route_id, d.direction_id, d.day_type, rpt_bin(d.first_dep_delay_s) as b, count(*)::int as c
      from d where d.first_dep_delay_s is not null group by 1, 2, 3, 4
  ),
  deph as (
    select a.route_id, a.direction_id, a.day_type, array_agg(coalesce(dep.c, 0) order by i) as dep_hist
      from agg a cross join generate_series(1, 83) i
      left join dep on dep.route_id = a.route_id and dep.direction_id = a.direction_id and dep.day_type = a.day_type and dep.b = i
     group by 1, 2, 3
  )
  select route_id, direction_id, day_type, sched, realized, partial, unobserved, suspect, observed, extra, multi,
         km_sched, km_real, km_obs, dep_hist
    from rpt_trip_month where month in (select month from fm)
  union all
  select a.route_id, a.direction_id, a.day_type, a.sched, a.realized, a.partial, a.unobserved, a.suspect, a.observed,
         a.extra, a.multi, a.km_sched, a.km_real, a.km_obs, h.dep_hist
    from agg a join deph h using (route_id, direction_id, day_type)
$$;
revoke all on function public.rpt_rh_src(date, date) from public, anon;
revoke all on function public.rpt_stop_src(date, date) from public, anon;
revoke all on function public.rpt_trip_src(date, date, boolean) from public, anon;

-- rpt_kpis: zilele cu date = zilele care intră în cifre
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_kpis(date,date,text,integer,text)'::regprocedure);
  if strpos(d, 'not q.excluded') = 0 then
    d := replace(d, 'where q.service_date between p_from and p_to and (p_day_type is null or q.day_type = p_day_type);',
                    'where q.service_date between p_from and p_to and (p_day_type is null or q.day_type = p_day_type) and not q.excluded;');
    if strpos(d, 'not q.excluded') = 0 then raise exception 'rpt_kpis: marcaj negăsit'; end if;
    execute d;
  end if;
end $do$;

-- raportul v3
create or replace function public.rpt_report(p_from date, p_to date, p_route text default null,
  p_direction int default null, p_day_type text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  t0 timestamptz := clock_timestamp();
  e int := rpt_setting('early_s'); l int := rpt_setting('late_s');
  minr int := rpt_setting('min_passages_rank'); mins int := rpt_setting('min_passages_stop');
  min_collect numeric := rpt_setting('min_collect_pct');
  today date := (now() at time zone 'Europe/Bucharest')::date;
  first_day date := (select min(service_date) from rpt_day_quality);
  last_day  date := (select max(service_date) from rpt_day_quality);
  pv record; cur jsonb; prev jsonb; kpis jsonb; by_route jsonb; by_hour jsonb; by_month jsonb;
  top_stops jsonb; dq jsonb; method jsonb; provisional boolean;
  expected int; q record; excl text; n_excl int; checks jsonb := '[]'::jsonb; confidence text; conf_text text;
begin
  if p_to < p_from then raise exception 'Interval invalid: % > %', p_from, p_to; end if;
  if p_to - p_from > 400 then raise exception 'Intervalul maxim este de 400 de zile'; end if;
  if p_from < today - rpt_setting('daily_keep_days')::int
     and (p_from <> date_trunc('month', p_from)::date or p_to <> (date_trunc('month', p_to) + interval '1 month - 1 day')::date) then
    raise exception 'Pentru perioade mai vechi de % zile, raportul se face pe luni întregi (detaliul zilnic nu se mai păstrează).', rpt_setting('daily_keep_days');
  end if;

  select * into pv from rpt_prev_period(p_from, p_to);
  cur  := rpt_kpis(p_from, p_to, p_route, p_direction, p_day_type);
  prev := rpt_kpis(pv.prev_from, pv.prev_to, p_route, p_direction, p_day_type);

  -- indicatorii, cu denumirea pentru personal și diferența față de perioada anterioară
  select jsonb_agg(jsonb_build_object(
           'code', i.code, 'name', i.name, 'plain_name', coalesce(i.plain_name, i.name), 'plain_help', rpt_fill(i.plain_help),
           'formula', i.formula, 'source', i.source, 'unit', i.unit,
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

  -- pe linii, pe ore, stații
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

  -- calitatea datelor: doar zilele care intră în cifre
  expected := greatest(least(p_to, today - 1) - p_from + 1, 0);
  select count(*) as days_data,
         count(*) filter (where is_final) as days_final,
         round(100.0 * sum((metrics->>'trips_observed')::int) / nullif(sum((metrics->>'trips_scheduled')::int), 0), 1) as gps_cov,
         round(avg((metrics->>'collector_uptime_pct')::numeric), 1) as uptime,
         sum((metrics->>'feed_stale_min')::int) as stale,
         round(100.0 * sum((metrics->>'trips_multi_vehicle')::int) / nullif(sum((metrics->>'trips_observed')::int), 0), 1) as multi,
         round(100.0 * sum((metrics->>'passages_inferred')::int) / nullif(sum((metrics->>'passages')::int), 0), 1) as inferred,
         round(100.0 * sum((metrics->>'passages_eligible')::int) / nullif(sum((metrics->>'passages')::int), 0), 1) as eligible
    into q
    from rpt_day_quality
   where service_date between p_from and p_to and (p_day_type is null or day_type = p_day_type) and not excluded;

  select string_agg(format('%s (colectare %s%%)', rpt_day_label(service_date),
                           replace(round((metrics->>'collector_uptime_pct')::numeric)::text, '.', ',')), ', ' order by service_date),
         count(*)
    into excl, n_excl
    from rpt_day_quality
   where service_date between p_from and p_to and (p_day_type is null or day_type = p_day_type) and excluded;

  -- verificările, în limbajul personalului
  if expected > 0 then
    checks := checks || jsonb_build_object('code', 'zile',
      'level', case when q.days_data >= expected then 'ok' when q.days_data * 2 >= expected then 'atentie' else 'problema' end,
      'text', case
        when q.days_data >= expected then format('Avem date pentru toate cele %s zile ale perioadei.', expected)
        when first_day is not null and p_from < first_day
          then format('Avem date pentru %s din %s zile: colectarea a început pe %s.', q.days_data, expected, rpt_day_label(first_day))
        else format('Avem date pentru %s din %s zile.', q.days_data, expected) end);
  end if;
  if n_excl > 0 then
    checks := checks || jsonb_build_object('code', 'excluse', 'level', 'info',
      'text', format('Nu intră în cifre: %s. În aceste zile colectarea noastră a mers sub %s%% din program, așa că am fi socotit greșit cursele nevăzute.',
                     excl, round(min_collect)));
  end if;
  if q.gps_cov is not null then
    checks := checks || jsonb_build_object('code', 'gps',
      'level', case when q.gps_cov >= 90 then 'ok' when q.gps_cov >= 60 then 'atentie' else 'problema' end,
      'text', format('Am văzut prin GPS %s%% din cursele programate.%s', replace(q.gps_cov::text, '.', ','),
                     case when q.gps_cov < 95 then ' Cursele fără GPS nu sunt socotite anulate, deci „curse efectuate” și „kilometri efectuați” pot fi în realitate mai mari.' else '' end));
  end if;
  if q.stale > 0 then
    checks := checks || jsonb_build_object('code', 'sursa',
      'level', case when q.stale > 30 * greatest(q.days_data, 1) then 'atentie' else 'info' end,
      'text', format('Pozițiile din sursa operatorului nu s-au actualizat timp de %s min în total. În acele minute autobuzele par oprite pe hartă.', q.stale));
  end if;
  if q.inferred > 20 then
    checks := checks || jsonb_build_object('code', 'atribuire', 'level', 'atentie',
      'text', format('Sursa operatorului nu spune mereu ce cursă face fiecare autobuz; pentru %s%% din plecări cursa a fost stabilită de noi, din traseu și orar. Metoda trebuie confirmată cu dispeceratul.',
                     round(q.inferred)));
  end if;
  if q.multi > 5 then
    checks := checks || jsonb_build_object('code', 'dubluri', 'level', 'atentie',
      'text', format('%s%% din curse apar la două autobuze în același timp; corectarea e în lucru.', replace(q.multi::text, '.', ',')));
  end if;
  if p_to >= today then
    checks := checks || jsonb_build_object('code', 'azi', 'level', 'info',
      'text', 'Ziua de azi intră în raport mâine dimineață, după calculul de noapte. Pentru azi, vezi pagina Punctualitate.');
  end if;
  if exists (select 1 from rpt_indicators where active and contract_ref is null) then
    checks := checks || jsonb_build_object('code', 'anexa10', 'level', 'info',
      'text', 'Indicatorii sunt o propunere până la alinierea cu Anexa 10 a contractului de delegare.');
  end if;

  confidence := case
    when q.days_data = 0 then 'fara_date'
    when exists (select 1 from jsonb_array_elements(checks) c where c->>'level' = 'problema') then 'scazuta'
    when exists (select 1 from jsonb_array_elements(checks) c where c->>'level' = 'atentie') then 'medie'
    else 'ridicata' end;
  conf_text := case confidence
    when 'fara_date' then 'Nu avem încă date pentru această perioadă.'
    when 'scazuta'   then 'Cifrele sunt orientative: lipsesc multe date. Nu le folosiți încă în rapoarte oficiale.'
    when 'medie'     then 'Cifrele sunt bune pentru uz intern. Înainte de a le prezenta în afara companiei, verificați observațiile de mai jos.'
    else 'Datele sunt complete pentru perioada aleasă.' end;

  provisional := q.days_final < expected or p_to >= today;

  dq := jsonb_build_object(
    'confidence', confidence, 'confidence_text', conf_text, 'checks', checks,
    'days_expected', expected, 'days_with_data', q.days_data, 'days_final', q.days_final, 'days_excluded', n_excl,
    'gps_coverage_pct', q.gps_cov, 'collector_uptime_pct', q.uptime, 'feed_stale_min', q.stale,
    'multi_vehicle_pct', q.multi, 'inferred_pct', q.inferred, 'eligible_pct', q.eligible,
    'warnings', coalesce((select jsonb_agg(c->'text') from jsonb_array_elements(checks) c where c->>'level' <> 'ok'), '[]'::jsonb));

  select jsonb_build_object(
           'settings', (select jsonb_object_agg(key, value) from rpt_settings),
           'rules', jsonb_build_array(
             'Trecerea prin stație: pozițiile GPS sunt proiectate pe traseul cursei, iar momentul trecerii e interpolat între ultima poziție dinaintea stației și prima de după ea. La prima stație se măsoară plecarea, la ultima sosirea.',
             format('O trecere intră în punctualitate doar dacă cele două poziții GPS sunt la cel mult %s s una de alta.', rpt_setting('max_gap_s')),
             format('La timp = cel mult %s min mai devreme și cel mult %s min mai târziu decât orarul (ambele capete incluse).', rpt_min_txt(e), rpt_min_txt(l)),
             'Ziua de serviciu: fus orar Europe/Bucharest; o cursă aparține zilei în care a început. Ora unei treceri = ora reală.',
             format('Cursă efectuată = cel puțin %s%% din stațiile ei văzute prin GPS. Cursele fără nicio trecere sunt „fără GPS”, nu „anulate”.', round(rpt_setting('trip_complete_ratio') * 100)),
             'Curse „de verificat”: fără GPS, dar aflate între două curse efectuate ale aceleiași linii și aceluiași sens. Se verifică împreună cu operatorul înainte de orice concluzie.',
             format('Zilele în care colectarea a funcționat sub %s%% din programul de circulație nu intră în indicatori.', round(min_collect)),
             'Km efectuați = lungimea traseului din GTFS pentru cursele efectuate.',
             format('Intervale păstrate: între două curse consecutive din orar, ambele văzute în aceeași stație, unde intervalul programat e de cel mult %s min.', rpt_min_txt(rpt_setting('headway_max_s'))),
             'Întârzierea tipică și „1 din 10” pe perioade agregate se calculează dintr-o histogramă cu pas de 30 s; numerele de treceri (la timp / devreme / târziu) sunt exacte.',
             'Zilele încheiate sunt calculate o singură dată, noaptea, și nu se mai modifică – cifrele unui raport trimis rămân aceleași.'),
           'sources', jsonb_build_array('GTFS static Transport Local (orar, trasee, stații)', 'Poziții GPS publice ale vehiculelor (live.transportlocal.ro), colectate la 10 s'))
    into method;

  return jsonb_build_object(
    'meta', jsonb_build_object(
      'generated_at', now(), 'compute_ms', round(extract(epoch from clock_timestamp() - t0) * 1000),
      'first_data_day', first_day, 'last_data_day', last_day,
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
revoke all on function public.rpt_report(date, date, text, int, text) from public;
grant execute on function public.rpt_report(date, date, text, int, text) to anon, authenticated;
