-- Transit TGM – modulul de raportare, partea 7: păstrarea datelor.
--   * trecerile brute (stop_passages): passages_keep_days (90), doar pentru zilele cu agregare finală;
--   * agregările zilnice (rpt_*_day): daily_keep_days (400), doar dacă luna lor e finală și are agregarea lunară;
--   * agregările lunare și calitatea pe zile: nelimitat.
-- Estimare: ~1 MB/zi în agregările zilnice, ~0,6 MB/lună în cele lunare.

insert into public.rpt_settings (key, value, unit, description) values
  ('daily_keep_days', 400, 'zile', 'Agregările zilnice se păstrează atâtea zile (lunile încheiate rămân în agregările lunare)')
on conflict (key) do nothing;

create or replace function public.rpt_retention() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  today  date := (now() at time zone 'Europe/Bucharest')::date;
  v_keep int  := rpt_setting('passages_keep_days');
  v_dkeep int := rpt_setting('daily_keep_days');
  n1 int; n2 int; n3 int; n4 int;
begin
  delete from stop_passages sp
   where sp.service_date < today - v_keep
     and exists (select 1 from rpt_day_quality q where q.service_date = sp.service_date and q.is_final);
  get diagnostics n1 = row_count;

  delete from rpt_route_hour_day d
   where d.service_date < today - v_dkeep
     and exists (select 1 from rpt_month_status m where m.month = date_trunc('month', d.service_date)::date and m.is_final);
  get diagnostics n2 = row_count;
  delete from rpt_stop_day d
   where d.service_date < today - v_dkeep
     and exists (select 1 from rpt_month_status m where m.month = date_trunc('month', d.service_date)::date and m.is_final);
  get diagnostics n3 = row_count;
  delete from rpt_trip_day d
   where d.service_date < today - v_dkeep
     and exists (select 1 from rpt_month_status m where m.month = date_trunc('month', d.service_date)::date and m.is_final);
  get diagnostics n4 = row_count;

  return jsonb_build_object('deleted_passages', n1, 'deleted_route_hour_days', n2, 'deleted_stop_days', n3,
                            'deleted_trip_days', n4, 'keep_days', v_keep, 'daily_keep_days', v_dkeep);
end $$;
revoke all on function public.rpt_retention() from public, anon, authenticated;

-- Pentru perioade mai vechi decât detaliul zilnic, raportul se face doar pe luni întregi (altfel ar ieși incomplet fără să se vadă).
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_report(date,date,text,integer,text)'::regprocedure);
  if strpos(d, 'daily_keep_days') = 0 then
    d := replace(d,
      '  if p_to - p_from > 400 then raise exception ''Intervalul maxim este de 400 de zile''; end if;',
      '  if p_to - p_from > 400 then raise exception ''Intervalul maxim este de 400 de zile''; end if;' || chr(10) ||
      '  if p_from < today - rpt_setting(''daily_keep_days'')::int' || chr(10) ||
      '     and (p_from <> date_trunc(''month'', p_from)::date or p_to <> (date_trunc(''month'', p_to) + interval ''1 month - 1 day'')::date) then' || chr(10) ||
      '    raise exception ''Pentru perioade mai vechi de % zile, raportul se face pe luni întregi (detaliul zilnic nu se mai păstrează).'', rpt_setting(''daily_keep_days'');' || chr(10) ||
      '  end if;');
    if strpos(d, 'daily_keep_days') = 0 then raise exception 'marker not found'; end if;
    execute d;
  end if;
end $do$;
