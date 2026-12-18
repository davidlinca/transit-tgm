-- 18 dec 2026: importul GTFS de la 03:23 a picat (502): `refresh_shape_geoms()`, chemat prin API, a depășit limita de
-- 8 s a rolului `authenticator` (canceling statement due to statement timeout). Traseele au rămas doar cu punctele GTFS
-- (fără geometrie) → nicio potrivire autobuz ↔ cursă → fără minute „live” de la începutul programului până la 10:04,
-- când l-am refăcut manual (`select refresh_shape_geoms()`, 6,7 s; punctele GTFS neatinse). Nicio alertă nu a sunat:
-- colectarea mergea, doar potrivirea era oprită.
--
-- 1. Vindecare automată: la 5 minute, dacă vreun traseu e fără geometrie, îl refacem din puncte. Jobul rulează ca
--    postgres (fără limita de 8 s a API-ului); când totul e în regulă, doar verifică 69 de rânduri. Nu în primele
--    10 minute după pornirea importului (`collector_state.last_gtfs_import`): acolo traseele sunt fără geometrie pe
--    drept, iar importul și-o face singur – două refaceri deodată s-ar aștepta una pe alta și ar pica importul.
select cron.schedule(
  'tgm-shape-geoms-heal',
  '*/5 * * * *',
  $$select public.refresh_shape_geoms()
     where exists (select 1 from public.gtfs_shapes where geom is null or length_m is null)
       and not exists (select 1 from public.collector_state where last_gtfs_import > now() - interval '10 minutes')$$
);

-- 2. Alertă: autobuze cu GPS proaspăt (≥ 30, ca la „flota”), dar niciunul legat de o cursă în ultimele 5 minute →
--    aplicațiile arată doar orarul. O singură notificare la început și una când revine (ca la celelalte incidente).
alter table public.collector_incidents drop constraint collector_incidents_kind_check;
alter table public.collector_incidents add constraint collector_incidents_kind_check
  check (kind in ('colector', 'feed', 'flota', 'potrivire'));

create or replace function public.check_matching_health()
 returns text language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  local_t time := (now() at time zone 'Europe/Bucharest')::time;
  fresh int; matched int; bare int; inc record; cond bool;
begin
  select count(*) into fresh from vehicles_latest where gps_ts > now() - interval '3 minutes';
  select count(*) into matched from vehicle_progress where updated_at > now() - interval '5 minutes';
  cond := local_t between '06:00' and '21:30' and fresh >= 30 and matched = 0;
  select * into inc from collector_incidents where kind = 'potrivire' and ended_at is null;
  if cond and inc.id is null then
    select count(*) into bare from gtfs_shapes where geom is null or length_m is null;
    insert into collector_incidents (kind, detail)
      values ('potrivire', format('%s autobuze cu GPS, niciunul pe o cursă; trasee fără geometrie: %s', fresh, bare));
    perform notify_phone('Transit TGM: fără minute live',
      format('%s autobuze au GPS, dar niciunul nu e legat de o cursă – sosirile arată doar orarul. Trasee fără geometrie: %s (importul de noapte?).', fresh, bare),
      5, 'warning,bus');
    return 'potrivire:nou';
  elsif not cond and inc.id is not null then
    update collector_incidents set ended_at = now() where id = inc.id;
    -- „a revenit” doar dacă chiar a revenit (nu când s-a terminat programul sau au intrat autobuzele la garaj)
    if matched > 0 then
      perform notify_phone('Transit TGM: minutele live au revenit',
        format('Potrivirea pe curse merge din nou – după %s min.', ceil(extract(epoch from now() - inc.started_at) / 60)),
        3, 'white_check_mark,bus');
    end if;
    return 'potrivire:rezolvat';
  end if;
  return 'ok';
end $$;
revoke all on function public.check_matching_health() from public, anon, authenticated;

select cron.schedule('tgm-matching-health', '*/5 * * * *', 'select public.check_matching_health()');
