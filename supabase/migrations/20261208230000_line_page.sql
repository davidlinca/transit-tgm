-- Pagina liniei în aplicația iOS (8 dec, după ecranele Tranzy):
-- routes_overview() – liniile cu capetele lor („Unirii – Plopilor”), pentru lista de linii și căutarea după destinație;
-- line_timetable() – orarul liniei pe sens: plecarea de la capăt și sosirea la celălalt capăt, pe tip de zi
-- (L–V / sâmbătă / duminică, din gtfs_calendar).
create or replace function public.routes_overview()
 returns table(route_id text, short_name text, display_color text, display_text_color text, sort_order integer,
               from_name text, to_name text)
 language sql stable security invoker set search_path to 'public' as $$
  with t as (
    select tr.route_id, tr.direction_id, tr.shape_id, count(*) as n, min(tr.trip_id) as trip_id
      from gtfs_trips tr group by 1, 2, 3
  ), main as (
    select distinct on (route_id) route_id, trip_id from t order by route_id, direction_id, n desc
  ), ends as (
    select m.route_id,
           (select s.name from gtfs_stop_times st join gtfs_stops s on s.stop_id = st.stop_id
             where st.trip_id = m.trip_id order by st.stop_sequence limit 1) as a,
           (select s.name from gtfs_stop_times st join gtfs_stops s on s.stop_id = st.stop_id
             where st.trip_id = m.trip_id order by st.stop_sequence desc limit 1) as b
      from main m
  )
  select r.route_id, r.short_name, r.display_color, r.display_text_color, r.sort_order, e.a, e.b
    from routes_styled r left join ends e on e.route_id = r.route_id
$$;
grant execute on function public.routes_overview() to anon, authenticated;

create or replace function public.line_timetable(p_route_id text, p_direction integer)
 returns table(day_type text, departs text, arrives text, trip_id text)
 language sql stable security invoker set search_path to 'public' as $$
  select case when c.days[6] then 'sam' when c.days[7] then 'dum' else 'lv' end,
         to_char(make_interval(secs => t.start_sec % 86400), 'HH24:MI'),
         to_char(make_interval(secs => t.end_sec % 86400), 'HH24:MI'),
         t.trip_id
    from gtfs_trips t join gtfs_calendar c on c.service_id = t.service_id
   where t.route_id = p_route_id and t.direction_id = p_direction
     and current_date between c.start_date and c.end_date
   order by 1, t.start_sec
$$;
grant execute on function public.line_timetable(text, integer) to anon, authenticated;
