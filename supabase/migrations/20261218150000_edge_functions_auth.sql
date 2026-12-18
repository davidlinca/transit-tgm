-- 18 dec 2026 – securitate (David: „asigură-te că aplicația e safe”).
--
-- 1. Funcțiile din Supabase (collect, import-gtfs, match-shapes, import-osm-stops, archive-passages) aveau
--    verify_jwt=false și nicio verificare: oricine știa adresa proiectului (e în aplicație și în repo-ul public) le
--    putea porni. Cel mai rău: importuri GTFS repetate (o dată la 10 minute – traseele șterse și refăcute, orarul golit
--    și reîncărcat → fără minute live cât durează, ca în incidentul de azi-dimineață) și potriviri OSRM la cerere (serverul
--    public OSRM ne-ar putea bloca). Acum: un secret generat aici, în baza de date (app_settings – RLS fără politici,
--    deci necitibil prin API), trimis de joburi în antetul `x-cron-secret`; funcțiile răspund 401 fără el.
--    Secretul nu e scris nicăieri altundeva: comanda jobului îl citește la fiecare rulare.
insert into public.app_settings (key, value)
values ('edge_cron_secret', encode(extensions.gen_random_bytes(32), 'hex'))
on conflict (key) do nothing;

-- antetele unui apel al jobului (același content-type ca până acum + secretul)
create or replace function public.edge_cron_headers()
 returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('content-type', 'application/json',
                            'x-cron-secret', (select value from public.app_settings where key = 'edge_cron_secret'))
$$;
revoke all on function public.edge_cron_headers() from public, anon, authenticated;

select cron.schedule('tgm-collect', '10 seconds', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/collect',
    body := '{}'::jsonb, headers := public.edge_cron_headers(), timeout_milliseconds := 20000);
$$);
select cron.schedule('tgm-import-gtfs', '23 1 * * *', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/import-gtfs',
    body := '{}'::jsonb, headers := public.edge_cron_headers(), timeout_milliseconds := 120000);
$$);
select cron.schedule('tgm-match-shapes', '*/2 1-2 * * *', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/match-shapes',
    body := '{}'::jsonb, headers := public.edge_cron_headers(), timeout_milliseconds := 140000)
  where exists (select 1 from public.gtfs_shapes where matched_at is null);
$$);
select cron.schedule('tgm-archive', '40 2 * * *', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/archive-passages',
    body := '{}'::jsonb, headers := public.edge_cron_headers(), timeout_milliseconds := 5000);
$$);
select cron.schedule('tgm-import-osm', '50 2 * * *', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/import-osm-stops',
    body := '{}'::jsonb, headers := public.edge_cron_headers(), timeout_milliseconds := 150000);
$$);

-- 2. Verificările Supabase (security advisor): două funcții fără search_path fix.
alter function public.day_type(date) set search_path = public;
alter function public.time_band(timestamptz) set search_path = public;

-- 3. Numele canalului ntfy (rezerva alertelor) apărea în migrația din 8 dec – acum public, oricine îl putea citi sau
--    trimite mesaje pe el. Nume nou, aleator (doar în baza de date). Canalele folosite (WhatsApp) nu se schimbă.
update public.app_settings set value = 'transit-tgm-' || encode(extensions.gen_random_bytes(12), 'hex')
 where key = 'ntfy_topic';
