-- Datele pentru simularea mișcării (12 dec). Rulat în Supabase (SQL editor sau MCP), rezultatul salvat ca JSON în
-- data/<nume>.json (pos1..pos4 = pozițiile pe ferestre de câteva ore, ca un apel să nu fie prea mare).
-- Pozițiile brute se păstrează doar 3 zile (cleanup_raw_data): alegeți o zi din ultimele 3.

-- shapes.json – traseele, varianta desenată în aplicație (display_coords, altfel coords)
select shape_id, route_id, length_m, coalesce(display_coords, coords) c, display_source from gtfs_shapes;

-- shape_stops.json – stațiile fiecărui traseu, cu coordonatele peronului
select ss.shape_id, ss.stop_sequence, ss.stop_id, ss.platform_id, ss.along_m, ss.offset_m, sp.lat, sp.lon
from gtfs_shape_stops ss left join stop_platforms sp using (platform_id) order by 1, 2;

-- trips.json – ce cursă a făcut fiecare autobuz și când (prima / ultima trecere prin stație), O SINGURĂ zi
select sp.vehicle_id, sp.trip_id, t.shape_id, t.direction_id,
       extract(epoch from min(sp.actual_at))::bigint t0, extract(epoch from max(sp.actual_at))::bigint t1,
       count(*) n, min(sp.stop_sequence) s0, max(sp.stop_sequence) s1
from stop_passages sp join gtfs_trips t using (trip_id)
where sp.service_date = '2026-12-11' and sp.vehicle_id is not null and sp.actual_at is not null
group by 1, 2, 3, 4 order by 1, 5;

-- pos1.json … pos4.json – pozițiile GPS (ora GPS, ora colectării = latența, coordonatele), câte o fereastră
select vehicle_id,
       array_agg(extract(epoch from gps_ts)::numeric(14,1) order by gps_ts) t,
       array_agg(extract(epoch from collected_at)::numeric(14,1) order by gps_ts) c,
       array_agg(lat::numeric(9,6) order by gps_ts) la,
       array_agg(lon::numeric(9,6) order by gps_ts) lo
from positions where collected_at >= '2026-12-11 03:00+00' and collected_at < '2026-12-11 07:00+00'
group by vehicle_id;
