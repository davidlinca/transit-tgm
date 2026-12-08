-- Trasee netezite pentru afișare (harta web + aplicație).
--
-- Analiza traseelor GTFS (7–8 dec 2026): traseele operatorului sunt drumul + punctele stațiilor inserate în
-- linie. Cum stațiile sunt pe trotuar, la fiecare stație linia face un „zig-zag”: 1 072 de cotituri de 60–120°
-- și 270 de vârfuri ascuțite (> 120°, cu un segment de ~2 m) chiar în punctele stațiilor, plus 1 967 de
-- puncte duplicate. Pentru afișare:
--   1. scoatem punctele duplicate;
--   2. scoatem vârfurile ascuțite (întoarcere > 120° pe un segment < 10 m – zgomot, nu întoarceri reale);
--   3. scoatem punctele-stație care fac o cotitură (> 20°) dacă linia fără ele se abate cu < 15 m;
--   4. rotunjim colțurile: segmentare la 15 m + Chaikin (2 iterații) → raze de câțiva metri, fără să „taie” străzi.
-- Geometria originală (coords / geom) rămâne neschimbată: pe ea se calculează pozițiile și ETA-urile.

alter table public.gtfs_shapes add column if not exists display_coords jsonb;

create or replace function public.clean_shape_points(p_coords jsonb)
returns geometry
language plpgsql
stable
set search_path = public, extensions
as $$
declare
  raw geometry[];
  pts geometry[] := '{}';
  kept geometry[];
  i int; pass int;
  a geometry; b geometry; c geometry;
  turn float8; l1 float8; l2 float8; dev float8; at_stop boolean;
  stops geometry;
begin
  select ST_Collect(ST_Transform(ST_SetSRID(ST_MakePoint(lon, lat), 4326), 32635)) into stops from gtfs_stops;
  -- puncte în metri (UTM 35N), fără duplicate (< 0,5 m)
  select array_agg(ST_Transform(ST_SetSRID(ST_MakePoint((e.p->>0)::float8, (e.p->>1)::float8), 4326), 32635) order by e.o)
    into raw from jsonb_array_elements(p_coords) with ordinality as e(p, o);
  if raw is null or array_length(raw, 1) < 2 then return null; end if;
  foreach a in array raw loop
    if array_length(pts, 1) is null or ST_Distance(pts[array_length(pts, 1)], a) >= 0.5 then pts := pts || a; end if;
  end loop;

  for pass in 1..3 loop
    exit when array_length(pts, 1) < 3;
    kept := array[pts[1]];
    for i in 2 .. array_length(pts, 1) - 1 loop
      a := kept[array_length(kept, 1)]; b := pts[i]; c := pts[i + 1];
      l1 := ST_Distance(a, b); l2 := ST_Distance(b, c);
      turn := abs(((degrees(ST_Azimuth(b, c)) - degrees(ST_Azimuth(a, b)) + 540)::numeric % 360) - 180);
      dev := ST_Distance(b, ST_MakeLine(a, c));
      at_stop := ST_DWithin(stops, b, 3);
      if (turn > 120 and least(l1, l2) < 10)              -- vârf ascuțit (zgomot: segment de câțiva metri)
         or (at_stop and turn > 20 and dev < 15) then     -- zig-zag spre punctul stației
        continue;
      end if;
      kept := kept || b;
    end loop;
    kept := kept || pts[array_length(pts, 1)];
    exit when array_length(kept, 1) = array_length(pts, 1);
    pts := kept;
  end loop;
  return ST_MakeLine(pts);
end;
$$;

create or replace function public.refresh_display_shapes()
returns integer
language plpgsql
set search_path = public, extensions
as $$
declare n int;
begin
  update gtfs_shapes s set display_coords = (
    select jsonb_agg(jsonb_build_array(round(ST_X(d.geom)::numeric, 6), round(ST_Y(d.geom)::numeric, 6)) order by d.path)
      from ST_DumpPoints(ST_Transform(
             ST_SimplifyPreserveTopology(ST_ChaikinSmoothing(ST_Segmentize(clean_shape_points(s.coords), 15), 2, true), 0.4),
             4326)) d
  );
  get diagnostics n = row_count;
  return n;
end;
$$;

-- import-gtfs apelează refresh_shape_geoms() după fiecare import → recalculăm și traseele de afișare
create or replace function public.refresh_shape_geoms()
returns integer
language plpgsql
set search_path = public, extensions
as $function$
declare n int;
begin
  update public.gtfs_shapes s set
    geom = g.geom,
    length_m = ST_Length(g.geom)
  from (
    select shape_id,
           ST_Transform(ST_SetSRID(ST_MakeLine(array_agg(ST_MakePoint((p->>0)::float8, (p->>1)::float8) order by o)), 4326), 32635)::geometry(LineString, 32635) as geom
      from public.gtfs_shapes, jsonb_array_elements(coords) with ordinality as e(p, o)
     group by shape_id
  ) g
  where g.shape_id = s.shape_id;
  get diagnostics n = row_count;
  perform public.refresh_display_shapes();
  return n;
end;
$function$;

revoke all on function public.clean_shape_points(jsonb) from public, anon, authenticated;
revoke all on function public.refresh_display_shapes() from public, anon, authenticated;

select public.refresh_display_shapes();
