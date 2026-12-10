-- Analiza traseului și orarul propus (10 dec 2026)
--
-- Întrebarea de business: pe liniile care întârzie, UNDE pe traseu se pierde timpul și CE orar ar fi realist?
-- Ce facem:
--   * pentru fiecare linie și sens luăm varianta principală de traseu (cea cu cele mai multe curse în orar);
--   * cursele se împart pe intervale orare după ora de plecare din capăt (orarul se construiește tot așa);
--   * pe fiecare segment (stație → stația următoare) măsurăm cât adaugă autobuzul la întârziere: tipic (mediana);
--   * orarul propus = orele de acum + ce se adaugă tipic până la fiecare stație, rotunjit la minut;
--     plecarea din capăt nu se schimbă (frecvența rămâne aceeași), un segment nu scade sub 30 s,
--     un segment cu sub 8 observații nu se modifică;
--   * efectul se estimează onest: pentru fiecare zi, orarul se calculează din CELELALTE zile și se verifică pe ea
--     (validare „lasă o zi deoparte”). Cu o singură zi de date nu se poate și spunem asta.
-- Ce NU facem: nu propunem alt traseu pe străzi. Pentru asta trebuie date despre călători (validări pe stații)
-- și verificare pe teren; din GPS vedem doar unde se pierde timpul.

create or replace function public.rpt_band(p_start_sec int) returns text
language sql immutable set search_path = public as $$
  select case when p_start_sec < 7 * 3600 then '05-07'
              when p_start_sec < 9 * 3600 then '07-09'
              when p_start_sec < 14 * 3600 then '09-14'
              when p_start_sec < 18 * 3600 then '14-18'
              else '18-24' end
$$;

create or replace function public.rpt_band_label(p_band text) returns text
language sql immutable set search_path = public as $$
  select case p_band when '05-07' then 'până la 07:00' when '07-09' then '07:00–09:00, vârf'
                     when '09-14' then '09:00–14:00' when '14-18' then '14:00–18:00, vârf'
                     else 'după 18:00' end
$$;

create or replace function public.rpt_runtime_core(p_from date, p_to date, p_route text default null, p_day_type text default 'lucru')
returns table(route_id text, direction_id smallint, headsign text, band text, pos int, stop_id text, stop_name text,
              off_s int, seg_s int, n int, med_s int, ok_now int, ok_new int, ok_cv int,
              seg_n int, seg_gain_s int, delta_min int, trips_obs int, trips_pattern int, trips_all int, days_data int)
language sql stable security definer set search_path = public as $$
with st as (
  select (select value from rpt_settings where key = 'max_gap_s')::numeric::int as g,
         (select value from rpt_settings where key = 'early_s')::numeric::int as e,
         (select value from rpt_settings where key = 'late_s')::numeric::int as l
),
days as (
  select x::date as day from generate_series(p_from, p_to, interval '1 day') x
   where rpt_day_type(x::date) = p_day_type
     and not exists (select 1 from rpt_day_quality q where q.service_date = x::date and q.excluded)
),
svc as (select distinct rpt_service_ids(day) as sid from days),
trips as (
  select t.trip_id, t.route_id, t.direction_id, t.headsign, t.start_sec, rpt_band(t.start_sec) as band
    from gtfs_trips t
   where t.service_id in (select sid from svc) and (p_route is null or t.route_id = p_route)
),
stp as (
  select s.trip_id, s.stop_sequence, s.stop_id, s.departure_sec,
         (row_number() over (partition by s.trip_id order by s.stop_sequence))::int as pos
    from gtfs_stop_times s where s.trip_id in (select trip_id from trips)
),
pat as (select trip_id, string_agg(stop_id, '>' order by pos) as pattern from stp group by trip_id),
pc as (
  select t.route_id, t.direction_id, p.pattern, count(*)::int as n, min(t.headsign) as headsign
    from trips t join pat p using (trip_id) group by 1, 2, 3
),
main as (
  select distinct on (route_id, direction_id) route_id, direction_id, pattern, headsign,
         (sum(n) over (partition by route_id, direction_id))::int as n_all
    from pc order by route_id, direction_id, n desc, pattern
),
mt as (
  select t.* from trips t join pat p using (trip_id)
    join main m on m.route_id = t.route_id and m.direction_id = t.direction_id and m.pattern = p.pattern
),
sto as (
  select t.route_id, t.direction_id, t.band, s.pos, min(s.stop_id) as stop_id,
         (percentile_disc(0.5) within group (order by s.departure_sec - t.start_sec))::int as off_s
    from mt t join stp s using (trip_id) group by 1, 2, 3, 4
),
sto2 as (
  select o.*, coalesce(lead(o.off_s) over w - o.off_s, 0) as seg_s
    from sto o window w as (partition by o.route_id, o.direction_id, o.band order by o.pos)
),
obs as (
  select distinct on (sp.service_date, sp.trip_id, s.pos)
         sp.service_date, sp.trip_id, t.route_id, t.direction_id, t.band, s.pos, sp.delay_s
    from stop_passages sp
    join mt t on t.trip_id = sp.trip_id
    join stp s on s.trip_id = sp.trip_id and s.stop_sequence = sp.stop_sequence
    cross join st
   where sp.service_date in (select day from days) and sp.gps_gap_s <= st.g
   order by sp.service_date, sp.trip_id, s.pos, (sp.kind = 'plecare') desc
),
ddays as (select distinct service_date as day from obs),
seg as (
  select a.service_date, a.route_id, a.direction_id, a.band, a.pos, (b.delay_s - a.delay_s) as gain
    from obs a join obs b on b.service_date = a.service_date and b.trip_id = a.trip_id and b.pos = a.pos + 1
),
segm as (
  select s.route_id, s.direction_id, s.band, s.pos, count(*)::int as n,
         percentile_cont(0.5) within group (order by s.gain) as g
    from seg s group by 1, 2, 3, 4
),
segcv as (
  select d.day as hold, s.route_id, s.direction_id, s.band, s.pos, count(*)::int as n,
         percentile_cont(0.5) within group (order by s.gain) as g
    from ddays d join seg s on s.service_date <> d.day group by 1, 2, 3, 4, 5
),
dl as (
  select o.route_id, o.direction_id, o.band, o.pos,
         round(coalesce(sum(case when m.n >= 8 then greatest(m.g, 30 - o.seg_s) else 0 end) over w, 0) / 60.0)::int as delta_min
    from sto2 o
    left join segm m on m.route_id = o.route_id and m.direction_id = o.direction_id and m.band = o.band and m.pos = o.pos
  window w as (partition by o.route_id, o.direction_id, o.band order by o.pos rows between unbounded preceding and 1 preceding)
),
dlcv as (
  select d.day as hold, o.route_id, o.direction_id, o.band, o.pos,
         round(coalesce(sum(case when m.n >= 8 then greatest(m.g, 30 - o.seg_s) else 0 end) over w, 0) / 60.0)::int as delta_min
    from ddays d cross join sto2 o
    left join segcv m on m.hold = d.day and m.route_id = o.route_id and m.direction_id = o.direction_id
                     and m.band = o.band and m.pos = o.pos
  window w as (partition by d.day, o.route_id, o.direction_id, o.band order by o.pos rows between unbounded preceding and 1 preceding)
),
ev as (
  select o.route_id, o.direction_id, o.band, o.pos, count(*)::int as n,
         (count(*) filter (where o.delay_s between -st.e and st.l))::int as ok_now,
         (count(*) filter (where o.delay_s - d.delta_min * 60 between -st.e and st.l))::int as ok_new,
         (count(*) filter (where o.delay_s - coalesce(c.delta_min, 0) * 60 between -st.e and st.l))::int as ok_cv,
         (percentile_cont(0.5) within group (order by o.delay_s))::int as med_s
    from obs o cross join st
    join dl d on d.route_id = o.route_id and d.direction_id = o.direction_id and d.band = o.band and d.pos = o.pos
    left join dlcv c on c.hold = o.service_date and c.route_id = o.route_id and c.direction_id = o.direction_id
                    and c.band = o.band and c.pos = o.pos
   group by 1, 2, 3, 4
),
tob as (select route_id, direction_id, band, count(distinct (service_date, trip_id))::int as n from obs group by 1, 2, 3),
tpt as (select route_id, direction_id, band, count(*)::int as n from mt group by 1, 2, 3),
nd as (select count(*)::int as n from ddays)
select o.route_id, o.direction_id, m.headsign, o.band, o.pos, o.stop_id, gs.name, o.off_s, o.seg_s,
       coalesce(e.n, 0), e.med_s, coalesce(e.ok_now, 0), coalesce(e.ok_new, 0), coalesce(e.ok_cv, 0),
       coalesce(sm.n, 0), round(sm.g)::int, d.delta_min,
       coalesce(tb.n, 0), coalesce(tp.n, 0), m.n_all, nd.n
  from sto2 o
  join main m on m.route_id = o.route_id and m.direction_id = o.direction_id
  join dl d on d.route_id = o.route_id and d.direction_id = o.direction_id and d.band = o.band and d.pos = o.pos
  left join ev e on e.route_id = o.route_id and e.direction_id = o.direction_id and e.band = o.band and e.pos = o.pos
  left join segm sm on sm.route_id = o.route_id and sm.direction_id = o.direction_id and sm.band = o.band and sm.pos = o.pos
  left join gtfs_stops gs on gs.stop_id = o.stop_id
  left join tob tb on tb.route_id = o.route_id and tb.direction_id = o.direction_id and tb.band = o.band
  left join tpt tp on tp.route_id = o.route_id and tp.direction_id = o.direction_id and tp.band = o.band
  cross join nd
$$;

revoke all on function public.rpt_runtime_core(date, date, text, text) from public, anon, authenticated;
-- CTE-urile nu au statistici; fără asta planificatorul alege bucle imbricate (60k × 60k) și durează > 25 s.
alter function public.rpt_runtime_core(date, date, text, text) set enable_nestloop = off;

-- Analiza unei linii: pe sens și pe interval orar, stație cu stație.
create or replace function public.route_diagnosis(p_route text, p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_to date := coalesce(p_to, (now() at time zone 'Europe/Bucharest')::date);
  v_from date := coalesce(p_from, v_to - 27);
  r jsonb;
begin
  if v_to - v_from > 41 then v_from := v_to - 41; end if;  -- cel mult 6 săptămâni de treceri brute
  with c as (select * from rpt_runtime_core(v_from, v_to, p_route)),
  b as (
    select c.direction_id, c.band,
           jsonb_build_object(
             'band', c.band, 'label', rpt_band_label(c.band),
             'trips_obs', max(c.trips_obs), 'trips_pattern', max(c.trips_pattern),
             'n', sum(c.n), 'ok_now', sum(c.ok_now), 'ok_new', sum(c.ok_new), 'ok_cv', sum(c.ok_cv),
             'dur_now_s', max(c.off_s), 'delta_end_min', (array_agg(c.delta_min order by c.pos desc))[1],
             'stops', jsonb_agg(jsonb_build_object(
                'pos', c.pos, 'stop_id', c.stop_id, 'name', c.stop_name, 'off_s', c.off_s, 'seg_s', c.seg_s,
                'n', c.n, 'med_s', c.med_s, 'ok_now', c.ok_now, 'ok_new', c.ok_new, 'ok_cv', c.ok_cv,
                'delta_min', c.delta_min, 'seg_n', c.seg_n, 'seg_gain_s', c.seg_gain_s) order by c.pos)) as j
      from c group by c.direction_id, c.band
  ),
  d as (
    select c.direction_id, min(c.headsign) as headsign, max(c.trips_all) as trips_all,
           (select sum((bb.j ->> 'trips_pattern')::int) from b bb where bb.direction_id = c.direction_id) as trips_pattern,
           (select jsonb_agg(bb.j order by bb.band) from b bb where bb.direction_id = c.direction_id) as bands
      from c group by c.direction_id
  )
  select jsonb_build_object(
           'route', (select jsonb_build_object('id', gr.route_id, 'name', gr.short_name, 'long_name', gr.long_name, 'color', gr.color)
                       from gtfs_routes gr where gr.route_id = p_route),
           'from', v_from, 'to', v_to,
           'days_data', coalesce((select max(days_data) from c), 0),
           'early_s', (select value from rpt_settings where key = 'early_s')::numeric::int,
           'late_s', (select value from rpt_settings where key = 'late_s')::numeric::int,
           'directions', coalesce((select jsonb_agg(jsonb_build_object(
               'direction_id', d.direction_id, 'headsign', d.headsign, 'trips_all', d.trips_all,
               'trips_pattern', d.trips_pattern, 'bands', d.bands) order by d.direction_id) from d), '[]'::jsonb))
    into r;
  return r;
end $$;

-- Unde ajută primul un orar ajustat: linii, sensuri și intervale, după câte plecări în plus ar fi la timp pe zi
-- (estimat pe zile nevăzute). Doar combinații cu cel puțin 150 de plecări observate.
create or replace function public.timetable_opportunities(p_from date default null, p_to date default null, p_limit int default 8)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_to date := coalesce(p_to, (now() at time zone 'Europe/Bucharest')::date);
  v_from date := coalesce(p_from, v_to - 27);
  r jsonb;
begin
  if v_to - v_from > 41 then v_from := v_to - 41; end if;
  with c as (select * from rpt_runtime_core(v_from, v_to, null)),
  g as (
    select c.route_id, c.direction_id, min(c.headsign) as headsign, c.band,
           sum(c.n)::int as n, sum(c.ok_now)::int as ok_now, sum(c.ok_cv)::int as ok_cv,
           max(c.off_s) as dur_now_s, (array_agg(c.delta_min order by c.pos desc))[1] as delta_end_min,
           max(c.days_data) as days
      from c group by c.route_id, c.direction_id, c.band
    having sum(c.n) >= 150
  ),
  top as (
    select g.*, (g.ok_cv - g.ok_now)::numeric / greatest(g.days, 1) as gain_day
      from g where g.ok_cv > g.ok_now and g.days >= 2
     order by g.ok_cv - g.ok_now desc limit p_limit
  )
  select jsonb_build_object(
           'from', v_from, 'to', v_to, 'days_data', coalesce((select max(days) from g), 0),
           'items', coalesce((select jsonb_agg(jsonb_build_object(
               'route_id', t.route_id, 'name', gr.short_name, 'color', gr.color, 'direction_id', t.direction_id,
               'headsign', t.headsign, 'band', t.band, 'label', rpt_band_label(t.band),
               'per_day', round(t.n::numeric / greatest(t.days, 1)),
               'pct_now', round(100.0 * t.ok_now / t.n, 1), 'pct_new', round(100.0 * t.ok_cv / t.n, 1),
               'gain_day', round(t.gain_day), 'dur_now_s', t.dur_now_s, 'delta_end_min', t.delta_end_min)
             order by t.gain_day desc) from top t join gtfs_routes gr on gr.route_id = t.route_id), '[]'::jsonb))
    into r;
  return r;
end $$;

grant execute on function public.route_diagnosis(text, date, date) to anon, authenticated;
grant execute on function public.timetable_opportunities(date, date, int) to anon, authenticated;
