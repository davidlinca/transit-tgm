-- Verificarea zilnică a calității (punctul 6, 8 dec).
--
-- În fiecare noapte (03:50 RO, după testul ETA) se măsoară ziua precedentă și se salvează în quality_daily:
--   flota        – autobuze în cursă, poziții primite
--   gps          – intervalul dintre poziții (median, p95), % pauze > 60 s, câte pauze > 80 s
--   feed         – % poziții cu o cursă din feed care nu mai e în desfășurare (cursa veche rămasă)
--   potrivire    – curse urmărite, stații înregistrate din cele din orar, % curse cu treceri în ordine greșită și
--                  % curse cu treceri de la mai multe autobuze (8 dec: toate cazurile de ordine greșită = cursa
--                  „sărită” de la un autobuz la altul pe aceeași linie, de obicei autobuze apropiate)
--   punctualitate – % la timp (−1 … +3 min), devreme, târziu, întârzierea mediană
--   eta          – eroarea mediană pe orizonturi, din eta_backtests (metoda actuală)
--   colectare    – incidente (oprire, feed blocat, flotă lipsă) și minutele lor
-- Dacă ceva iese din pragurile de mai jos, vine un mesaj pe telefon (aceleași canale ca alerta de colectare).
-- Pagina de punctualitate (web) citește quality_daily + punctuality_report/by_hour.

create table if not exists public.quality_daily (
  day date primary key,
  metrics jsonb not null,
  issues text[] not null default '{}',
  created_at timestamptz not null default now()
);
alter table public.quality_daily enable row level security;
drop policy if exists quality_daily_read on public.quality_daily;
create policy quality_daily_read on public.quality_daily for select to anon, authenticated using (true);
grant select on public.quality_daily to anon, authenticated;

create or replace function public.quality_check_day(p_day date default ((now() at time zone 'Europe/Bucharest')::date - 1),
                                                    p_notify boolean default true)
 returns jsonb
 language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  t0 timestamptz := p_day::timestamp at time zone 'Europe/Bucharest';
  t1 timestamptz := (p_day + 1)::timestamp at time zone 'Europe/Bucharest';
  m jsonb; issues text[] := '{}';
  g jsonb; f jsonb; mt jsonb; pu jsonb; et jsonb; inc jsonb;
begin
  -- GPS: intervale între poziții, doar autobuze în cursă (cu linie)
  with p as (
    select distinct on (vehicle_id, gps_ts) vehicle_id, gps_ts, trip_id
      from positions
     where gps_ts >= t0 and gps_ts < t1 and route_id is not null and route_id <> '0' and route_id not like 'NO\_%'
  ), q as (
    select vehicle_id, trip_id, gps_ts,
           extract(epoch from gps_ts - lag(gps_ts) over (partition by vehicle_id order by gps_ts)) as gap
      from p
  )
  select jsonb_build_object(
           'pozitii', count(*), 'autobuze', count(distinct vehicle_id),
           'interval_median_s', percentile_cont(.5) within group (order by gap) filter (where gap < 1800),
           'interval_p95_s', percentile_cont(.95) within group (order by gap) filter (where gap < 1800),
           'pauze_60s_pct', round(100.0 * count(*) filter (where gap > 60 and gap < 1800) / nullif(count(gap) filter (where gap < 1800), 0), 2),
           'pauze_80s', count(*) filter (where gap > 80 and gap < 1800)),
         jsonb_build_object(
           'cursa_veche_pct', round(100.0 * count(*) filter (where trip_id is not null and not trip_is_current(trip_id, gps_ts))
                                    / nullif(count(*) filter (where trip_id is not null), 0), 1))
    into g, f
    from q;

  -- Potrivire: câte stații din orar au o trecere înregistrată, curse cu ordinea trecerilor greșită
  with sp as (
    select trip_id, stop_sequence, actual_at, vehicle_id from stop_passages where service_date = p_day
  ), tr as (
    select trip_id, count(*) as got,
           bool_or(actual_at < lag_at - interval '30 seconds') as out_of_order,
           count(distinct vehicle_id) > 1 as multi
      from (select sp.*, lag(actual_at) over (partition by trip_id order by stop_sequence) as lag_at from sp) x
     group by trip_id
  ), exp as (
    select tr.trip_id, tr.got, tr.out_of_order, tr.multi, (select count(*) from gtfs_stop_times st where st.trip_id = tr.trip_id) as stops
      from tr
  )
  select jsonb_build_object(
           'curse_urmarite', count(*),
           'statii_inregistrate_pct', round(100.0 * sum(least(got, stops)) / nullif(sum(stops), 0), 1),
           'ordine_gresita_pct', round(100.0 * count(*) filter (where out_of_order) / nullif(count(*), 0), 1),
           'mai_multe_autobuze_pct', round(100.0 * count(*) filter (where multi) / nullif(count(*), 0), 1))
    into mt from exp;

  -- Punctualitate pe toată rețeaua (ponderată cu trecerile)
  select jsonb_build_object(
           'treceri', sum(passages),
           'la_timp_pct', round(sum(pct_on_time * passages) / nullif(sum(passages), 0), 1),
           'devreme_pct', round(sum(pct_early * passages) / nullif(sum(passages), 0), 1),
           'tarziu_pct', round(sum(pct_late * passages) / nullif(sum(passages), 0), 1),
           'intarziere_mediana_s', percentile_cont(.5) within group (order by median_delay_s))
    into pu from punctuality_report(p_day, p_day);

  -- ETA: eroarea mediană a metodei actuale (din testul nocturn)
  select coalesce(jsonb_object_agg(orizont, eroare_mediana_s), '{}'::jsonb) into et
    from eta_backtests where run_date = p_day and metoda = 'actual';

  -- Colectare: incidente începute în ziua respectivă
  select jsonb_build_object('incidente', count(*),
           'minute', round(coalesce(sum(extract(epoch from coalesce(ended_at, least(now(), t1)) - started_at)), 0) / 60))
    into inc from collector_incidents where started_at >= t0 and started_at < t1;

  m := jsonb_build_object('gps', g, 'feed', f, 'potrivire', mt, 'punctualitate', pu, 'eta', et, 'colectare', inc);

  -- Praguri (valori de pe 8 dec: pauze > 60 s ~0,5%, interval median ~13 s)
  if coalesce((g->>'autobuze')::int, 0) < 20 then issues := issues || format('doar %s autobuze în cursă', coalesce(g->>'autobuze', '0')); end if;
  if (g->>'pauze_60s_pct')::numeric > 2 then issues := issues || format('pauze GPS > 60 s: %s%%', g->>'pauze_60s_pct'); end if;
  if (g->>'interval_median_s')::numeric > 20 then issues := issues || format('interval GPS median %s s', g->>'interval_median_s'); end if;
  if (mt->>'statii_inregistrate_pct')::numeric < 85 then issues := issues || format('stații înregistrate doar %s%%', mt->>'statii_inregistrate_pct'); end if;
  if (mt->>'mai_multe_autobuze_pct')::numeric > 8 then issues := issues || format('curse împărțite între autobuze: %s%%', mt->>'mai_multe_autobuze_pct'); end if;
  if (mt->>'ordine_gresita_pct')::numeric > 5 then issues := issues || format('curse cu treceri în ordine greșită: %s%%', mt->>'ordine_gresita_pct'); end if;
  if (et->>'10-20 min')::numeric > 120 then issues := issues || format('eroare ETA 10–20 min: %s s', et->>'10-20 min'); end if;
  if (inc->>'minute')::int > 15 then issues := issues || format('colectarea a avut probleme %s min', inc->>'minute'); end if;

  insert into quality_daily (day, metrics, issues) values (p_day, m, issues)
  on conflict (day) do update set metrics = excluded.metrics, issues = excluded.issues, created_at = now();

  if p_notify and cardinality(issues) > 0 then
    perform notify_phone('Transit TGM – calitate ' || to_char(p_day, 'DD.MM'), array_to_string(issues, ' – '), 3, 'bar_chart');
  end if;
  return m || jsonb_build_object('probleme', issues);
end $$;
revoke all on function public.quality_check_day(date, boolean) from public, anon, authenticated;

select cron.unschedule('tgm-quality') where exists (select 1 from cron.job where jobname = 'tgm-quality');
-- 03:50 ora RO (01:50 UTC iarna), după testul ETA de la 03:40
select cron.schedule('tgm-quality', '50 1 * * *', $$set statement_timeout = '5min'; select public.quality_check_day();$$);
