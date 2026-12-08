-- Test pe date istorice pentru ETA din timpii reali între stații (punctul 4). Funcție de analiză, rulată manual.
--
-- Pentru o cursă care tocmai a plecat din stația i la ora reală T_i, cât de bine prezicem ora reală T_j
-- la care pleacă din stația j (mai departe pe traseu)? Adevărul: stop_passages.
-- Profilul se învață doar din trecerile de dinainte de p_cut; testul e pe trecerile de după.
--   actual   – metoda de azi: orar + întârzierea curentă (limitată la −2 min) + corecția de vârf (delay_drift)
--   profil   – suma timpilor reali (profil) pe porțiunile i → j
--   ritm     – profil × ritmul cursei pe ultimele porțiuni (cât de mai lent/rapid decât profilul), micșorat spre 1
--   amestec  – media dintre actual și ritm
create or replace function public.bt_eta(p_cut timestamptz default '2026-12-08 10:00+00',
                                         p_end timestamptz default '2026-12-08 13:50+00')
 returns table(metoda text, orizont text, n bigint, eroare_mediana_s numeric, p90_s numeric, abatere_medie_s numeric)
 language plpgsql set search_path to 'public', 'extensions' as $$
#variable_conflict use_column
begin
  create temp table _seg on commit drop as
  select t.shape_id, t.route_id, b.stop_sequence, day_type(a.service_date) day_type, time_band(a.actual_at) band,
         extract(epoch from b.actual_at - a.actual_at)::real run_s, extract(epoch from b.scheduled_at - a.scheduled_at)::real sched_s
    from stop_passages a
    join stop_passages b on b.service_date = a.service_date and b.trip_id = a.trip_id and b.stop_sequence = a.stop_sequence + 1
    join gtfs_trips t on t.trip_id = a.trip_id
   where a.actual_at < p_cut and a.kind = 'plecare' and a.gps_gap_s <= 60 and b.gps_gap_s <= 60
     and b.actual_at > a.actual_at and extract(epoch from b.actual_at - a.actual_at) < 1800;
  create temp table _ratio on commit drop as
  select route_id, day_type, band, percentile_cont(0.5) within group (order by run_s / sched_s) r, count(*) n
    from _seg where sched_s >= 20 group by 1, 2, 3;
  create temp table _ratio_all on commit drop as
  select day_type, band, percentile_cont(0.5) within group (order by run_s / sched_s) r from _seg where sched_s >= 20 group by 1, 2;
  create temp table _obs on commit drop as
  select shape_id, stop_sequence, day_type, band, count(*) n, percentile_cont(0.5) within group (order by run_s) med
    from _seg group by 1, 2, 3, 4;

  -- toate porțiunile din test, cu timpul din profilul de antrenare
  create temp table _p on commit drop as
  select sp.service_date, sp.trip_id, sp.stop_sequence, sp.actual_at, sp.scheduled_at, sp.delay_s, sp.gps_gap_s, sp.kind,
         t.route_id, t.shape_id,
         (case when o.n is null then pr.v else (o.n * o.med + 8 * pr.v) / (o.n + 8) end)::real prof_s
    from stop_passages sp
    join gtfs_trips t on t.trip_id = sp.trip_id
    left join lateral (select x.arrival_sec - lag(x.arrival_sec) over (order by x.stop_sequence) d, x.stop_sequence
                         from gtfs_stop_times x where x.trip_id = sp.trip_id and x.stop_sequence in (sp.stop_sequence - 1, sp.stop_sequence)) st
           on st.stop_sequence = sp.stop_sequence
    left join _obs o on o.shape_id = t.shape_id and o.stop_sequence = sp.stop_sequence
                    and o.day_type = day_type(sp.service_date) and o.band = time_band(sp.actual_at)
    left join _ratio r on r.route_id = t.route_id and r.day_type = day_type(sp.service_date) and r.band = time_band(sp.actual_at) and r.n >= 30
    left join _ratio_all ra on ra.day_type = day_type(sp.service_date) and ra.band = time_band(sp.actual_at)
    cross join lateral (select (greatest(1, coalesce(st.d, 60)) * least(2.5, greatest(0.5, coalesce(r.r, ra.r, 1))))::real v) pr
   where sp.actual_at between p_cut - interval '30 min' and p_end;
  create index on _p (service_date, trip_id, stop_sequence);

  create temp table _pairs on commit drop as
  select a.trip_id, a.route_id, a.stop_sequence i, b.stop_sequence j,
         extract(epoch from b.actual_at - a.actual_at)::real actual_s,
         extract(epoch from b.scheduled_at - a.scheduled_at)::real sched_s,
         a.delay_s, a.service_date, a.actual_at,
         (select sum(x.prof_s) from _p x where x.service_date = a.service_date and x.trip_id = a.trip_id
            and x.stop_sequence > a.stop_sequence and x.stop_sequence <= b.stop_sequence)::real prof_s,
         -- ritmul pe ultimele ≤ 5 porțiuni dinaintea stației i (real / profil)
         (select case when count(*) = 0 then null else (sum(y.real_s) / nullif(sum(y.prof_s), 0) * count(*) + 3) / (count(*) + 3) end
            from (select extract(epoch from x.actual_at - lag(x.actual_at) over (order by x.stop_sequence))::real real_s, x.prof_s, x.stop_sequence
                    from _p x where x.service_date = a.service_date and x.trip_id = a.trip_id
                     and x.stop_sequence between a.stop_sequence - 5 and a.stop_sequence) y
           where y.real_s is not null and y.stop_sequence > a.stop_sequence - 5)::real pace
    from _p a
    join _p b on b.service_date = a.service_date and b.trip_id = a.trip_id and b.stop_sequence > a.stop_sequence
   where a.actual_at >= p_cut and a.kind = 'plecare' and a.gps_gap_s <= 60 and b.gps_gap_s <= 60
     and b.stop_sequence - a.stop_sequence <= 30
     and random() < 0.2                                  -- eșantion, altfel durează prea mult
     and b.stop_sequence - a.stop_sequence = (select count(*) from _p z where z.service_date = a.service_date and z.trip_id = a.trip_id
                                               and z.stop_sequence > a.stop_sequence and z.stop_sequence <= b.stop_sequence);

  return query
  with pr as (
    select p.*,
      case when p.actual_s < 300 then '0-5 min' when p.actual_s < 600 then '5-10 min' when p.actual_s < 1200 then '10-20 min' else '20+ min' end oriz,
      p.sched_s + (greatest(p.delay_s, -120) - p.delay_s)
        + drift_rate(p.route_id, p.service_date, p.actual_at) * greatest(0, p.sched_s / 60.0 - 3) pred_actual,
      p.prof_s pred_prof,
      p.prof_s * least(1.5, greatest(0.7, coalesce(p.pace, 1))) pred_ritm
    from _pairs p where p.prof_s is not null
  ), e as (
    select oriz, 'actual' m, pred_actual - actual_s err from pr
    union all select oriz, 'profil', pred_prof - actual_s from pr
    union all select oriz, 'ritm', pred_ritm - actual_s from pr
    union all select oriz, 'amestec', (pred_actual + pred_ritm) / 2 - actual_s from pr
  )
  select m, oriz, count(*), round(percentile_cont(0.5) within group (order by abs(err))::numeric),
         round(percentile_cont(0.9) within group (order by abs(err))::numeric), round(avg(err)::numeric)
    from e group by 1, 2 order by 2, 1;
end $$;
revoke all on function public.bt_eta(timestamptz, timestamptz) from public, anon, authenticated;
