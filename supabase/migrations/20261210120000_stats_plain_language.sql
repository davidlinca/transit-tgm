-- Transit TGM – paginile de statistică pentru personalul Transport Local.
--
-- 1. Fiecare indicator are, lângă denumirea formală (pentru ADITP), o denumire și o explicație în limbajul de zi cu zi
--    al dispeceratului. Explicațiile folosesc pragurile din rpt_settings ({late_min} etc.), deci rămân corecte dacă
--    pragurile se schimbă la alinierea cu Anexa 10.
-- 2. rpt_glossary(): definițiile și pragurile, pentru ambele pagini (o singură sursă).
-- 3. Reperul de comparație pe pagina Punctualitate: doar o zi cu ACELAȘI orar (aceleași servicii GTFS). Ex.: duminică nu se
--    compară cu sâmbătă, o sărbătoare nu se compară cu o zi lucrătoare.
-- 4. Fără date scrise de mână în mesaje („colectarea a început pe 7 dec”): prima zi cu date se citește din baza de date.

alter table public.rpt_indicators add column if not exists plain_name text;
alter table public.rpt_indicators add column if not exists plain_help text;

update public.rpt_indicators set plain_name = x.n, plain_help = x.h
  from (values
    ('punctualitate',      'Plecări la timp',
     'Plecări din stație cu cel mult {early_min} min mai devreme și cel mult {late_min} min mai târziu decât ora din orar.'),
    ('intarziere_mediana', 'Întârziere tipică',
     'Jumătate din plecări au întârziat mai puțin de atât, jumătate mai mult.'),
    ('intarziere_p90',     'Întârziere mare (1 din 10)',
     '1 din 10 plecări a întârziat mai mult de atât.'),
    ('curse_realizate',    'Curse efectuate (confirmate prin GPS)',
     'Curse în care am văzut autobuzul în cel puțin {trip_ratio_pct}% din stații. O cursă fără semnal GPS nu e socotită anulată, deci cifra reală poate fi mai mare.'),
    ('km_realizati',       'Kilometri efectuați (confirmați prin GPS)',
     'Lungimea traseelor pentru cursele efectuate, raportată la kilometrii programați.'),
    ('plecari_capat',      'Plecări la timp de la capăt',
     'Plecarea din prima stație a cursei: cel mult {term_early_min} min mai devreme și cel mult {term_late_min} min mai târziu decât orarul.'),
    ('regularitate',       'Intervale păstrate (linii dese)',
     'Pe liniile cu autobuz la cel mult {headway_min} min: cât de des intervalul dintre două autobuze a rămas aproape de cel din orar (între jumătate și o dată și jumătate).'),
    ('acoperire_gps',      'Curse văzute prin GPS',
     'Cât din cursele programate am putut urmări. Cu cât e mai mare, cu atât celelalte cifre sunt mai sigure.'),
    ('reclamatii_termen',  'Reclamații rezolvate în termen',
     'Reclamații care au primit răspuns în cel mult {complaint_days} de zile.')
  ) as x(code, n, h)
 where rpt_indicators.code = x.code;

-- minute scrise românește: 60 → „1”, 90 → „1,5”
create or replace function public.rpt_min_txt(p_seconds numeric) returns text
language sql immutable set search_path = public as $$
  select replace(trim_scale(round(p_seconds / 60.0, 1))::text, '.', ',')
$$;

create or replace function public.rpt_fill(p_text text) returns text
language sql stable set search_path = public as $$
  select replace(replace(replace(replace(replace(replace(replace(p_text,
           '{early_min}',      rpt_min_txt(rpt_setting('early_s'))),
           '{late_min}',       rpt_min_txt(rpt_setting('late_s'))),
           '{term_early_min}', rpt_min_txt(rpt_setting('term_early_s'))),
           '{term_late_min}',  rpt_min_txt(rpt_setting('term_late_s'))),
           '{headway_min}',    rpt_min_txt(rpt_setting('headway_max_s'))),
           '{trip_ratio_pct}', round(rpt_setting('trip_complete_ratio') * 100)::text),
           '{complaint_days}', rpt_setting('complaint_days')::int::text)
$$;

create or replace function public.rpt_glossary() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'settings', jsonb_build_object(
       'early_s', rpt_setting('early_s'), 'late_s', rpt_setting('late_s'), 'max_gap_s', rpt_setting('max_gap_s'),
       'early_min', rpt_min_txt(rpt_setting('early_s')), 'late_min', rpt_min_txt(rpt_setting('late_s')),
       'trip_complete_ratio', rpt_setting('trip_complete_ratio'), 'headway_max_s', rpt_setting('headway_max_s')),
    'indicators', (select jsonb_object_agg(code, jsonb_build_object(
                      'name', name, 'plain_name', coalesce(plain_name, name), 'plain_help', rpt_fill(plain_help),
                      'unit', unit, 'higher_is_better', higher_is_better))
                     from rpt_indicators where active),
    'first_data_day', (select min(service_date) from rpt_day_quality),
    'last_final_day', (select max(service_date) from rpt_day_quality where is_final))
$$;
revoke all on function public.rpt_glossary() from public;
grant execute on function public.rpt_glossary() to anon, authenticated;

-- aceleași servicii GTFS = același orar
create or replace function public.rpt_same_timetable(p_a date, p_b date) returns boolean
language sql stable set search_path = public as $$
  select coalesce((select array_agg(s order by s) from rpt_service_ids(p_a) s)
                  = (select array_agg(s order by s) from rpt_service_ids(p_b) s), false)
$$;

create or replace function public.punctuality_overview(p_period text default 'azi')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  today  date := (now() at time zone 'Europe/Bucharest')::date;
  nowt   time := date_trunc('minute', (now() at time zone 'Europe/Bucharest')::time);
  zile   text[] := array['luni', 'marți', 'miercuri', 'joi', 'vineri', 'sâmbătă', 'duminică'];
  luni   text[] := array['ianuarie', 'februarie', 'martie', 'aprilie', 'mai', 'iunie', 'iulie', 'august',
                         'septembrie', 'octombrie', 'noiembrie', 'decembrie'];
  first_day date := (select least((select min(service_date) from rpt_day_quality), (select min(service_date) from stop_passages)));
  cf date; ct date; untl time; cur jsonb; base jsonb; bf date; bt date; blabel text; bkind text; why text; cand record;
  days_data int; min_cov numeric := 60;
begin
  if p_period = 'azi' then
    cf := today; ct := today; untl := nowt;
  elsif p_period = 'ieri' then
    cf := today - 1; ct := today - 1;
  elsif p_period = '7zile' then
    cf := today - 7; ct := today - 1;
  else
    raise exception 'Perioadă necunoscută: % (azi, ieri, 7zile)', p_period;
  end if;
  cur := punctuality_summary(cf, ct, untl);
  select count(distinct service_date) into days_data from stop_passages where service_date between cf and ct;

  if p_period in ('azi', 'ieri') then
    -- 1. aceeași zi a săptămânii de acum 7 zile; 2. ziua dinainte – doar cu același orar și cu GPS pe ≥ 60% din curse
    for cand in
      select cf - 7 as d, 'week' as kind
      union all
      select cf - 1, 'prev'
    loop
      continue when not rpt_same_timetable(cand.d, cf);
      base := punctuality_summary(cand.d, cand.d, untl);
      if coalesce((base->>'coverage_pct')::numeric, 0) >= min_cov and (base->>'passages')::int > 0 then
        bf := cand.d; bt := cand.d; bkind := cand.kind;
        blabel := case when cand.kind = 'prev' and p_period = 'azi' then 'ieri'
                       when cand.kind = 'prev' then 'alaltăieri'
                       else format('%s, %s %s', zile[extract(isodow from cand.d)::int], extract(day from cand.d), luni[extract(month from cand.d)::int]) end;
        exit;
      end if;
      base := null;
    end loop;
    if base is null then
      why := case when first_day is not null and cf - 7 < first_day
                  then format('Încă nu avem o zi comparabilă: datele încep pe %s %s, iar ziua de dinainte are alt orar sau prea puține curse văzute prin GPS.',
                              extract(day from first_day), luni[extract(month from first_day)::int])
                  else 'Nu avem o zi comparabilă: aceeași zi de săptămâna trecută și ziua de dinainte au alt orar sau prea puține curse văzute prin GPS.' end;
    end if;
  else
    base := punctuality_summary(cf - 7, ct - 7, null);
    if coalesce((base->>'coverage_pct')::numeric, 0) >= min_cov and (base->>'passages')::int > 0 then
      bf := cf - 7; bt := ct - 7; bkind := 'prev7'; blabel := 'cele 7 zile dinainte';
    else
      base := null;
      why := format('Datele încep pe %s %s, așa că nu avem încă 7 zile anterioare complete.',
                    extract(day from first_day), luni[extract(month from first_day)::int]);
    end if;
  end if;

  return jsonb_build_object(
    'period', p_period, 'from', cf, 'to', ct, 'until', to_char(untl, 'HH24:MI'),
    'days', ct - cf + 1, 'days_with_data', days_data, 'first_data_day', first_day,
    'label', case p_period
               when 'azi'  then format('%s, %s %s', initcap(zile[extract(isodow from cf)::int]), extract(day from cf), luni[extract(month from cf)::int])
               when 'ieri' then format('Ieri, %s %s %s', zile[extract(isodow from cf)::int], extract(day from cf), luni[extract(month from cf)::int])
               else format('%s %s – %s %s', extract(day from cf), luni[extract(month from cf)::int], extract(day from ct), luni[extract(month from ct)::int]) end,
    'current', cur,
    'baseline', base, 'baseline_kind', bkind, 'baseline_label', blabel, 'baseline_from', bf, 'baseline_to', bt,
    'baseline_missing_reason', why);
end $$;
revoke all on function public.punctuality_overview(text) from public;
grant execute on function public.punctuality_overview(text) to anon, authenticated;

-- rpt_report: denumirile pentru personal în fiecare indicator, prima / ultima zi cu date în meta,
-- și mesajul despre zilele lipsă fără dată scrisă de mână.
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.rpt_report(date,date,text,integer,text)'::regprocedure);
  if strpos(d, 'plain_name') = 0 then
    d := replace(d, $a$'code', i.code, 'name', i.name,$a$,
                    $a$'code', i.code, 'name', i.name, 'plain_name', coalesce(i.plain_name, i.name), 'plain_help', rpt_fill(i.plain_help),$a$);
    d := replace(d, $a$'generated_at', now(),$a$,
                    $a$'generated_at', now(), 'first_data_day', (select min(service_date) from rpt_day_quality), 'last_data_day', (select max(service_date) from rpt_day_quality),$a$);
    d := regexp_replace(d, 'if q\.days_data < expected then.*?end if;',
      $b$if q.days_data < expected then
    warnings := warnings || to_jsonb(case
      when p_from < (select min(service_date) from rpt_day_quality)
        then format('Lipsesc datele pentru %s din %s zile: colectarea a început pe %s.', expected - q.days_data, expected,
                    to_char((select min(service_date) from rpt_day_quality), 'DD.MM.YYYY'))
      else format('Lipsesc datele pentru %s din %s zile: colectarea a fost întreruptă.', expected - q.days_data, expected) end);
  end if;$b$);
    if strpos(d, 'plain_name') = 0 or strpos(d, 'last_data_day') = 0 or strpos(d, 'colectarea a fost întreruptă.') = 0 then
      raise exception 'rpt_report: un marcaj nu a fost găsit';
    end if;
    execute d;
  end if;
end $do$;
