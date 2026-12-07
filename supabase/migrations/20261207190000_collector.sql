-- Transit TGM – colectorul din cloud (Supabase, proiect „transit-tgm”, eu-central-1).
-- Aplicat deja pe proiect; fișierul e păstrat ca documentație și pentru recrearea proiectului.

create extension if not exists pg_cron;
create extension if not exists pg_net schema extensions;

-- Istoricul pozițiilor (baza pentru rapoartele de punctualitate)
create table public.positions (
  id bigint generated always as identity primary key,
  vehicle_id text not null,
  route_id text,
  route_short_name text,
  trip_id text,
  shape_id text,
  direction_id smallint,
  lat double precision not null,
  lon double precision not null,
  speed real,
  bearing real,
  gps_ts timestamptz not null,
  collected_at timestamptz not null default now(),
  unique (vehicle_id, gps_ts)
);
create index positions_trip_ts_idx on public.positions (trip_id, gps_ts);
create index positions_collected_idx on public.positions (collected_at);
create index positions_route_ts_idx on public.positions (route_id, gps_ts);

-- Ultima stare a fiecărui vehicul
create table public.vehicles_latest (
  vehicle_id text primary key,
  route_id text,
  route_short_name text,
  trip_id text,
  shape_id text,
  direction_id smallint,
  headsign text,
  trip_start_time text,
  lat double precision not null,
  lon double precision not null,
  speed real,
  bearing real,
  gps_ts timestamptz not null,
  updated_at timestamptz not null default now()
);

-- Jurnalul colectorului
create table public.collector_runs (
  id bigint generated always as identity primary key,
  ran_at timestamptz not null default now(),
  ok boolean not null,
  vehicles int,
  inserted int,
  header_mode text,
  duration_ms int,
  error text
);
create index collector_runs_ran_at_idx on public.collector_runs (ran_at desc);

-- „Polling politicos” impus în baza de date: cel mult o citire la 10 s
create table public.collector_state (
  id smallint primary key default 1 check (id = 1),
  last_claim timestamptz not null default 'epoch'
);
insert into public.collector_state (id) values (1);

alter table public.positions enable row level security;
alter table public.vehicles_latest enable row level security;
alter table public.collector_runs enable row level security;
alter table public.collector_state enable row level security;

create policy "vehicles_latest citire publica" on public.vehicles_latest for select to anon, authenticated using (true);

create or replace function public.claim_collector_slot(min_interval_seconds int default 10)
returns boolean language sql set search_path = public as $$
  with c as (
    update public.collector_state set last_claim = now()
     where id = 1 and last_claim <= now() - make_interval(secs => min_interval_seconds)
    returning 1
  )
  select exists (select 1 from c);
$$;

create or replace function public.ingest_positions(rows jsonb)
returns int language plpgsql set search_path = public as $$
declare n int;
begin
  insert into public.positions (vehicle_id, route_id, route_short_name, trip_id, shape_id, direction_id, lat, lon, speed, bearing, gps_ts)
  select r->>'vehicleId', r->>'routeId', r->>'routeShortName', r->>'tripId', r->>'shapeId',
         nullif(r->>'directionId','')::smallint, (r->>'lat')::float8, (r->>'lon')::float8,
         nullif(r->>'speed','')::real, nullif(r->>'bearing','')::real, (r->>'gpsTimestamp')::timestamptz
    from jsonb_array_elements(rows) r
  on conflict (vehicle_id, gps_ts) do nothing;
  get diagnostics n = row_count;

  insert into public.vehicles_latest as v (vehicle_id, route_id, route_short_name, trip_id, shape_id, direction_id, headsign, trip_start_time, lat, lon, speed, bearing, gps_ts, updated_at)
  select r->>'vehicleId', r->>'routeId', r->>'routeShortName', r->>'tripId', r->>'shapeId',
         nullif(r->>'directionId','')::smallint, r->>'headsign', r->>'tripStartTime',
         (r->>'lat')::float8, (r->>'lon')::float8, nullif(r->>'speed','')::real, nullif(r->>'bearing','')::real,
         (r->>'gpsTimestamp')::timestamptz, now()
    from jsonb_array_elements(rows) r
  on conflict (vehicle_id) do update set
    route_id = excluded.route_id, route_short_name = excluded.route_short_name, trip_id = excluded.trip_id,
    shape_id = excluded.shape_id, direction_id = excluded.direction_id, headsign = excluded.headsign,
    trip_start_time = excluded.trip_start_time, lat = excluded.lat, lon = excluded.lon, speed = excluded.speed,
    bearing = excluded.bearing, gps_ts = excluded.gps_ts, updated_at = now();
  return n;
end;
$$;

revoke execute on function public.claim_collector_slot(int) from public, anon, authenticated;
revoke execute on function public.ingest_positions(jsonb) from public, anon, authenticated;
grant execute on function public.claim_collector_slot(int) to service_role;
grant execute on function public.ingest_positions(jsonb) to service_role;

-- Starea colectorului, publică (doar cifre agregate)
create or replace function public.collector_status()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'last_success_at', (select max(ran_at) from collector_runs where ok),
    'last_error', (select error from collector_runs where not ok and ran_at > now() - interval '10 minutes' order by ran_at desc limit 1),
    'runs_last_hour', (select count(*) from collector_runs where ran_at > now() - interval '1 hour'),
    'errors_last_hour', (select count(*) from collector_runs where ran_at > now() - interval '1 hour' and not ok),
    'vehicles_live', (select count(*) from vehicles_latest where gps_ts > now() - interval '3 minutes'),
    'positions_total', (select count(*) from positions),
    'first_position_at', (select min(collected_at) from positions)
  );
$$;
revoke execute on function public.collector_status() from public;
grant execute on function public.collector_status() to anon, authenticated, service_role;

-- Programare: colectorul la 15 s, curățenie zilnică
select cron.schedule('tgm-collect', '15 seconds', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/collect',
    body := '{}'::jsonb,
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 20000
  );
$$);

select cron.schedule('tgm-cleanup', '17 3 * * *', $$
  delete from public.collector_runs where ran_at < now() - interval '7 days';
  delete from cron.job_run_details where end_time < now() - interval '2 days';
$$);
