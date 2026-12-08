-- „Treceri prin stații”: linia X, cursa Y, a trecut prin stația Z la ora reală H, față de ora din orar H'.
-- Se calculează live, din progresul autobuzului pe cursă (vehicle_progress): când poziția pe traseu trece
-- de o stație între două citiri GPS, ora reală se interpolează între cele două citiri.
--   - stații intermediare și prima stație: momentul în care autobuzul trece cu 10 m de stație (≈ plecarea),
--     comparat cu ora de plecare din orar;
--   - ultima stație: momentul în care ajunge la 20 m de ea (sosirea), comparat cu ora de sosire.
-- Sunt datele pentru raportul de punctualitate și pentru ETA-uri mai bune. Pozițiile brute se păstrează doar 3 zile.

create table if not exists public.stop_passages (
  service_date  date        not null,
  trip_id       text        not null,
  stop_sequence integer     not null,
  stop_id       text        not null,
  platform_id   text,
  route_id      text        not null,
  direction_id  smallint,
  vehicle_id    text        not null,
  kind          text        not null check (kind in ('plecare', 'sosire')),
  scheduled_at  timestamptz not null,
  actual_at     timestamptz not null,
  delay_s       integer     not null,
  gps_gap_s     integer     not null,          -- timpul dintre cele două citiri GPS (calitatea interpolării)
  match         text,                          -- 'gtfs' (trip_id din feed) | 'inferat'
  created_at    timestamptz not null default now(),
  primary key (service_date, trip_id, stop_sequence)
);
create index if not exists stop_passages_route_idx on public.stop_passages (route_id, service_date);
create index if not exists stop_passages_stop_idx on public.stop_passages (stop_id, actual_at);
create index if not exists stop_passages_actual_idx on public.stop_passages (actual_at);

alter table public.stop_passages enable row level security;
create policy "citire publica" on public.stop_passages for select to anon, authenticated using (true);

-- ---------- Înregistrarea trecerilor dintre două poziții consecutive pe aceeași cursă ----------
create or replace function public.record_passages(
  p_vehicle text, p_trip text, p_day date, p_match text,
  p_prev_along real, p_prev_ts timestamptz, p_along real, p_ts timestamptz
)
returns integer
language plpgsql
set search_path = public
as $$
declare n int;
begin
  -- doar înainte, cu citiri apropiate (o pauză lungă în GPS ar face interpolarea nesigură)
  if p_along <= p_prev_along or p_ts <= p_prev_ts or p_ts - p_prev_ts > interval '4 minutes' then
    return 0;
  end if;
  insert into stop_passages (service_date, trip_id, stop_sequence, stop_id, platform_id, route_id, direction_id, vehicle_id,
                             kind, scheduled_at, actual_at, delay_s, gps_gap_s, match)
  select p_day, st.trip_id, st.stop_sequence, st.stop_id, platform_for(st.stop_id, t.shape_id, t.route_id), t.route_id, t.direction_id, p_vehicle,
         x.kind, x.sched, x.actual, round(extract(epoch from x.actual - x.sched))::int,
         round(extract(epoch from p_ts - p_prev_ts))::int, p_match
    from gtfs_stop_times st
    join gtfs_trips t on t.trip_id = st.trip_id
    cross join lateral (
      select case when st.is_last then st.along_m - 20 else st.along_m + 10 end as thr,
             case when st.is_last then 'sosire' else 'plecare' end as kind,
             (p_day::timestamp at time zone 'Europe/Bucharest') + make_interval(secs => case when st.is_last then st.arrival_sec else st.departure_sec end) as sched
    ) th
    cross join lateral (
      select th.kind, th.sched,
             p_prev_ts + (p_ts - p_prev_ts) * ((th.thr - p_prev_along) / (p_along - p_prev_along)) as actual
    ) x
   where st.trip_id = p_trip
     and th.thr > p_prev_along and th.thr <= p_along
  on conflict (service_date, trip_id, stop_sequence) do nothing;
  get diagnostics n = row_count;
  return n;
end;
$$;

-- ---------- Progresul autobuzelor + trecerile (înlocuiește versiunea din eta_cloud) ----------
create or replace function public.refresh_vehicle_progress()
returns integer
language plpgsql
set search_path = public, extensions
as $$
declare
  v record; prev record; best record;
  n int := 0;
  new_along real;
begin
  for v in select * from vehicles_latest vl where vl.gps_ts > now() - interval '3 minutes' loop
    select * into prev from vehicle_progress p where p.vehicle_id = v.vehicle_id;
    -- aceeași citire GPS ca data trecută → nimic nou
    if prev.gps_ts = v.gps_ts then continue; end if;
    select * into best from match_vehicle(v.trip_id, v.route_id, v.route_short_name, v.lon, v.lat, v.speed, v.bearing, v.gps_ts,
                                          prev.trip_id, prev.shape_id, prev.along_m, prev.gps_ts);
    if best.trip_id is null then
      delete from vehicle_progress where vehicle_id = v.vehicle_id;
      continue;
    end if;

    new_along := best.along;
    -- nu mergem înapoi din cauza zgomotului GPS (< 200 m) pe aceeași cursă
    if prev.trip_id = best.trip_id and new_along < prev.along_m and prev.along_m - new_along < 200 then
      new_along := prev.along_m;
    end if;

    if prev.trip_id = best.trip_id and prev.service_date = best.day then
      perform record_passages(v.vehicle_id, best.trip_id, best.day, best.match, prev.along_m, prev.gps_ts, new_along, v.gps_ts);
    end if;

    insert into vehicle_progress as p (vehicle_id, trip_id, shape_id, route_id, service_date, along_m, delay_s, sched_sec, dist_m, match, gps_ts, updated_at)
    values (v.vehicle_id, best.trip_id, best.shape_id, best.route_id, best.day, new_along, round(best.delay), round(best.sched), best.dist, best.match, v.gps_ts, now())
    on conflict (vehicle_id) do update set
      trip_id = excluded.trip_id, shape_id = excluded.shape_id, route_id = excluded.route_id, service_date = excluded.service_date,
      along_m = excluded.along_m, delay_s = excluded.delay_s, sched_sec = excluded.sched_sec, dist_m = excluded.dist_m,
      match = excluded.match, gps_ts = excluded.gps_ts, updated_at = now();
    n := n + 1;
  end loop;

  delete from vehicle_progress where gps_ts < now() - interval '5 minutes';
  return n;
end;
$$;

-- ---------- Reconstituire din istoric (pozițiile brute din ultimele zile) ----------
-- Rejoacă pozițiile în ordine, cu aceeași logică ca live. Se rulează pe ferestre scurte (ex. 30 min).
create or replace function public.backfill_passages(p_from timestamptz, p_to timestamptz)
returns integer
language plpgsql
set search_path = public, extensions
as $$
declare
  p record; prev record; best record;
  n int := 0; a real;
begin
  create temp table if not exists _bf_state (vehicle_id text primary key, trip_id text, shape_id text, day date, along real, gps_ts timestamptz) on commit drop;
  for p in select distinct on (vehicle_id, gps_ts) * from positions
            where gps_ts >= p_from and gps_ts < p_to
              and coalesce(route_short_name, '') not in ('', '0', 'NO_', '999')
            order by vehicle_id, gps_ts loop
    select * into prev from _bf_state s where s.vehicle_id = p.vehicle_id;
    select * into best from match_vehicle(p.trip_id, p.route_id, p.route_short_name, p.lon, p.lat, p.speed, p.bearing, p.gps_ts,
                                          prev.trip_id, prev.shape_id, prev.along, prev.gps_ts);
    if best.trip_id is null then continue; end if;
    a := best.along;
    if prev.trip_id = best.trip_id and a < prev.along and prev.along - a < 200 then a := prev.along; end if;
    if prev.trip_id = best.trip_id and prev.day = best.day then
      n := n + record_passages(p.vehicle_id, best.trip_id, best.day, best.match, prev.along, prev.gps_ts, a, p.gps_ts);
    end if;
    insert into _bf_state values (p.vehicle_id, best.trip_id, best.shape_id, best.day, a, p.gps_ts)
      on conflict (vehicle_id) do update set trip_id = excluded.trip_id, shape_id = excluded.shape_id, day = excluded.day,
                                            along = excluded.along, gps_ts = excluded.gps_ts;
  end loop;
  return n;
end;
$$;

revoke all on function public.record_passages(text, text, date, text, real, timestamptz, real, timestamptz) from public, anon, authenticated;
revoke all on function public.backfill_passages(timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.refresh_vehicle_progress() from public, anon, authenticated;
