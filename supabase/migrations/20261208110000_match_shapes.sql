-- Traseele potrivite pe străzile din OpenStreetMap (funcția match-shapes, OSRM map matching).
--   smooth_coords  = traseul netezit (fără zig-zag-urile spre stații) – intrarea pentru potrivire
--   display_coords = ce se desenează: traseul potrivit pe stradă (osrm), parțial potrivit, sau netezit
-- Potrivirea se reface doar când se schimbă traseul în GTFS (importul de noapte).
alter table public.gtfs_shapes
  add column if not exists smooth_coords jsonb,
  add column if not exists display_source text,
  add column if not exists match_quality jsonb,
  add column if not exists matched_at timestamptz;

create or replace function public.refresh_display_shapes()
returns integer
language plpgsql
set search_path = public, extensions
as $$
declare n int;
begin
  with s as (
    select g.shape_id, (
      select jsonb_agg(jsonb_build_array(round(ST_X(d.geom)::numeric, 6), round(ST_Y(d.geom)::numeric, 6)) order by d.path)
        from ST_DumpPoints(ST_Transform(
               ST_SimplifyPreserveTopology(ST_ChaikinSmoothing(ST_Segmentize(clean_shape_points(g.coords), 15), 2, true), 0.4),
               4326)) d) as smooth
      from gtfs_shapes g
  )
  update gtfs_shapes g set
    smooth_coords = s.smooth,
    -- traseu schimbat (sau încă nepotrivit) → afișăm varianta netezită până trece din nou potrivirea
    display_coords = case when g.smooth_coords is distinct from s.smooth or g.matched_at is null then s.smooth else g.display_coords end,
    display_source = case when g.smooth_coords is distinct from s.smooth or g.matched_at is null then 'netezit' else g.display_source end,
    matched_at     = case when g.smooth_coords is distinct from s.smooth then null else g.matched_at end
  from s where s.shape_id = g.shape_id;
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function public.refresh_display_shapes() from public, anon, authenticated;
select public.refresh_display_shapes();

-- Noaptea, după importuri: câte 3 trasee la 2 minute (~46 min pentru 69). Serverul public OSRM acceptă doar ~10 puncte
-- pe cerere și ~1 cerere/s; se reface doar ce s-a schimbat în GTFS.
select cron.schedule('tgm-match-shapes', '*/2 1-2 * * *', $$
  select net.http_post(
    url := 'https://bsnolotunngmugfkmjzr.supabase.co/functions/v1/match-shapes',
    body := '{}'::jsonb,
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 140000
  )
  where exists (select 1 from public.gtfs_shapes where matched_at is null);
$$);

-- Platformele estimate se calculează față de traseele potrivite → importul OSM rulează după potrivire
-- (04:50 ora României; potrivirea rulează între 03:00 și 05:00, doar pentru traseele schimbate).
select cron.alter_job((select jobid from cron.job where jobname = 'tgm-import-osm'), schedule := '50 2 * * *');
