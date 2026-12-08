-- Test pe date istorice pentru mișcarea prezisă (punctul 3). Nu face parte din aplicație: o funcție de analiză,
-- rulată manual. Răspunde la întrebarea: dacă afișăm autobuzul „acum” (nu cu 18 s în urmă), cât de departe de
-- poziția reală e estimarea, la 10/20/30/60/90 s după ultima poziție GPS?
--
-- Date: cursele din 8 dec. Profilul se învață din trecerile de până la 12:30 (+ 7 dec seara),
-- testul se face pe 12:30–15:00 (ora României) – profilul nu a văzut datele de test.
-- Adevărul: poziția de-a lungul traseului din GPS, interpolată între două poziții reale (cel mult 40 s între ele).
--
-- Metode comparate:
--   intarziere18  – ce se vede azi: autobuzul de acum 18 s (eroarea = cât a mers în 18 s)
--   viteza_const  – ultima viteză, menținută
--   viteza_scade  – ultima viteză, care scade (ce face motorul acum în pauzele GPS)
--   profil        – mers după profilul traseului: viteza pe porțiune + oprirea în stații
--   profil_ritm   – profil × ritmul acestui autobuz în ultimele ~3 min (mai lent/rapid decât profilul)

create or replace function public.bt_motion(p_train_end timestamptz default '2026-12-08 10:30+00',
                                            p_test_end timestamptz default '2026-12-08 13:00+00')
 returns table(metoda text, orizont_s int, n bigint, eroare_mediana_m numeric, p90_m numeric, medie_m numeric)
 language plpgsql set search_path to 'public', 'extensions' as $$
#variable_conflict use_column
begin
  -- 1) profil de antrenare (zi lucrătoare, 10–14): plecare→plecare, cu micșorare spre orar × raportul liniei
  create temp table _seg on commit drop as
  select t.shape_id, t.route_id, b.stop_sequence,
         extract(epoch from b.actual_at - a.actual_at)::real run_s,
         extract(epoch from b.scheduled_at - a.scheduled_at)::real sched_s
    from stop_passages a
    join stop_passages b on b.service_date = a.service_date and b.trip_id = a.trip_id and b.stop_sequence = a.stop_sequence + 1
    join gtfs_trips t on t.trip_id = a.trip_id
   where a.actual_at < p_train_end and a.kind = 'plecare' and a.gps_gap_s <= 60 and b.gps_gap_s <= 60
     and b.actual_at > a.actual_at and extract(epoch from b.actual_at - a.actual_at) < 1800
     and time_band(a.actual_at) = '10-14';
  create temp table _ratio on commit drop as
  select route_id, percentile_cont(0.5) within group (order by run_s / sched_s) r from _seg where sched_s >= 20 group by 1 having count(*) >= 30;
  create temp table _obs on commit drop as
  select shape_id, stop_sequence, count(*) n, percentile_cont(0.5) within group (order by run_s) med from _seg group by 1, 2;
  create temp table _dw on commit drop as
  select shape_id, stop_sequence, percentile_cont(0.5) within group (order by dwell_s) dwell
    from stop_dwell_samples d where service_date = '2026-12-08' and hour between 10 and 12 group by 1, 2 having count(*) >= 3;

  -- 2) cursele de test: opririle cu along_m, viteza pe porțiune și oprirea din profil
  create temp table _trips on commit drop as
  select sp.service_date, sp.trip_id, sp.vehicle_id, t.shape_id, t.route_id, min(sp.actual_at) t_start, max(sp.actual_at) t_end
    from stop_passages sp join gtfs_trips t on t.trip_id = sp.trip_id
   where sp.actual_at between p_train_end and p_test_end
   group by 1, 2, 3, 4, 5 having count(*) >= 6;

  create temp table _stops on commit drop as
  select * from (
  select tr.trip_id, st.stop_sequence, st.along_m::real a,
         lag(st.along_m) over w::real a_prev,
         -- timp plecare→plecare din profil (cu oprirea inclusă)
         (case when o.n is null then pr.v else (o.n * o.med + 8 * pr.v) / (o.n + 8) end)::real run_s,
         coalesce(dw.dwell, 8)::real dwell
    from _trips tr
    join gtfs_stop_times st on st.trip_id = tr.trip_id
    left join _obs o on o.shape_id = tr.shape_id and o.stop_sequence = st.stop_sequence
    left join _ratio r on r.route_id = tr.route_id
    left join _dw dw on dw.shape_id = tr.shape_id and dw.stop_sequence = st.stop_sequence
    cross join lateral (
      select (greatest(1, st.arrival_sec - (select x.arrival_sec from gtfs_stop_times x where x.trip_id = st.trip_id and x.stop_sequence < st.stop_sequence order by x.stop_sequence desc limit 1))
              * least(2.5, greatest(0.5, coalesce(r.r, 1))))::real v) pr
   window w as (partition by tr.trip_id order by st.stop_sequence)) z
   where a_prev is not null;

  -- 3) pozițiile GPS proiectate pe traseu, doar cele care înaintează
  create temp table _fix0 on commit drop as
  select tr.trip_id, p.gps_ts, (ST_LineLocatePoint(sh.geom, g.pt) * sh.length_m)::real a, ST_Distance(sh.geom, g.pt) d
    from _trips tr
    join gtfs_shapes sh on sh.shape_id = tr.shape_id
    join positions p on p.vehicle_id = tr.vehicle_id and p.gps_ts between tr.t_start - interval '20 s' and tr.t_end
    cross join lateral (select ST_Transform(ST_SetSRID(ST_MakePoint(p.lon, p.lat), 4326), 32635) pt) g;
  create temp table _fix on commit drop as
  select trip_id, gps_ts, a from (
    select f.*, max(a) over (partition by trip_id order by gps_ts rows between unbounded preceding and 1 preceding) amax
      from _fix0 f where d < 40) x
   where amax is null or a >= amax - 15;
  create index on _fix (trip_id, gps_ts);

  -- 4) puncte de plecare: fiecare poziție cu o poziție anterioară la ≤ 60 s (pentru viteză/ritm)
  create temp table _org on commit drop as
  select f.trip_id, f.gps_ts t0, f.a a0,
         (select p.gps_ts from _fix p where p.trip_id = f.trip_id and p.gps_ts < f.gps_ts order by p.gps_ts desc limit 1) tp,
         (select p.a from _fix p where p.trip_id = f.trip_id and p.gps_ts < f.gps_ts order by p.gps_ts desc limit 1) ap,
         (select p.gps_ts from _fix p where p.trip_id = f.trip_id and p.gps_ts <= f.gps_ts - interval '150 s' order by p.gps_ts desc limit 1) t3,
         (select p.a from _fix p where p.trip_id = f.trip_id and p.gps_ts <= f.gps_ts - interval '150 s' order by p.gps_ts desc limit 1) a3,
         -- de cât timp stă pe loc (≤ 5 m) – pentru oprirea deja consumată în stație
         coalesce(extract(epoch from f.gps_ts - (select min(p.gps_ts) from _fix p where p.trip_id = f.trip_id and p.gps_ts <= f.gps_ts
                    and p.gps_ts > f.gps_ts - interval '3 min' and f.a - p.a <= 5
                    and not exists (select 1 from _fix q where q.trip_id = f.trip_id and q.gps_ts between p.gps_ts and f.gps_ts and f.a - q.a > 5))), 0)::real still_s
    from _fix f
   where random() < 0.12;                 -- eșantion (~10 % din poziții), altfel durează prea mult
  create temp table _org2 on commit drop as select * from _org where tp is not null and t0 - tp <= interval '60 s';

  -- 5) predicții + adevăr la t0 + h
  create temp table _res on commit drop as
  with h(h) as (values (10), (20), (30), (60), (90)),
  q as (
    select o.*, h.h, o.t0 + make_interval(secs => h.h) t,
           least(20, greatest(0, (o.a0 - o.ap) / greatest(1, extract(epoch from o.t0 - o.tp))))::real v
      from _org2 o cross join h
  ),
  truth as (
    select q.*, (select x.gps_ts from _fix x where x.trip_id = q.trip_id and x.gps_ts <= q.t order by x.gps_ts desc limit 1) tl,
                (select x.a from _fix x where x.trip_id = q.trip_id and x.gps_ts <= q.t order by x.gps_ts desc limit 1) al,
                (select x.gps_ts from _fix x where x.trip_id = q.trip_id and x.gps_ts > q.t order by x.gps_ts limit 1) tr,
                (select x.a from _fix x where x.trip_id = q.trip_id and x.gps_ts > q.t order by x.gps_ts limit 1) ar
      from q
  )
  select tt.*, (tt.al + (tt.ar - tt.al) * extract(epoch from tt.t - tt.tl) / greatest(0.001, extract(epoch from tt.tr - tt.tl)))::real a_true
    from truth tt
   where tt.tl is not null and tt.tr is not null and tt.tr - tt.tl <= interval '40 s';

  -- adevărul la t − 18 s (pentru „ce se vede azi”): același calcul
  create temp table _lag on commit drop as
  select r.trip_id, r.h, r.a_true,
         (select x.a + (y.a - x.a) * extract(epoch from (r.t - interval '18 s') - x.gps_ts) / greatest(0.001, extract(epoch from y.gps_ts - x.gps_ts))
            from _fix x, lateral (select * from _fix y where y.trip_id = r.trip_id and y.gps_ts > r.t - interval '18 s' order by y.gps_ts limit 1) y
           where x.trip_id = r.trip_id and x.gps_ts <= r.t - interval '18 s' order by x.gps_ts desc limit 1)::real a_lag
    from _res r;

  return query
  with pred as (
    select r.h, abs(r.a_true - least(r.a0 + r.v * r.h, (select max(a) from _stops s where s.trip_id = r.trip_id))) e_const,
           abs(r.a_true - (r.a0 + r.v * 15 * (1 - exp(-r.h / 15.0)))) e_decay,
           abs(r.a_true - bt_walk(r.trip_id, r.a0, r.h, r.still_s, 1)) e_prof,
           abs(r.a_true - bt_walk(r.trip_id, r.a0, r.h, r.still_s,
                 -- ritmul: cât ar fi mers după profil în ultimele ~2,5 min față de cât a mers de fapt (> 1 = mai lent)
                 case when r.t3 is null then 1 else least(1.6, greatest(0.6,
                   (bt_walk(r.trip_id, r.a3, extract(epoch from r.t0 - r.t3)::real, 0, 1) - r.a3) / greatest(30, r.a0 - r.a3))) end)) e_ritm
      from _res r
  )
  select 'viteza_const', h, count(*), round(percentile_cont(0.5) within group (order by e_const)::numeric), round(percentile_cont(0.9) within group (order by e_const)::numeric), round(avg(e_const)::numeric) from pred group by h
  union all
  select 'viteza_scade', h, count(*), round(percentile_cont(0.5) within group (order by e_decay)::numeric), round(percentile_cont(0.9) within group (order by e_decay)::numeric), round(avg(e_decay)::numeric) from pred group by h
  union all
  select 'profil', h, count(*), round(percentile_cont(0.5) within group (order by e_prof)::numeric), round(percentile_cont(0.9) within group (order by e_prof)::numeric), round(avg(e_prof)::numeric) from pred group by h
  union all
  select 'profil_ritm', h, count(*), round(percentile_cont(0.5) within group (order by e_ritm)::numeric), round(percentile_cont(0.9) within group (order by e_ritm)::numeric), round(avg(e_ritm)::numeric) from pred group by h
  union all
  select 'intarziere18', null, count(*), round(percentile_cont(0.5) within group (order by abs(a_true - a_lag))::numeric), round(percentile_cont(0.9) within group (order by abs(a_true - a_lag))::numeric), round(avg(abs(a_true - a_lag))::numeric)
    from _lag where a_lag is not null and h = 10
  order by 1, 2;
end $$;

-- Mers după profil: de la poziția a0, h secunde înainte. Pe porțiune viteza = lungime / (timp profil − oprire);
-- în stație stă `dwell` (minus cât a stat deja, dacă e chiar în stație). `pace` > 1 = mai lent decât profilul.
create or replace function public.bt_walk(p_trip text, p_a0 real, p_h real, p_still real, p_pace real)
 returns real language plpgsql stable set search_path to 'public' as $$
declare s record; pos real := p_a0; r real := p_h; spd real; t_to real; dw real; first bool := true;
begin
  for s in select * from _stops st where st.trip_id = p_trip and st.a > p_a0 - 15 order by stop_sequence loop
    -- deja plecat din stația asta (> 5 m după ea): nicio oprire de consumat
    if first and p_a0 > s.a + 5 then first := false; continue; end if;
    spd := greatest(1, (s.a - s.a_prev) / greatest(5, (s.run_s - s.dwell) * p_pace));
    if pos < s.a then
      t_to := (s.a - pos) / spd;
      if r <= t_to then return pos + spd * r; end if;
      r := r - t_to; pos := s.a;
    end if;
    dw := s.dwell * p_pace;
    if first and p_a0 >= s.a - 15 then dw := greatest(0, dw - p_still); end if;
    first := false;
    if r <= dw then return pos; end if;
    r := r - dw;
  end loop;
  return pos;
end $$;
