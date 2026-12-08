-- Profilul de mers pentru hartă (punctul 3: mișcare prezisă, confirmată de GPS).
--
-- Test pe date istorice (8 dec, profil învățat până la 12:30, testat 12:30–15:00, ~3 500 de poziții, analiză în
-- supabase/analysis/bt_motion.sql). Distanța față de poziția reală a autobuzului „acum”:
--   ce se vede azi (autobuzul de acum 18 s)       mediana 71 m   (p90 161 m)
--   predicție după profil, 10 s după ultimul GPS   24 m           (p90  52 m)
--                              20 s                43 m           (p90  95 m)
--                              60 s (pauză GPS)    76 m           (p90 200 m)  – viteza care scade azi: 183 m
--                              90 s                88 m           (p90 242 m)  –                        317 m
--   Ritmul individual al autobuzului (mai lent/rapid decât profilul) a ieșit mai slab → nefolosit.
--
-- motion_profiles(): pentru fiecare traseu, opririle în ordine, ca fracțiune din lungimea traseului (ca să se
-- potrivească pe geometria afișată, aliniată pe străzi, care are altă lungime), cu timpul plecare→plecare al
-- porțiunii care se termină acolo și oprirea în stație – pentru tipul de zi și intervalul orar de acum.
create or replace function public.motion_profiles(p_at timestamptz default now())
 returns table(shape_id text, stops jsonb)
 language sql stable security invoker set search_path to 'public' as $$
  with one_trip as (
    select distinct on (t.shape_id) t.shape_id, t.trip_id from gtfs_trips t order by t.shape_id, t.trip_id
  )
  select ot.shape_id,
         jsonb_agg(jsonb_build_array(round((st.along_m / greatest(1, sh.length_m))::numeric, 5),
                                     round(coalesce(rp.run_s, 0)::numeric, 1),
                                     round(coalesce(rp.dwell_s, 8)::numeric, 1))
                   order by st.stop_sequence)
    from one_trip ot
    join gtfs_shapes sh on sh.shape_id = ot.shape_id
    join gtfs_stop_times st on st.trip_id = ot.trip_id
    left join route_profiles rp on rp.shape_id = ot.shape_id and rp.stop_sequence = st.stop_sequence
                               and rp.day_type = day_type((p_at at time zone 'Europe/Bucharest')::date)
                               and rp.band = time_band(p_at)
   group by ot.shape_id
$$;
grant execute on function public.motion_profiles(timestamptz) to anon, authenticated;
