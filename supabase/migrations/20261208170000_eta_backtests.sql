-- ETA din timpii reali între stații (punctul 4, 8 dec): testat înainte de a schimba ceva.
-- Test (supabase/analysis/bt_eta.sql): profil învățat până la 12:00, testat 12:00–15:50, ~6 700 de perechi stație→stație.
-- Eroare mediană (s)        0–5 min   5–10 min   10–20 min   20+ min
--   metoda actuală              20        43          71        131
--   profil                      20        43          73        140
--   profil × ritmul cursei      22        48          79        139
--   amestec                     20        44          74        134
-- → cu mai puțin de o zi de date, profilul nu bate încă metoda actuală (care rămâne). Ambele subestimează la
--   orizonturi lungi după-amiaza (−2,3 min la 20+ min): profilul nu avea încă date pentru 15–18.
-- Decizie: testul rulează automat în fiecare noapte pe ziua precedentă (profil învățat doar din zilele dinainte)
-- și se salvează în eta_backtests. Trecem pe profil când îl bate constant pe metoda actuală.
-- Necesită funcția bt_eta din supabase/analysis/bt_eta.sql.
create table if not exists public.eta_backtests (
  run_date date not null,
  metoda text not null,
  orizont text not null,
  n bigint,
  eroare_mediana_s numeric,
  p90_s numeric,
  abatere_medie_s numeric,
  created_at timestamptz not null default now(),
  primary key (run_date, metoda, orizont)
);
alter table public.eta_backtests enable row level security;

create or replace function public.eta_backtest_day(p_day date)
 returns integer language plpgsql set search_path to 'public', 'extensions' as $$
declare n int;
begin
  insert into eta_backtests (run_date, metoda, orizont, n, eroare_mediana_s, p90_s, abatere_medie_s)
  select p_day, b.metoda, b.orizont, b.n, b.eroare_mediana_s, b.p90_s, b.abatere_medie_s
    from bt_eta((p_day::timestamp at time zone 'Europe/Bucharest'), ((p_day + 1)::timestamp at time zone 'Europe/Bucharest')) b
  on conflict (run_date, metoda, orizont) do update set
    n = excluded.n, eroare_mediana_s = excluded.eroare_mediana_s, p90_s = excluded.p90_s,
    abatere_medie_s = excluded.abatere_medie_s, created_at = now();
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.eta_backtest_day(date) from public, anon, authenticated;

select cron.schedule('tgm-eta-backtest', '40 1 * * *',
  $$set statement_timeout = '10min'; select public.eta_backtest_day(((now() at time zone 'Europe/Bucharest')::date - 1));$$);
