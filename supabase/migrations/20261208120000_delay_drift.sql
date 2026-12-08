-- ETA mai bune la orele de vârf, din trecerile reale prin stații (fără date externe).
--
-- Constatare (8 dec 2026, dimineața 07–10): autobuzele continuă să piardă timp pe traseu, deci „ora din orar +
-- întârzierea de acum” prezicea sosirile la 10–20 min distanță cu ~2 min prea devreme (eroare mediană 132 s).
-- Corecția: cât crește întârzierea, în medie, pe minut de mers din orar – pe tip de zi, oră și linie
-- (pe oră pentru toate liniile, dacă linia are prea puține date). Pe datele de dimineață: 132 s → 101 s mediană,
-- p90 399 s → 304 s. Se recalculează în fiecare noapte din ultimele 21 de zile.

create table if not exists public.delay_drift (
  day_type   text    not null,            -- 'lucru' | 'weekend'
  hour       integer not null,            -- ora locală a trecerii
  route_id   text    not null default '', -- '' = toate liniile
  rate       real    not null,            -- secunde de întârziere în plus pe minut de mers din orar
  segments   integer not null,
  updated_at timestamptz not null default now(),
  primary key (day_type, hour, route_id)
);
alter table public.delay_drift enable row level security;
create policy "citire publica" on public.delay_drift for select to anon, authenticated using (true);

create or replace function public.refresh_delay_drift()
returns integer
language plpgsql
set search_path = public
as $$
declare n int;
begin
  -- segmente consecutive ale aceleiași curse (raportul sumelor = media ponderată cu timpul din orar)
  create temp table _seg on commit drop as
  select case when extract(isodow from a.service_date) >= 6 then 'weekend' else 'lucru' end as day_type,
         extract(hour from a.actual_at at time zone 'Europe/Bucharest')::int as hour,
         a.route_id,
         (b.delay_s - a.delay_s)::real as growth,
         extract(epoch from b.scheduled_at - a.scheduled_at)::real / 60 as sched_min
    from stop_passages a
    join lateral (select * from stop_passages b
                   where b.service_date = a.service_date and b.trip_id = a.trip_id and b.stop_sequence > a.stop_sequence
                   order by b.stop_sequence limit 1) b on true
   where a.service_date > current_date - 21
     and a.gps_gap_s <= 60 and b.gps_gap_s <= 60
     and b.scheduled_at > a.scheduled_at
     and abs(b.delay_s - a.delay_s) < 600;                 -- salturi absurde (cursă greșit potrivită) nu intră

  delete from delay_drift;
  insert into delay_drift (day_type, hour, route_id, rate, segments)
  select day_type, hour, '', greatest(-20, least(40, sum(growth) / nullif(sum(sched_min), 0))), count(*)
    from _seg group by 1, 2 having count(*) >= 50;
  insert into delay_drift (day_type, hour, route_id, rate, segments)
  select day_type, hour, route_id, greatest(-20, least(40, sum(growth) / nullif(sum(sched_min), 0))), count(*)
    from _seg group by 1, 2, 3 having count(*) >= 40;
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function public.refresh_delay_drift() from public, anon, authenticated;
select public.refresh_delay_drift();

-- Rata de creștere a întârzierii pentru o linie, la o oră (linia dacă are date, altfel toate liniile).
create or replace function public.drift_rate(p_route text, p_day date, p_at timestamptz)
returns real
language sql stable
set search_path = public
as $$
  select coalesce(
    (select rate from delay_drift where day_type = case when extract(isodow from p_day) >= 6 then 'weekend' else 'lucru' end
        and hour = extract(hour from p_at at time zone 'Europe/Bucharest')::int and route_id = p_route),
    (select rate from delay_drift where day_type = case when extract(isodow from p_day) >= 6 then 'weekend' else 'lucru' end
        and hour = extract(hour from p_at at time zone 'Europe/Bucharest')::int and route_id = ''),
    0)
$$;
grant execute on function public.drift_rate(text, date, timestamptz) to anon, authenticated;

-- Sosirile: + corecția de vârf (doar dincolo de primele 3 minute de mers – pe termen scurt întârzierea de acum e cea mai bună)
create or replace function public.stop_arrivals(
  p_stop_id text default null,
  p_platform_id text default null,
  p_horizon_min integer default 90,
  p_limit integer default 12
)
returns table (
  route_id text, route_short_name text, route_color text, route_text_color text, headsign text,
  trip_id text, vehicle_id text, platform_id text, stop_id text,
  arrival_at timestamptz, minutes integer, source text, delay_s integer, distance_m integer, scheduled_at timestamptz
)
language sql stable
set search_path = public
as $$
  with target as (
    select coalesce(p_stop_id, (select sp.stop_id from stop_platforms sp where sp.platform_id = p_platform_id)) as stop_id
  ),
  svc as (select * from active_service_days()),
  cand as (
    select st.trip_id, st.stop_id, st.arrival_sec, st.along_m, t.route_id, t.shape_id, t.headsign, s.day, s.base,
           platform_for(st.stop_id, t.shape_id, t.route_id) as platform_id
      from gtfs_stop_times st
      join target on target.stop_id = st.stop_id
      join gtfs_trips t on t.trip_id = st.trip_id
      join svc s on s.service_id = t.service_id
     where not st.is_last                     -- la capăt de linie nu se urcă
  ),
  live as (
    select c.*, vp.vehicle_id, vp.along_m as v_along, vp.delay_s,
           -- devreme la capăt: autobuzul așteaptă ora de plecare; pe traseu limităm avansul la 2 min
           case when vp.along_m < (select min(x.along_m) from gtfs_stop_times x where x.trip_id = c.trip_id) + 40
                then greatest(vp.delay_s, 0) else greatest(vp.delay_s, -120) end
           -- cât mai crește întârzierea până la stație, la ora asta (din trecerile reale)
           + drift_rate(c.route_id, c.day, now()) * greatest(0, (c.arrival_sec - coalesce(vp.sched_sec, c.arrival_sec)) / 60.0 - 3) as eff_delay
      from cand c
      join vehicle_progress vp on vp.trip_id = c.trip_id and vp.service_date = c.day
     where vp.gps_ts > now() - interval '3 minutes'
       and c.along_m > vp.along_m - 15       -- stația nu a fost depășită
  ),
  res as (
    select l.route_id, l.headsign, l.trip_id, l.vehicle_id, l.platform_id, l.stop_id,
           greatest(now(), l.base + make_interval(secs => l.arrival_sec + l.eff_delay)) as arrival_at,
           'gps'::text as source, l.delay_s, round(l.along_m - l.v_along)::int as distance_m,
           l.base + make_interval(secs => l.arrival_sec) as scheduled_at
      from live l
    union all
    select c.route_id, c.headsign, c.trip_id, null, c.platform_id, c.stop_id,
           c.base + make_interval(secs => c.arrival_sec), 'orar', null, null,
           c.base + make_interval(secs => c.arrival_sec)
      from cand c
     where c.base + make_interval(secs => c.arrival_sec) between now() - interval '1 minute' and now() + make_interval(mins => p_horizon_min)
       and not exists (select 1 from vehicle_progress vp where vp.trip_id = c.trip_id and vp.service_date = c.day
                        and vp.gps_ts > now() - interval '3 minutes')
  )
  select r.route_id, rs.short_name, rs.display_color, rs.display_text_color, r.headsign,
         r.trip_id, r.vehicle_id, r.platform_id, r.stop_id,
         r.arrival_at, greatest(0, floor(extract(epoch from r.arrival_at - now()) / 60))::int,
         r.source, r.delay_s, r.distance_m, r.scheduled_at
    from res r
    left join routes_styled rs on rs.route_id = r.route_id
   where (p_platform_id is null or r.platform_id = p_platform_id)
     and r.arrival_at <= now() + make_interval(mins => p_horizon_min)
   order by r.arrival_at
   limit p_limit
$$;
grant execute on function public.stop_arrivals(text, text, integer, integer) to anon, authenticated;

-- Recalculare nocturnă, după curățenie
select cron.schedule('tgm-delay-drift', '15 1 * * *', 'select public.refresh_delay_drift();');
