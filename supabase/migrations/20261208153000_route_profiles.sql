-- Profilul traseelor din datele noastre (punctul 2 din lista de lucru, 8 dec).
--
-- Pentru fiecare porțiune stație → stație a fiecărui traseu: cât durează de fapt, pe tip de zi și interval orar,
-- și cât stă autobuzul în stație. Baza pentru mișcarea prezisă pe hartă (punctul 3) și ETA din timpi reali (punctul 4).
--
-- Surse:
--   stop_passages (păstrate permanent): ora reală la care autobuzul pleacă din fiecare stație → timpul unei porțiuni
--     = plecare din stația i → plecare din stația i+1 (include oprirea în stația i+1).
--   positions (păstrate 3 zile): cât a stat autobuzul la ≤ 35 m de stație înainte să plece → oprirea în stație.
--     Se salvează în fiecare noapte în stop_dwell_samples, înainte ca pozițiile să fie șterse.
--
-- Puține date (la început, sau la ore rare): valoarea se „trage" spre o estimare de bază – timpul din orar ×
-- raportul real/orar al liniei în acel interval orar (estimare bayesiană simplă, k = 8 observații).

create table if not exists public.stop_dwell_samples (
  service_date date not null,
  trip_id text not null,
  stop_sequence int not null,
  shape_id text not null,
  hour int not null,
  dwell_s real not null,
  primary key (service_date, trip_id, stop_sequence)
);
alter table public.stop_dwell_samples enable row level security;
create policy "citire publica" on public.stop_dwell_samples for select using (true);

create table if not exists public.route_profiles (
  shape_id text not null,
  stop_sequence int not null,          -- porțiunea care se termină la această stație (plecare i-1 → plecare i)
  day_type text not null,              -- lucru / weekend
  band text not null,                  -- 05-06 / 07-09 / 10-14 / 15-18 / 19-23
  sched_s real not null,               -- timpul din orar al porțiunii
  run_s real not null,                 -- timpul estimat (plecare → plecare), cu oprirea inclusă
  dwell_s real,                        -- oprirea estimată în stația de la capătul porțiunii
  n int not null,                      -- observații directe pentru porțiunea asta, în intervalul ăsta
  source text not null,                -- date (n ≥ 8) / amestec (1–7) / estimare (0: orar × raportul liniei)
  updated_at timestamptz not null default now(),
  primary key (shape_id, stop_sequence, day_type, band)
);
alter table public.route_profiles enable row level security;
create policy "citire publica" on public.route_profiles for select using (true);

create or replace function public.time_band(p_ts timestamptz) returns text language sql stable as $$
  select case
    when h < 7 then '05-06' when h < 10 then '07-09' when h < 15 then '10-14' when h < 19 then '15-18' else '19-23' end
  from (select extract(hour from p_ts at time zone 'Europe/Bucharest')::int as h) x
$$;

create or replace function public.day_type(p_day date) returns text language sql immutable as $$
  select case when extract(isodow from p_day) >= 6 then 'weekend' else 'lucru' end
$$;

-- Opririle în stații din pozițiile brute ale unei zile (rulat noaptea pentru ziua precedentă).
create or replace function public.collect_dwell_samples(p_day date)
 returns integer language plpgsql set search_path to 'public', 'extensions' as $$
declare n int;
begin
  insert into stop_dwell_samples (service_date, trip_id, stop_sequence, shape_id, hour, dwell_s)
  select sp.service_date, sp.trip_id, sp.stop_sequence, t.shape_id,
         extract(hour from sp.actual_at at time zone 'Europe/Bucharest')::int,
         -- de la prima poziție la ≤ 35 m de stație până la plecare, minus ~6 s de apropiere/plecare
         greatest(0, extract(epoch from sp.actual_at - near.first_ts) - 6)
    from stop_passages sp
    join gtfs_trips t on t.trip_id = sp.trip_id
    join gtfs_stops s on s.stop_id = sp.stop_id
    cross join lateral (
      select min(p.gps_ts) as first_ts, count(*) as pts
        from positions p
       where p.vehicle_id = sp.vehicle_id
         and p.gps_ts between sp.actual_at - interval '4 minutes' and sp.actual_at
         and ST_DistanceSphere(ST_MakePoint(p.lon, p.lat),
               ST_MakePoint(coalesce(pl.lon, s.lon), coalesce(pl.lat, s.lat))) <= 35
    ) near
    left join stop_platforms pl on pl.platform_id = sp.platform_id
   where sp.service_date = p_day
     and sp.kind = 'plecare'
     and sp.gps_gap_s <= 30                -- avem poziții dese în jurul stației
     and near.pts >= 1
     and near.first_ts is not null
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.refresh_route_profiles(p_days int default 28)
 returns integer language plpgsql set search_path to 'public', 'extensions' as $$
declare n int;
begin
  -- 1) porțiuni observate: plecare din i-1 → plecare din i, aceeași cursă, GPS des
  create temp table _seg on commit drop as
  select t.shape_id, b.stop_sequence, day_type(a.service_date) as day_type, time_band(a.actual_at) as band,
         t.route_id,
         extract(epoch from b.actual_at - a.actual_at)::real as run_s,
         extract(epoch from b.scheduled_at - a.scheduled_at)::real as sched_s
    from stop_passages a
    join stop_passages b on b.service_date = a.service_date and b.trip_id = a.trip_id and b.stop_sequence = a.stop_sequence + 1
    join gtfs_trips t on t.trip_id = a.trip_id
   where a.service_date > current_date - p_days
     and a.kind = 'plecare'
     and a.gps_gap_s <= 60 and b.gps_gap_s <= 60
     and b.actual_at > a.actual_at
     and extract(epoch from b.actual_at - a.actual_at) < 1800;

  -- 2) raportul real / orar al fiecărei linii pe tip de zi și interval (pentru porțiunile cu puține date)
  create temp table _ratio on commit drop as
  select route_id, day_type, band,
         percentile_cont(0.5) within group (order by run_s / sched_s) as r, count(*) as n
    from _seg where sched_s >= 20 group by 1, 2, 3;
  create temp table _ratio_all on commit drop as
  select day_type, band, percentile_cont(0.5) within group (order by run_s / sched_s) as r
    from _seg where sched_s >= 20 group by 1, 2;

  -- 3) toate porțiunile din orar × toate combinațiile zi/interval
  create temp table _all on commit drop as
  with seq as (
    select distinct on (t.shape_id, st.stop_sequence) t.shape_id, t.route_id, st.stop_sequence,
           st.arrival_sec - lag(st.arrival_sec) over (partition by st.trip_id order by st.stop_sequence) as sched_s
      from gtfs_stop_times st join gtfs_trips t on t.trip_id = st.trip_id
     order by t.shape_id, st.stop_sequence
  )
  select seq.shape_id, seq.route_id, seq.stop_sequence, greatest(seq.sched_s, 1)::real as sched_s, d.day_type, b.band
    from seq
    cross join (values ('lucru'), ('weekend')) d(day_type)
    cross join (values ('05-06'), ('07-09'), ('10-14'), ('15-18'), ('19-23')) b(band)
   where seq.sched_s is not null;

  create temp table _obs on commit drop as
  select shape_id, stop_sequence, day_type, band, count(*)::int as n,
         percentile_cont(0.5) within group (order by run_s)::real as med
    from _seg group by 1, 2, 3, 4;
  create temp table _dwell on commit drop as
  select shape_id, stop_sequence, percentile_cont(0.5) within group (order by dwell_s)::real as dwell_s
    from stop_dwell_samples where service_date > current_date - p_days
   group by 1, 2 having count(*) >= 3;

  delete from route_profiles;
  insert into route_profiles (shape_id, stop_sequence, day_type, band, sched_s, run_s, dwell_s, n, source)
  select a.shape_id, a.stop_sequence, a.day_type, a.band, a.sched_s,
         case when o.n is null then prior.v else (o.n * o.med + 8 * prior.v) / (o.n + 8) end,
         dw.dwell_s,
         coalesce(o.n, 0),
         case when coalesce(o.n, 0) >= 8 then 'date' when coalesce(o.n, 0) > 0 then 'amestec' else 'estimare' end
    from _all a
    left join _obs o using (shape_id, stop_sequence, day_type, band)
    left join _ratio r on r.route_id = a.route_id and r.day_type = a.day_type and r.band = a.band and r.n >= 30
    left join _ratio_all ra on ra.day_type = a.day_type and ra.band = a.band
    left join _dwell dw on dw.shape_id = a.shape_id and dw.stop_sequence = a.stop_sequence
    cross join lateral (select (a.sched_s * least(2.5, greatest(0.5, coalesce(r.r, ra.r, 1))))::real as v) prior;
  get diagnostics n = row_count;
  return n;
end $$;

-- noaptea: opririle de ieri (înainte să fie șterse pozițiile), apoi profilul
select cron.schedule('tgm-route-profiles', '20 1 * * *',
  $$select public.collect_dwell_samples(((now() at time zone 'Europe/Bucharest')::date - 1)); select public.refresh_route_profiles();$$);
