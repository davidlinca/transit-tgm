-- Verificarea de noapte: „autobuze în cursă” după ce am măsurat noi, nu după linia din sursă.
--
-- Din 9 dec 2026 sursa operatorului nu mai trimite linia pentru ~99% din poziții (385.027 din 388.251). Verificarea alegea
-- autobuzele după linia din sursă, așa că a găsit „doar 6 autobuze în cursă” (alarmă falsă, afișată și pe pagina
-- Punctualitate), iar intervalele GPS erau calculate pe 6 autobuze. În realitate am urmărit 103 autobuze pe curse.
-- Acum: un autobuz e „în cursă” dacă are cel puțin o trecere prin stație în ziua respectivă (potrivirea noastră),
-- indiferent ce trimite sursa.

do $do$
declare d text;
begin
  d := pg_get_functiondef('public.quality_check_day(date,boolean)'::regprocedure);
  if strpos(d, 'sp.service_date = p_day)') = 0 then
    d := replace(d, $a$and route_id is not null and route_id <> '0' and route_id not like 'NO\_%'$a$,
                    $a$and vehicle_id in (select distinct sp.vehicle_id from stop_passages sp where sp.service_date = p_day)$a$);
    if strpos(d, 'sp.service_date = p_day)') = 0 then raise exception 'quality_check_day: marcaj negăsit'; end if;
    execute d;
  end if;
end $do$;
