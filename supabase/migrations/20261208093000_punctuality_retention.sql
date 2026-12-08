-- Raportul de punctualitate (din stop_passages) + păstrarea pozițiilor brute doar 3 zile.
--
-- Definiții (ușor de schimbat din parametri):
--   la timp   = între 1 min devreme și 3 min întârziere (−60 … +180 s)
--   devreme   = mai devreme de 1 min    → pentru călător e mai grav decât întârzierea (pierde autobuzul)
--   întârziat = peste 3 min
-- Se folosesc doar trecerile cu citiri GPS apropiate (≤ 60 s între ele), ca ora reală să fie precisă.

create or replace function public.punctuality_report(
  p_from date default ((now() at time zone 'Europe/Bucharest')::date),
  p_to date default ((now() at time zone 'Europe/Bucharest')::date),
  p_early_s integer default 60,
  p_late_s integer default 180
)
returns table (
  route_id text, route_short_name text, route_color text,
  passages integer, trips_observed integer, trips_scheduled integer,
  pct_on_time numeric, pct_early numeric, pct_late numeric,
  median_delay_s integer, p90_delay_s integer, worst_stop text
)
language sql stable
set search_path = public
as $$
  with p as (
    select sp.*, s.name as stop_name
      from stop_passages sp join gtfs_stops s using (stop_id)
     where sp.service_date between p_from and p_to and sp.gps_gap_s <= 60
  ),
  sched as (                       -- câte curse erau programate în perioada aleasă, pe linie
    select t.route_id, count(*)::int as n
      from generate_series(p_from, p_to, interval '1 day') d(day)
      cross join lateral active_service_days((d.day::date + time '12:00') at time zone 'Europe/Bucharest') s
      join gtfs_trips t on t.service_id = s.service_id
     where s.day = d.day::date
     group by t.route_id
  ),
  worst as (                       -- stația cu cea mai mare întârziere mediană (min. 5 treceri)
    select distinct on (route_id) route_id, stop_name
      from (select route_id, stop_name, percentile_cont(0.5) within group (order by delay_s) as med, count(*) as n
              from p group by route_id, stop_name) x
     where n >= 5
     order by route_id, med desc
  )
  select p.route_id, r.short_name, r.display_color,
         count(*)::int, count(distinct (p.service_date, p.trip_id))::int, coalesce(max(sc.n), 0),
         round(100.0 * count(*) filter (where p.delay_s between -p_early_s and p_late_s) / count(*), 1),
         round(100.0 * count(*) filter (where p.delay_s < -p_early_s) / count(*), 1),
         round(100.0 * count(*) filter (where p.delay_s > p_late_s) / count(*), 1),
         round(percentile_cont(0.5) within group (order by p.delay_s))::int,
         round(percentile_cont(0.9) within group (order by p.delay_s))::int,
         max(w.stop_name)
    from p
    left join routes_styled r on r.route_id = p.route_id
    left join sched sc on sc.route_id = p.route_id
    left join worst w on w.route_id = p.route_id
   group by p.route_id, r.short_name, r.display_color, r.sort_order
   order by r.sort_order
$$;

-- Punctualitatea pe ore (pentru grafic: dimineața / vârf / seara)
create or replace function public.punctuality_by_hour(
  p_from date default ((now() at time zone 'Europe/Bucharest')::date),
  p_to date default ((now() at time zone 'Europe/Bucharest')::date),
  p_route_id text default null,
  p_early_s integer default 60,
  p_late_s integer default 180
)
returns table (hour integer, passages integer, pct_on_time numeric, pct_early numeric, pct_late numeric, median_delay_s integer)
language sql stable
set search_path = public
as $$
  select extract(hour from sp.actual_at at time zone 'Europe/Bucharest')::int as hour,
         count(*)::int,
         round(100.0 * count(*) filter (where sp.delay_s between -p_early_s and p_late_s) / count(*), 1),
         round(100.0 * count(*) filter (where sp.delay_s < -p_early_s) / count(*), 1),
         round(100.0 * count(*) filter (where sp.delay_s > p_late_s) / count(*), 1),
         round(percentile_cont(0.5) within group (order by sp.delay_s))::int
    from stop_passages sp
   where sp.service_date between p_from and p_to and sp.gps_gap_s <= 60
     and (p_route_id is null or sp.route_id = p_route_id)
   group by 1
   order by 1
$$;

grant execute on function public.punctuality_report(date, date, integer, integer) to anon, authenticated;
grant execute on function public.punctuality_by_hour(date, date, text, integer, integer) to anon, authenticated;

-- ---------- Curățenie zilnică: pozițiile brute doar 3 zile ----------
-- Rulează la 03:05 ora României (01:05 UTC), înaintea importurilor de noapte, când nu circulă autobuze.
-- Ștergerea în loturi ține tranzacțiile mici; autovacuum refolosește spațiul eliberat.
create or replace function public.cleanup_raw_data(p_keep interval default interval '3 days')
returns integer
language plpgsql
set search_path = public
as $$
declare n int := 0; k int;
begin
  loop
    delete from positions where id in (select id from positions where collected_at < now() - p_keep limit 50000);
    get diagnostics k = row_count;
    n := n + k;
    exit when k = 0;
  end loop;
  delete from collector_runs where ran_at < now() - interval '7 days';
  delete from cron.job_run_details where end_time < now() - interval '2 days';
  return n;
end;
$$;
revoke all on function public.cleanup_raw_data(interval) from public, anon, authenticated;

select cron.alter_job((select jobid from cron.job where jobname = 'tgm-cleanup'),
  schedule := '5 1 * * *', command := 'select public.cleanup_raw_data();');
