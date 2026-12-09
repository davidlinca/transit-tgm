-- Transit TGM – modulul de raportare, partea 8: sumarul săptămânal spune când săptămâna are date parțiale.
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_weekly_digest(date)'::regprocedure);
  if strpos(d, 'Atenție: date pentru') = 0 then
    d := replace(d,
      '  if jsonb_array_length(routes->''degraded'') > 0 then',
      '  if (cur->''period''->>''days_with_data'')::int < 7 then' || chr(10) ||
      '    head := head || to_jsonb(format(''Atenție: date pentru %s din 7 zile – cifrele săptămânii sunt parțiale.'', cur->''period''->>''days_with_data''));' || chr(10) ||
      '  end if;' || chr(10) ||
      '  if jsonb_array_length(routes->''degraded'') > 0 then');
    if strpos(d, 'Atenție: date pentru') = 0 then raise exception 'marker not found'; end if;
    execute d;
  end if;
end $do$;
