-- Transit TGM – pagina Punctualitate: rezumatul zilei cu un reper de comparație corect.
--
-- Reguli de business:
--   * „Azi” se compară până la aceeași oră, nu cu o zi întreagă (dimineața nu se compară cu seara).
--   * Reperul preferat e aceeași zi a săptămânii de acum 7 zile (marți cu marți). Dacă nu avem date, ieri, doar dacă
--     e același tip de zi (lucrătoare cu lucrătoare). Altfel nu comparăm și spunem de ce.
--   * Un reper e valabil doar dacă acolo am urmărit prin GPS cel puțin 60% din cursele programate în fereastră
--     (altfel comparăm cu o zi în care colectarea a mers doar o oră).
--   * Mediana se calculează din toate trecerile (nu mediana medianelor pe linii) – fiecare trecere cântărește la fel.
--   * Pragurile vin din rpt_settings – aceleași ca în rapoarte.

create or replace function public.punctuality_summary(p_from date, p_to date, p_until time default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  e int := rpt_setting('early_s'); l int := rpt_setting('late_s'); g int := rpt_setting('max_gap_s');
  u int := case when p_until is null then null else extract(epoch from p_until)::int end;
  r record; sched int; obs int;
begin
  select count(*) as n,
         count(*) filter (where delay_s between -e and l) as on_time,
         count(*) filter (where delay_s < -e) as early,
         count(*) filter (where delay_s > l) as late,
         percentile_cont(0.5) within group (order by delay_s) as med,
         percentile_cont(0.9) within group (order by delay_s) as p90
    into r
    from stop_passages sp
   where sp.service_date between p_from and p_to and sp.gps_gap_s <= g
     and (u is null or extract(epoch from (sp.actual_at at time zone 'Europe/Bucharest') - sp.service_date::timestamp) <= u);

  -- curse programate (cu plecarea până la ora limită) și câte dintre ele am văzut prin GPS
  select count(*) into sched
    from generate_series(p_from, p_to, interval '1 day') d
    join gtfs_trips t on t.service_id in (select rpt_service_ids(d::date))
   where u is null or t.start_sec <= u;
  select count(distinct (sp.service_date, sp.trip_id)) into obs
    from stop_passages sp join gtfs_trips t on t.trip_id = sp.trip_id
   where sp.service_date between p_from and p_to and (u is null or t.start_sec <= u);

  return jsonb_build_object(
    'from', p_from, 'to', p_to, 'until', to_char(p_until, 'HH24:MI'),
    'passages', r.n, 'on_time', r.on_time, 'early', r.early, 'late', r.late,
    'pct_on_time', round(100.0 * r.on_time / nullif(r.n, 0), 1),
    'pct_early',   round(100.0 * r.early   / nullif(r.n, 0), 1),
    'pct_late',    round(100.0 * r.late    / nullif(r.n, 0), 1),
    'median_delay_s', round(r.med), 'p90_delay_s', round(r.p90),
    'trips_scheduled', sched, 'trips_observed', obs,
    'coverage_pct', round(100.0 * obs / nullif(sched, 0), 1),
    'thresholds', jsonb_build_object('early_s', e, 'late_s', l));
end $$;

create or replace function public.punctuality_overview(p_period text default 'azi')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  today  date := (now() at time zone 'Europe/Bucharest')::date;
  nowt   time := date_trunc('minute', (now() at time zone 'Europe/Bucharest')::time);
  zile   text[] := array['luni', 'marți', 'miercuri', 'joi', 'vineri', 'sâmbătă', 'duminică'];
  luni   text[] := array['ianuarie', 'februarie', 'martie', 'aprilie', 'mai', 'iunie', 'iulie', 'august',
                         'septembrie', 'octombrie', 'noiembrie', 'decembrie'];
  cf date; ct date; untl time; cur jsonb; base jsonb; bf date; bt date; blabel text; why text; cand record;
  min_cov numeric := 60;
begin
  if p_period = 'azi' then
    cf := today; ct := today; untl := nowt;
  elsif p_period = 'ieri' then
    cf := today - 1; ct := today - 1;
  elsif p_period = '7zile' then
    cf := today - 7; ct := today - 1;
  else
    raise exception 'Perioadă necunoscută: % (azi, ieri, 7zile)', p_period;
  end if;
  cur := punctuality_summary(cf, ct, untl);

  if p_period in ('azi', 'ieri') then
    for cand in
      select cf - 7 as d, 'week' as kind
      union all
      select cf - 1, 'prev' where rpt_day_type(cf - 1) = rpt_day_type(cf)
    loop
      base := punctuality_summary(cand.d, cand.d, untl);
      if coalesce((base->>'coverage_pct')::numeric, 0) >= min_cov and (base->>'passages')::int > 0 then
        bf := cand.d; bt := cand.d;
        blabel := case when cand.kind = 'prev' and p_period = 'azi' then 'ieri'
                       when cand.kind = 'prev' then 'alaltăieri'
                       else format('%s, %s %s', zile[extract(isodow from cand.d)::int], extract(day from cand.d), luni[extract(month from cand.d)::int]) end
                  || coalesce(' până la ' || to_char(untl, 'HH24:MI'), '');
        exit;
      end if;
      base := null;
    end loop;
    if base is null then
      why := 'Nu avem încă o zi comparabilă: aceeași zi de săptămâna trecută sau ieri, cu GPS pe cel puțin 60% din curse.';
    end if;
  else
    base := punctuality_summary(cf - 7, ct - 7, null);
    if coalesce((base->>'coverage_pct')::numeric, 0) >= min_cov and (base->>'passages')::int > 0 then
      bf := cf - 7; bt := ct - 7; blabel := 'cele 7 zile dinainte';
    else
      base := null; why := 'Nu avem încă 7 zile anterioare complete (colectarea a început pe 7 decembrie 2026).';
    end if;
  end if;

  return jsonb_build_object(
    'period', p_period, 'from', cf, 'to', ct, 'until', to_char(untl, 'HH24:MI'),
    'label', case p_period
               when 'azi'  then format('%s, %s %s', initcap(zile[extract(isodow from cf)::int]), extract(day from cf), luni[extract(month from cf)::int])
               when 'ieri' then format('Ieri, %s %s %s', zile[extract(isodow from cf)::int], extract(day from cf), luni[extract(month from cf)::int])
               else format('%s %s – %s %s', extract(day from cf), luni[extract(month from cf)::int], extract(day from ct), luni[extract(month from ct)::int]) end,
    'current', cur,
    'baseline', base, 'baseline_label', blabel, 'baseline_from', bf, 'baseline_to', bt, 'baseline_missing_reason', why);
end $$;

revoke all on function public.punctuality_summary(date, date, time) from public;
revoke all on function public.punctuality_overview(text) from public;
grant execute on function public.punctuality_summary(date, date, time) to anon, authenticated;
grant execute on function public.punctuality_overview(text) to anon, authenticated;
