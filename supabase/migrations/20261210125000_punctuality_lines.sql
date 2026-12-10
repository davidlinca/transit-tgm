-- Pagina Punctualitate, tabelul pe linii: pentru „Azi” comparăm cu cursele programate PÂNĂ ACUM.
-- punctuality_report împarte la toate cursele zilei, așa că la prânz o linie apărea cu „46% curse văzute prin GPS”
-- deși le văzusem pe aproape toate cele plecate. Aceleași praguri ca în rapoarte (rpt_settings).

create or replace function public.punctuality_lines(p_from date, p_to date, p_until time default null)
returns table (route_id text, route_short_name text, route_color text,
               passages int, on_time int, early int, late int,
               pct_on_time numeric, pct_early numeric, pct_late numeric,
               median_delay_s int, p90_delay_s int, trips_observed int, trips_scheduled int, worst_stop text)
language sql stable security definer set search_path = public as $$
  with s as (
    select rpt_setting('early_s')::int as e, rpt_setting('late_s')::int as l, rpt_setting('max_gap_s')::int as g,
           case when p_until is null then null else extract(epoch from p_until)::int end as u
  ),
  p as (
    select sp.route_id, sp.delay_s, st.name as stop_name
      from stop_passages sp
      join gtfs_stops st on st.stop_id = sp.stop_id
      cross join s
     where sp.service_date between p_from and p_to and sp.gps_gap_s <= s.g
       and (s.u is null or extract(epoch from (sp.actual_at at time zone 'Europe/Bucharest') - sp.service_date::timestamp) <= s.u)
  ),
  sched as (
    select t.route_id, count(*)::int as n
      from generate_series(p_from, p_to, interval '1 day') d(day)
      cross join s
      join gtfs_trips t on t.service_id in (select rpt_service_ids(d.day::date))
     where s.u is null or t.start_sec <= s.u
     group by t.route_id
  ),
  obs as (
    select sp.route_id, count(distinct (sp.service_date, sp.trip_id))::int as n
      from stop_passages sp
      join gtfs_trips t on t.trip_id = sp.trip_id
      cross join s
     where sp.service_date between p_from and p_to and (s.u is null or t.start_sec <= s.u)
     group by sp.route_id
  ),
  worst as (
    select distinct on (route_id) route_id, stop_name
      from (select route_id, stop_name, percentile_cont(0.5) within group (order by delay_s) as med, count(*) as n
              from p group by 1, 2) x
     where n >= 5
     order by route_id, med desc
  )
  select p.route_id, r.short_name, r.display_color,
         count(*)::int,
         count(*) filter (where p.delay_s between -s.e and s.l)::int,
         count(*) filter (where p.delay_s < -s.e)::int,
         count(*) filter (where p.delay_s > s.l)::int,
         round(100.0 * count(*) filter (where p.delay_s between -s.e and s.l) / count(*), 1),
         round(100.0 * count(*) filter (where p.delay_s < -s.e) / count(*), 1),
         round(100.0 * count(*) filter (where p.delay_s > s.l) / count(*), 1),
         round(percentile_cont(0.5) within group (order by p.delay_s))::int,
         round(percentile_cont(0.9) within group (order by p.delay_s))::int,
         coalesce(max(o.n), 0), coalesce(max(sc.n), 0), max(w.stop_name)
    from p
    cross join s
    left join routes_styled r on r.route_id = p.route_id
    left join sched sc on sc.route_id = p.route_id
    left join obs o on o.route_id = p.route_id
    left join worst w on w.route_id = p.route_id
   group by p.route_id, r.short_name, r.display_color, r.sort_order
   order by r.sort_order
$$;
revoke all on function public.punctuality_lines(date, date, time) from public;
grant execute on function public.punctuality_lines(date, date, time) to anon, authenticated;
