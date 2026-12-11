-- Ajustările de orar propuse, calculate o dată pe noapte (11 dec 2026)
--
-- timetable_opportunities() lucrează pe trecerile brute și estimează efectul pe zile nevăzute (validare încrucișată),
-- deci costul crește repede cu numărul de zile: la 3 zile de date durează deja 2,7–4,4 s, iar cheia publică are
-- limita de 3 s pe interogare. Rezultatul pe ultimele 14 zile se calculează acum noaptea, separat de celelalte
-- calcule (dacă durează prea mult, nu le blochează), iar paginile îl citesc gata făcut.

create table if not exists public.rpt_opportunity_cache (
  computed_for date not null,           -- ultima zi din fereastră
  window_days  int not null,
  payload      jsonb not null,
  computed_at  timestamptz not null default now(),
  primary key (computed_for, window_days)
);
alter table public.rpt_opportunity_cache enable row level security;

create or replace function public.rpt_refresh_opportunities(p_to date, p_days int default 14) returns int
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  r := timetable_opportunities(p_to - (p_days - 1), p_to, 12);
  insert into rpt_opportunity_cache (computed_for, window_days, payload) values (p_to, p_days, r)
  on conflict (computed_for, window_days) do update set payload = excluded.payload, computed_at = now();
  delete from rpt_opportunity_cache where computed_for < p_to - 60;
  return jsonb_array_length(r->'items');
end $$;
revoke all on function public.rpt_refresh_opportunities(date, int) from public, anon, authenticated;

-- ultimul rezultat calculat până la p_to inclusiv
create or replace function public.timetable_opportunities_cached(p_to date, p_limit int default 6) returns jsonb
language sql stable security definer set search_path = public as $$
  select c.payload || jsonb_build_object(
           'items', coalesce((select jsonb_agg(e.x order by e.i) from jsonb_array_elements(c.payload->'items') with ordinality as e(x, i)
                               where e.i <= p_limit), '[]'::jsonb),
           'window_days', c.window_days, 'computed_at', c.computed_at, 'cached', true)
    from rpt_opportunity_cache c
   where c.computed_for <= p_to
   order by c.computed_for desc, c.window_days desc
   limit 1
$$;
grant execute on function public.timetable_opportunities_cached(date, int) to anon, authenticated;

-- noaptea, după calculele de km și viteză (03:10 UTC)
select cron.schedule('rpt-opportunities', '25 3 * * *',
  $c$set statement_timeout = '10min'; select public.rpt_refresh_opportunities((now() at time zone 'Europe/Bucharest')::date - 1, 14);$c$);
