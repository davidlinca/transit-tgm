-- Transit TGM – modulul de raportare, partea 3: registrul de reclamații (baza), indicatorii pe perioadă,
-- raportul (cu comparație), raportul trimestrial, sumarul săptămânal.

-- 1. Registrul de reclamații (Faza 3 – baza de date și regulile; interfața vine mai târziu).
--    Conține date personale → fără acces anonim. Indicatorul se publică doar agregat.
create table if not exists public.rpt_complaints (
  id           bigint generated always as identity primary key,
  received_at  timestamptz not null default now(),
  channel      text not null check (channel in ('telefon', 'email', 'scris', 'online', 'in_persoana', 'alvea', 'altul')),
  category     text not null default 'altele'
               check (category in ('punctualitate', 'cursa_nerealizata', 'comportament_personal', 'vehicul', 'curatenie',
                                   'traseu_statie', 'tarif_bilet', 'informare', 'altele')),
  route_id     text,
  stop_id      text,
  incident_at  timestamptz,
  description  text not null,
  contact      jsonb,                         -- date personale (nume, e-mail, telefon) – nu ies niciodată în rapoarte
  status       text not null default 'inregistrata'
               check (status in ('inregistrata', 'in_analiza', 'raspunsa', 'inchisa')),
  due_at       timestamptz not null,
  answered_at  timestamptz,
  response     text,
  created_at   timestamptz not null default now(),
  check (answered_at is null or response is not null),
  check (status not in ('raspunsa', 'inchisa') or answered_at is not null)
);
create index if not exists rpt_complaints_received_idx on public.rpt_complaints (received_at);
alter table public.rpt_complaints enable row level security;

create or replace function public.rpt_complaints_set_due() returns trigger
language plpgsql set search_path = public as $$
begin
  new.due_at := new.received_at + make_interval(days => rpt_setting('complaint_days')::int);
  return new;
end $$;
drop trigger if exists rpt_complaints_due on public.rpt_complaints;
create trigger rpt_complaints_due before insert or update of received_at on public.rpt_complaints
  for each row execute function public.rpt_complaints_set_due();

create or replace function public.rpt_complaint_register(p_channel text, p_description text, p_category text default 'altele',
  p_route_id text default null, p_stop_id text default null, p_incident_at timestamptz default null,
  p_contact jsonb default null, p_received_at timestamptz default now())
returns bigint language sql security definer set search_path = public as $$
  insert into rpt_complaints (channel, description, category, route_id, stop_id, incident_at, contact, received_at)
  values (p_channel, p_description, p_category, p_route_id, p_stop_id, p_incident_at, p_contact, p_received_at)
  returning id
$$;

create or replace function public.rpt_complaint_answer(p_id bigint, p_response text, p_answered_at timestamptz default now())
returns jsonb language plpgsql security definer set search_path = public as $$
declare c rpt_complaints;
begin
  if coalesce(trim(p_response), '') = '' then raise exception 'Răspunsul nu poate fi gol'; end if;
  select * into c from rpt_complaints where id = p_id for update;
  if not found then raise exception 'Reclamația % nu există', p_id; end if;
  if c.answered_at is not null then raise exception 'Reclamația % are deja răspuns (%)', p_id, c.answered_at; end if;
  if p_answered_at < c.received_at then raise exception 'Data răspunsului e înaintea înregistrării'; end if;
  update rpt_complaints set response = p_response, answered_at = p_answered_at, status = 'raspunsa' where id = p_id;
  return jsonb_build_object('id', p_id, 'in_termen', p_answered_at <= c.due_at, 'termen', c.due_at);
end $$;

revoke all on function public.rpt_complaint_register(text, text, text, text, text, timestamptz, jsonb, timestamptz) from public, anon;
revoke all on function public.rpt_complaint_answer(bigint, text, timestamptz) from public, anon;
grant execute on function public.rpt_complaint_register(text, text, text, text, text, timestamptz, jsonb, timestamptz) to authenticated;
grant execute on function public.rpt_complaint_answer(bigint, text, timestamptz) to authenticated;

-- Indicatorul: dintre reclamațiile primite în perioadă, câte au primit răspuns în termen.
-- Numitorul = cele cu răspuns + cele fără răspuns al căror termen a expirat (cele încă în termen nu se judecă).
create or replace function public.rpt_complaints_kpi(p_from date, p_to date, p_route text default null)
returns jsonb language sql stable security definer set search_path = public as $$
  with c as (
    select * from rpt_complaints
     where received_at >= (p_from::timestamp at time zone 'Europe/Bucharest')
       and received_at <  ((p_to + 1)::timestamp at time zone 'Europe/Bucharest')
       and (p_route is null or route_id = p_route)
  )
  select jsonb_build_object(
    'received',          count(*),
    'answered_on_time',  count(*) filter (where answered_at <= due_at),
    'answered_late',     count(*) filter (where answered_at > due_at),
    'open_overdue',      count(*) filter (where answered_at is null and due_at < now()),
    'open_in_term',      count(*) filter (where answered_at is null and due_at >= now()),
    'by_category',       coalesce((select jsonb_object_agg(category, n) from (select category, count(*) n from c group by 1) x), '{}'::jsonb))
  from c
$$;

-- 2. Perioada de comparație: lună întreagă → luna anterioară; trimestru întreg → trimestrul anterior;
--    altfel → intervalul de aceeași lungime imediat dinainte.
create or replace function public.rpt_prev_period(p_from date, p_to date, out prev_from date, out prev_to date, out kind text)
language plpgsql immutable as $$
begin
  if p_from = date_trunc('quarter', p_from)::date and p_to = (date_trunc('quarter', p_from) + interval '3 months - 1 day')::date then
    prev_from := (p_from - interval '3 months')::date; prev_to := p_from - 1; kind := 'trimestrul anterior';
  elsif p_from = date_trunc('month', p_from)::date and p_to = (date_trunc('month', p_from) + interval '1 month - 1 day')::date then
    prev_from := (p_from - interval '1 month')::date; prev_to := p_from - 1; kind := 'luna anterioară';
  else
    prev_to := p_from - 1; prev_from := p_from - (p_to - p_from + 1); kind := 'perioada anterioară de aceeași lungime';
  end if;
end $$;

-- 3. Indicatorii pentru o perioadă (doar din agregări).
create or replace function public.rpt_kpis(p_from date, p_to date, p_route text default null,
  p_direction int default null, p_day_type text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  e int := rpt_setting('early_s'); l int := rpt_setting('late_s');
  te int := rpt_setting('term_early_s'); tl int := rpt_setting('term_late_s');
  h int[]; ne bigint; np bigint; ninf bigint; hp bigint; hr bigint; sa numeric; sa2 numeric; ss numeric; ss2 numeric;
  sp record; t record; c jsonb; days_data int;
begin
  select rpt_hist_sum(r.hist), sum(r.n_eligible), sum(r.n_passages), sum(r.n_inferred), sum(r.hw_pairs), sum(r.hw_regular),
         sum(r.hw_sum_act), sum(r.hw_sum_act2), sum(r.hw_sum_sch), sum(r.hw_sum_sch2)
    into h, ne, np, ninf, hp, hr, sa, sa2, ss, ss2
    from rpt_route_hour_day r
   where r.service_date between p_from and p_to
     and (p_route is null or r.route_id = p_route)
     and (p_direction is null or r.direction_id = p_direction)
     and (p_day_type is null or r.day_type = p_day_type);
  select * into sp from rpt_hist_split(h, e, l);

  select count(*) filter (where status <> 'extra')                         as sched,
         count(*) filter (where status = 'realizata')                      as realized,
         count(*) filter (where status = 'partiala')                       as partial,
         count(*) filter (where status = 'neobservata')                    as unobserved,
         count(*) filter (where suspect)                                   as suspect,
         count(*) filter (where status in ('realizata', 'partiala'))       as observed,
         count(*) filter (where status = 'extra')                          as extra,
         count(*) filter (where vehicles > 1)                              as multi,
         coalesce(sum(km_sched) filter (where status <> 'extra'), 0)       as km_sched,
         coalesce(sum(km_realized), 0)                                     as km_real,
         coalesce(sum(km_observed), 0)                                     as km_obs,
         count(first_dep_delay_s)                                          as dep_n,
         count(*) filter (where first_dep_delay_s between -te and tl)      as dep_on,
         count(*) filter (where first_dep_delay_s < -te)                   as dep_early,
         count(distinct service_date)                                      as days
    into t
    from rpt_trip_day d
   where d.service_date between p_from and p_to
     and (p_route is null or d.route_id = p_route)
     and (p_direction is null or d.direction_id = p_direction)
     and (p_day_type is null or d.day_type = p_day_type);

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
          'value', round(100.0 * t.dep_on / nullif(t.dep_n, 0), 1), 'numerator', t.dep_on, 'denominator', t.dep_n,
          'coverage', round(100.0 * t.dep_n / nullif(t.sched, 0), 1),
          'extra', jsonb_build_object('pct_plecari_devreme', round(100.0 * t.dep_early / nullif(t.dep_n, 0), 1))),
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

-- 4. Raportul pentru o perioadă: indicatori + comparație, pe linii, pe ore, pe luni, topuri, calitate, metodologie.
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
  select * into pv from rpt_prev_period(p_from, p_to);
  cur  := rpt_kpis(p_from, p_to, p_route, p_direction, p_day_type);
  prev := rpt_kpis(pv.prev_from, pv.prev_to, p_route, p_direction, p_day_type);

  -- indicatorii, în ordinea catalogului, cu diferența față de perioada anterioară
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

  -- pe linii
  with rh as (
    select route_id, rpt_hist_sum(hist) as h, sum(n_eligible) as ne, sum(hw_pairs) as hp, sum(hw_regular) as hr
      from rpt_route_hour_day
     where service_date between p_from and p_to and (p_route is null or route_id = p_route)
       and (p_direction is null or direction_id = p_direction) and (p_day_type is null or day_type = p_day_type)
     group by route_id
  ),
  tr as (
    select route_id, count(*) filter (where status <> 'extra') as sched, count(*) filter (where status = 'realizata') as realized,
           count(*) filter (where status in ('realizata', 'partiala')) as observed,
           sum(km_realized) as km_real, sum(km_sched) filter (where status <> 'extra') as km_sched
      from rpt_trip_day
     where service_date between p_from and p_to and (p_route is null or route_id = p_route)
       and (p_direction is null or direction_id = p_direction) and (p_day_type is null or day_type = p_day_type)
     group by route_id
  ),
  ws as (
    select distinct on (route_id) route_id, stop_id, med
      from (select route_id, stop_id, rpt_hist_pct(rpt_hist_sum(hist), 0.5) as med, sum(n_eligible) as n
              from rpt_stop_day
             where service_date between p_from and p_to and (p_route is null or route_id = p_route)
               and (p_direction is null or direction_id = p_direction) and (p_day_type is null or day_type = p_day_type)
             group by route_id, stop_id) x
     where n >= mins
     order by route_id, med desc
  )
  select jsonb_agg(jsonb_build_object(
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
    into by_route
    from rh
    full join tr using (route_id)
    left join lateral rpt_hist_split(rh.h, e, l) s on true
    left join routes_styled r on r.route_id = coalesce(rh.route_id, tr.route_id)
    left join ws on ws.route_id = coalesce(rh.route_id, tr.route_id)
    left join gtfs_stops st on st.stop_id = ws.stop_id;

  -- pe ore
  with x as (
    select hour, rpt_hist_sum(hist) as h, sum(n_eligible) as ne
      from rpt_route_hour_day
     where service_date between p_from and p_to and (p_route is null or route_id = p_route)
       and (p_direction is null or direction_id = p_direction) and (p_day_type is null or day_type = p_day_type)
     group by hour
  )
  select jsonb_agg(jsonb_build_object(
           'hour', x.hour, 'passages', x.ne,
           'pct_on_time', round(100.0 * s.on_time / nullif(s.total, 0), 1),
           'pct_early', round(100.0 * s.early / nullif(s.total, 0), 1),
           'pct_late', round(100.0 * s.late / nullif(s.total, 0), 1),
           'median_delay_s', rpt_hist_pct(x.h, 0.5),
           'rankable', x.ne >= minr) order by x.hour)
    into by_hour
    from x cross join lateral rpt_hist_split(x.h, e, l) s;

  -- pe luni (dacă perioada trece de o lună)
  if date_trunc('month', p_from) <> date_trunc('month', p_to) then
    select jsonb_agg(jsonb_build_object(
             'month', to_char(m, 'YYYY-MM'),
             'from', greatest(m::date, p_from), 'to', least((m + interval '1 month - 1 day')::date, p_to),
             'indicators', rpt_kpis(greatest(m::date, p_from), least((m + interval '1 month - 1 day')::date, p_to),
                                    p_route, p_direction, p_day_type)->'indicators') order by m)
      into by_month
      from generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month') m;
  end if;

  -- cele mai întârziate stații (toate liniile)
  select jsonb_agg(z order by z.median_delay_s desc)
    into top_stops
    from (select sd.stop_id, st.name, sd.route_id, r.short_name, sum(sd.n_eligible) as passages,
                 rpt_hist_pct(rpt_hist_sum(sd.hist), 0.5) as median_delay_s
            from rpt_stop_day sd
            left join gtfs_stops st on st.stop_id = sd.stop_id
            left join routes_styled r on r.route_id = sd.route_id
           where sd.service_date between p_from and p_to and (p_route is null or sd.route_id = p_route)
             and (p_direction is null or sd.direction_id = p_direction) and (p_day_type is null or sd.day_type = p_day_type)
           group by sd.stop_id, st.name, sd.route_id, r.short_name
          having sum(sd.n_eligible) >= mins
           order by 6 desc
           limit 5) z;

  -- calitatea datelor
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
             'Trecerea prin stație: pozițiile GPS sunt proiectate pe traseul cursei, iar momentul trecerii e interpolat între ultima poziție dinaintea stației și prima de după ea.',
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

-- 5. Raportul trimestrial (pentru ADITP)
create or replace function public.rpt_quarterly(p_year int, p_quarter int)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare f date; t date;
begin
  if p_quarter not between 1 and 4 then raise exception 'Trimestrul trebuie să fie între 1 și 4'; end if;
  f := make_date(p_year, 3 * p_quarter - 2, 1);
  t := (f + interval '3 months - 1 day')::date;
  return rpt_report(f, t)
         || jsonb_build_object('report', jsonb_build_object(
              'type', 'trimestrial',
              'title', format('Raport trimestrial privind indicatorii de performanță – T%s %s', p_quarter, p_year),
              'operator', 'Transport Local SA Târgu Mureș',
              'recipient', 'ADITP Târgu Mureș',
              'contract', 'Contract de delegare a serviciului public de transport (HCL 269/2025)'));
end $$;

-- 6. Sumarul săptămânal pentru managementul operatorului: ce s-a degradat față de săptămâna anterioară.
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

  with a as (
    select r.route_id, w, rpt_hist_sum(hist) as h, sum(n_eligible) as ne
      from rpt_route_hour_day r
      cross join lateral (select case when r.service_date >= ws then 'cur' else 'prev' end as w) x
     where r.service_date between pws and we
     group by r.route_id, w
  ),
  b as (
    select a.route_id, a.w, a.ne, round(100.0 * s.on_time / nullif(s.total, 0), 1) as pct, rpt_hist_pct(a.h, 0.5) as med
      from a cross join lateral rpt_hist_split(a.h, e, l) s
  ),
  c as (
    select cu.route_id, rs.short_name, cu.pct as pct, pr.pct as prev_pct, round(cu.pct - pr.pct, 1) as delta_pp,
           cu.med as median_delay_s, pr.med as prev_median_delay_s, cu.ne as passages
      from b cu join b pr on pr.route_id = cu.route_id and pr.w = 'prev'
      left join routes_styled rs on rs.route_id = cu.route_id
     where cu.w = 'cur' and cu.ne >= minr and pr.ne >= minr
  )
  select jsonb_build_object(
           'degraded', coalesce((select jsonb_agg(to_jsonb(c) order by delta_pp) from c where delta_pp <= -dpp), '[]'),
           'improved', coalesce((select jsonb_agg(to_jsonb(c) order by delta_pp desc) from c where delta_pp >= dpp), '[]'))
    into routes;

  with a as (
    select r.hour, w, rpt_hist_sum(hist) as h, sum(n_eligible) as ne
      from rpt_route_hour_day r
      cross join lateral (select case when r.service_date >= ws then 'cur' else 'prev' end as w) x
     where r.service_date between pws and we
     group by r.hour, w
  ),
  b as (
    select a.hour, a.w, a.ne, round(100.0 * s.on_time / nullif(s.total, 0), 1) as pct
      from a cross join lateral rpt_hist_split(a.h, e, l) s
  ),
  c as (
    select cu.hour, cu.pct, pr.pct as prev_pct, round(cu.pct - pr.pct, 1) as delta_pp, cu.ne as passages
      from b cu join b pr on pr.hour = cu.hour and pr.w = 'prev'
     where cu.w = 'cur' and cu.ne >= minr and pr.ne >= minr
  )
  select jsonb_build_object(
           'degraded', coalesce((select jsonb_agg(to_jsonb(c) order by delta_pp) from c where delta_pp <= -dpp), '[]'),
           'improved', coalesce((select jsonb_agg(to_jsonb(c) order by delta_pp desc) from c where delta_pp >= dpp), '[]'))
    into hours;

  -- titlurile, în limbaj simplu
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
  v  := (cur->'indicators'->'curse_realizate'->>'value')::numeric;
  if v is not null then
    head := head || to_jsonb(format('Curse realizate confirmate GPS: %s%% (%s din %s).', v,
              cur->'indicators'->'curse_realizate'->>'numerator', cur->'indicators'->'curse_realizate'->>'denominator'));
  end if;

  return jsonb_build_object(
    'week', jsonb_build_object('from', ws, 'to', we), 'previous_week', jsonb_build_object('from', pws, 'to', pwe),
    'headlines', head, 'current', cur, 'previous', prev, 'routes', routes, 'hours', hours,
    'generated_at', now());
end $$;

-- 7. Drepturi: rapoartele pot fi citite de pagina web (ca pagina Punctualitate); agregarea și registrul nu.
revoke all on function public.rpt_kpis(date, date, text, int, text) from public;
revoke all on function public.rpt_report(date, date, text, int, text) from public;
revoke all on function public.rpt_quarterly(int, int) from public;
revoke all on function public.rpt_weekly_digest(date) from public;
revoke all on function public.rpt_complaints_kpi(date, date, text) from public;
grant execute on function public.rpt_kpis(date, date, text, int, text) to anon, authenticated;
grant execute on function public.rpt_report(date, date, text, int, text) to anon, authenticated;
grant execute on function public.rpt_quarterly(int, int) to anon, authenticated;
grant execute on function public.rpt_weekly_digest(date) to anon, authenticated;
grant execute on function public.rpt_complaints_kpi(date, date, text) to anon, authenticated;
