-- 13 dec 2026: baza de date ajunsese la ~450 MB din 500 MB (planul gratuit Supabase).
-- Pasul 1: spațiu înapoi, fără date utile pierdute. Pasul 2: trecerile vechi arhivate în Storage + alertă pe WhatsApp.
-- Aplicată pe server ca „db_space”.

-- 1a. Rapoartele de punctualitate: indexuri umflate (12.000 de rânduri, index de 27 MB) → reconstruite.
reindex table public.rpt_trip_day;
reindex table public.rpt_route_hour_day;
reindex table public.rpt_stop_day;

-- 1b. positions: cheia pe id (37 MB) n-o folosește nicio funcție; unicitatea rămâne pe (vehicle_id, gps_ts).
--     Coloana id rămâne (se completează singură), doar fără index. positions nu e în Realtime.
alter table public.positions drop constraint positions_pkey;

-- 1c. stop_passages: două indexuri aproape nefolosite (2 și 11 citiri de la pornire).
drop index if exists public.stop_passages_route_idx;
drop index if exists public.stop_passages_actual_idx;

-- 1d. Pozițiile brute: 2 zile (erau 3), cu curățenie la fiecare oră (era o dată pe noapte), ca tabelul să nu țină
--     niciodată mult peste 2 zile. Joburile de noapte citesc doar ziua de ieri, care rămâne întreagă.
--     Ștergerea merge pe ctid, pentru că nu mai există index pe id.
create or replace function public.cleanup_raw_data(p_keep interval default '2 days')
returns integer language plpgsql set search_path to 'public' as $$
declare n int := 0; k int;
begin
  loop
    delete from positions
     where ctid = any (array(select ctid from positions where collected_at < now() - p_keep limit 50000));
    get diagnostics k = row_count;
    n := n + k;
    exit when k = 0;
  end loop;
  delete from collector_runs where ran_at < now() - interval '7 days';
  delete from cron.job_run_details where end_time < now() - interval '2 days';
  return n;
end $$;

select cron.schedule('tgm-cleanup', '5 * * * *', 'select public.cleanup_raw_data();');

-- 1e. Compactarea pozițiilor: luni la 03:30 ora României. Atunci nu circulă autobuze, iar în tabel sunt doar sâmbăta
--     și duminica, deci copia temporară e mică (VACUUM FULL scrie tabelul din nou, apoi îl eliberează pe cel vechi).
select cron.schedule('tgm-vacuum-positions', '30 1 * * 1', 'vacuum full public.positions');

-- 2a. Arhiva: bucket privat + jurnal.
insert into storage.buckets (id, name, public) values ('archive', 'archive', false) on conflict (id) do nothing;

create table if not exists public.archive_log (
  kind text not null,            -- 'stop_passages' sau 'test'
  day date not null,
  rows int not null,
  bytes int not null,
  path text not null,
  archived_at timestamptz not null default now(),
  primary key (kind, day)
);
alter table public.archive_log enable row level security;

-- 2b. Funcțiile folosite de edge function-ul archive-passages (doar service_role).
create or replace function public.archive_next_day(p_keep_days int)
returns date language sql stable set search_path to 'public' as $$
  select min(service_date) from stop_passages
   where service_date < (now() at time zone 'Europe/Bucharest')::date - p_keep_days
$$;

create or replace function public.archive_passages_ndjson(p_day date)
returns text language sql stable set search_path to 'public' as $$
  select coalesce(string_agg(row_to_json(sp)::text, E'\n' order by sp.trip_id, sp.stop_sequence), '')
    from stop_passages sp where sp.service_date = p_day
$$;

create or replace function public.archive_passages_delete(p_day date, p_expected int, p_path text, p_bytes int,
                                                          p_dry boolean default false)
returns int language plpgsql set search_path to 'public' as $$
declare n int;
begin
  select count(*) into n from stop_passages where service_date = p_day;
  if n <> p_expected then
    raise exception 'arhivare %: % rânduri în bază, % în fișier – nu șterg nimic', p_day, n, p_expected;
  end if;
  if not p_dry then
    delete from stop_passages where service_date = p_day;
  end if;
  insert into archive_log (kind, day, rows, bytes, path)
  values (case when p_dry then 'test' else 'stop_passages' end, p_day, n, p_bytes, p_path)
  on conflict (kind, day) do update
     set rows = excluded.rows, bytes = excluded.bytes, path = excluded.path, archived_at = now();
  return case when p_dry then 0 else n end;
end $$;

revoke execute on function public.archive_next_day(int), public.archive_passages_ndjson(date),
  public.archive_passages_delete(date, int, text, int, boolean) from public, anon, authenticated;
grant execute on function public.archive_next_day(int), public.archive_passages_ndjson(date),
  public.archive_passages_delete(date, int, text, int, boolean) to service_role;

-- 2c. Arhivarea: în fiecare noapte la 04:40 ora României.
select cron.schedule('tgm-archive', '40 2 * * *', $c$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/archive-passages',
    body := '{}'::jsonb,
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 5000
  );
$c$);

-- 2d. Alertă pe WhatsApp: în fiecare dimineață la 09:05, dacă baza trece de 430 MB
--     (după arhivare, baza ar trebui să stea pe la 350–390 MB).
create or replace function public.check_db_size(p_warn_mb int default 430)
returns int language plpgsql security definer set search_path to 'public' as $$
declare mb int := (pg_database_size(current_database()) / 1048576)::int;
begin
  if mb >= p_warn_mb then
    perform notify_phone('Transit TGM – baza de date',
      format('Baza are %s MB din 500 MB (planul gratuit). Peste 500 MB scrierea se poate bloca: verifică arhivarea și curățenia.', mb),
      4, 'warning');
  end if;
  return mb;
end $$;
revoke execute on function public.check_db_size(int) from public, anon, authenticated;

select cron.schedule('tgm-db-size', '5 7 * * *', 'select public.check_db_size();');
