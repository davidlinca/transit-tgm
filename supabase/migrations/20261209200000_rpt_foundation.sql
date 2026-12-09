-- Transit TGM – modulul de raportare, partea 1: setări, catalogul indicatorilor, agregări zilnice.
-- Principii:
--   * Rapoartele pe lună / trimestru citesc DOAR din agregări (rpt_*_day), nu din pozițiile brute.
--   * O zi „finală” nu se mai recalculează (raport apărabil, cifre stabile) decât cu p_force.
--   * „Neobservat” ≠ „anulat”: o cursă fără GPS e raportată ca neobservată.
--   * Pragurile și formulele sunt configurabile (rpt_settings / rpt_indicators) – se aliniază la Anexa 10.

-- 1. Setări (praguri). Valorile în secunde trebuie să fie multipli de 30 (rezoluția histogramei).
create table if not exists public.rpt_settings (
  key          text primary key,
  value        numeric not null,
  unit         text,
  description  text not null,
  contract_ref text,
  updated_at   timestamptz not null default now()
);
alter table public.rpt_settings enable row level security;

insert into public.rpt_settings (key, value, unit, description) values
  ('early_s',             60,  's',     'Devreme = trecere cu mai mult de atâtea secunde înainte de orar'),
  ('late_s',              180, 's',     'Târziu = trecere cu mai mult de atâtea secunde după orar'),
  ('max_gap_s',           60,  's',     'O trecere intră în punctualitate doar dacă pozițiile GPS dintre care e interpolată sunt la cel mult atâtea secunde'),
  ('include_inferred',    1,   'bool',  '1 = includem cursele potrivite de noi (feed-ul nu dă cursa corectă); 0 = doar cursele confirmate de feed'),
  ('trip_complete_ratio', 0.8, 'ratio', 'Cursă realizată = cel puțin această fracție din stații observate prin GPS'),
  ('term_early_s',        60,  's',     'Plecare de la capăt devreme = mai mult de atâtea secunde înainte de orar'),
  ('term_late_s',         180, 's',     'Plecare de la capăt târziu = mai mult de atâtea secunde după orar'),
  ('headway_max_s',       720, 's',     'Regularitatea se calculează doar unde intervalul programat e de cel mult atâtea secunde (frecvență mare)'),
  ('regular_low',         0.5, 'ratio', 'Interval regulat = între regular_low × și regular_high × intervalul programat'),
  ('regular_high',        1.5, 'ratio', 'Vezi regular_low'),
  ('min_passages_rank',   200, 'n',     'Minimul de treceri ca o linie / oră să intre în topurile de probleme'),
  ('min_passages_stop',   30,  'n',     'Minimul de treceri ca o stație să intre în topul stațiilor întârziate'),
  ('degrade_pp',          5,   'pp',    'Sumarul săptămânal semnalează o linie / oră dacă punctualitatea scade cu cel puțin atâtea puncte procentuale'),
  ('complaint_days',      30,  'zile',  'Termenul de răspuns la reclamații (zile calendaristice)'),
  ('passages_keep_days',  90,  'zile',  'Trecerile brute prin stații se păstrează atâtea zile; agregările rămân nelimitat')
on conflict (key) do nothing;

create or replace function public.rpt_setting(p_key text) returns numeric
language sql stable set search_path = public as $$
  select value from rpt_settings where key = p_key
$$;

-- 2. Catalogul indicatorilor. Când avem Anexa 10: denumire, formulă, contract_ref și țintă se actualizează aici.
create table if not exists public.rpt_indicators (
  code             text primary key,
  name             text not null,
  formula          text not null,
  source           text not null,
  unit             text not null,          -- '%', 's', 'km', 'n'
  higher_is_better boolean not null,
  granularity      text not null,
  contract_ref     text,                   -- ex. „Anexa 10, pct. 3.2” – necompletat până primim Anexa 10
  target           numeric,                -- ținta contractuală, dacă există
  sort             int not null,
  active           boolean not null default true,
  note             text
);
alter table public.rpt_indicators enable row level security;

insert into public.rpt_indicators (code, name, formula, source, unit, higher_is_better, granularity, sort, note) values
  ('punctualitate', 'Punctualitate în stații',
   'treceri la timp (între −early_s și +late_s față de orar) / treceri măsurate', 'GPS + GTFS stop_times', '%', true,
   'linie, oră, tip zi, stație', 10, null),
  ('intarziere_mediana', 'Întârziere mediană', 'mediana (ora reală − ora din orar), pe trecerile măsurate', 'GPS + GTFS stop_times', 's', false,
   'linie, oră', 20, 'Rezoluție 30 s pe perioade agregate'),
  ('intarziere_p90', 'Întârziere p90', 'percentila 90 a (ora reală − ora din orar)', 'GPS + GTFS stop_times', 's', false,
   'linie, oră', 30, 'Rezoluție 30 s pe perioade agregate'),
  ('curse_realizate', 'Curse realizate (confirmate GPS)',
   'curse cu ≥ trip_complete_ratio din stații observate / curse programate', 'GPS + GTFS trips + calendar', '%', true,
   'linie, zi', 40, 'Limită inferioară: o cursă fără GPS nu înseamnă o cursă anulată'),
  ('km_realizati', 'Km realizați (confirmați GPS)',
   'Σ lungimea traseului pentru cursele realizate / Σ lungimea pentru cursele programate', 'GTFS shapes + curse realizate', '%', true,
   'linie, lună', 50, 'Valoarea absolută în km e în câmpul numerator'),
  ('plecari_capat', 'Plecări la timp de la capăt',
   'plecări de la prima stație între −term_early_s și +term_late_s / plecări măsurate', 'GPS + GTFS stop_times (prima stație)', '%', true,
   'linie, oră', 60, null),
  ('regularitate', 'Regularitate (linii cu frecvență mare)',
   'intervale reale între regular_low× și regular_high× intervalul programat / intervale măsurate (unde intervalul programat ≤ headway_max_s)',
   'GPS', '%', true, 'linie, oră', 70, 'Timpul de așteptare suplimentar (EWT) e în câmpul extra'),
  ('acoperire_gps', 'Acoperire GPS', 'curse cu cel puțin o trecere observată / curse programate', 'GPS + GTFS', '%', true,
   'linie, zi', 80, 'Indicator de calitate a datelor'),
  ('reclamatii_termen', 'Reclamații rezolvate în termen',
   'reclamații răspunse în ≤ complaint_days / reclamații al căror termen a expirat sau care au primit răspuns', 'Registrul de reclamații', '%', true,
   'lună', 90, 'Faza 3 – disponibil după ce registrul e folosit')
on conflict (code) do nothing;

-- 3. Zilele de serviciu
create or replace function public.rpt_service_ids(p_day date) returns setof text
language sql stable set search_path = public as $$
  select c.service_id
    from gtfs_calendar c
   where p_day between c.start_date and c.end_date
     and c.days[extract(isodow from p_day)::int]
     and not exists (select 1 from gtfs_calendar_dates x
                      where x.service_id = c.service_id and x.date = p_day and x.exception_type = 2)
  union
  select x.service_id from gtfs_calendar_dates x where x.date = p_day and x.exception_type = 1
$$;

-- Tipul zilei după serviciul care circulă efectiv (o sărbătoare în timpul săptămânii cu orar de weekend = weekend).
create or replace function public.rpt_day_type(p_day date) returns text
language sql stable set search_path = public as $$
  select case
           when not exists (select 1 from rpt_service_ids(p_day)) then 'fara_serviciu'
           when exists (select 1 from rpt_service_ids(p_day) s join gtfs_calendar c on c.service_id = s
                         where true = any (c.days[1:5])) then 'lucru'
           when exists (select 1 from rpt_service_ids(p_day) s join gtfs_calendar c on c.service_id = s) then 'weekend'
           else case when extract(isodow from p_day) >= 6 then 'weekend' else 'lucru' end
         end
$$;

-- 4. Histograma întârzierilor: 83 de compartimente de 30 s, de la < −600 s la > 1800 s.
--    Întârziere negativă: [30k, 30k+30); zero: {0}; pozitivă: (30k−30, 30k].
--    Așa, „la timp” = [−early_s, +late_s] (închis la ambele capete, ca în pagina Punctualitate) se numără EXACT
--    pentru orice prag multiplu de 30 s.
create or replace function public.rpt_bin(p_delay int) returns int
language sql immutable as $$
  select least(greatest(case when p_delay < 0 then floor(p_delay / 30.0)::int else ceil(p_delay / 30.0)::int end, -21), 61) + 22
$$;

create or replace function public.rpt_hist_add(s int[], v smallint[]) returns int[]
language sql immutable as $$
  select case when v is null then s
              when s is null then v::int[]
              else (select array_agg(coalesce(a, 0) + coalesce(b, 0) order by i)
                      from unnest(s, v::int[]) with ordinality u(a, b, i)) end
$$;

drop aggregate if exists public.rpt_hist_sum(smallint[]);
create aggregate public.rpt_hist_sum(smallint[]) (sfunc = public.rpt_hist_add, stype = int[]);

-- împărțire devreme / la timp / târziu
create or replace function public.rpt_hist_split(h int[], p_early_s int, p_late_s int,
  out early int, out on_time int, out late int, out total int)
language sql immutable as $$
  select coalesce(sum(v) filter (where i - 22 <= -(p_early_s / 30) - 1), 0)::int,
         coalesce(sum(v) filter (where i - 22 > -(p_early_s / 30) - 1 and i - 22 < p_late_s / 30 + 1), 0)::int,
         coalesce(sum(v) filter (where i - 22 >= p_late_s / 30 + 1), 0)::int,
         coalesce(sum(v), 0)::int
    from unnest(h) with ordinality u(v, i)
$$;

-- percentilă din histogramă (interpolare liniară în compartiment)
create or replace function public.rpt_hist_pct(h int[], p numeric) returns numeric
language plpgsql immutable as $$
declare n numeric; target numeric; cum numeric := 0; c numeric; k int; lo numeric; hi numeric;
begin
  select sum(v) into n from unnest(h) v;
  if n is null or n = 0 then return null; end if;
  target := p * n;
  for i in 1 .. array_length(h, 1) loop
    c := coalesce(h[i], 0);
    if c > 0 and cum + c >= target then
      k := i - 22;
      if k < 0 then lo := 30 * k; hi := 30 * k + 30;
      elsif k = 0 then lo := 0; hi := 0;
      else lo := 30 * k - 30; hi := 30 * k; end if;
      if k = -21 then lo := -900; hi := -600; end if;
      if k = 61 then lo := 1800; hi := 2400; end if;
      return round(lo + (hi - lo) * (target - cum) / c, 1);
    end if;
    cum := cum + c;
  end loop;
  return null;
end $$;

-- 5. Agregările zilnice
create table if not exists public.rpt_trip_day (
  service_date      date not null,
  trip_id           text not null,
  route_id          text not null,
  direction_id      smallint not null,
  shape_id          text,
  sched_start       timestamptz,
  day_type          text not null,
  stops_total       int,
  stops_observed    int not null default 0,
  stops_eligible    int not null default 0,
  coverage          numeric(4,3),
  status            text not null check (status in ('realizata', 'partiala', 'neobservata', 'extra')),
  suspect           boolean not null default false,   -- neobservată între două curse realizate ale aceleiași linii: de verificat cu operatorul
  vehicles          int not null default 0,
  match             text,                              -- gtfs / inferat / mixt
  km_sched          numeric(8,3),
  km_observed       numeric(8,3),
  km_realized       numeric(8,3),
  first_dep_delay_s int,                               -- plecarea de la prima stație, dacă e măsurată
  is_final          boolean not null default false,
  computed_at       timestamptz not null default now(),
  primary key (service_date, trip_id)
);
create index if not exists rpt_trip_day_route_idx on public.rpt_trip_day (route_id, service_date);
alter table public.rpt_trip_day enable row level security;

create table if not exists public.rpt_route_hour_day (
  service_date  date not null,
  route_id      text not null,
  direction_id  smallint not null,
  hour          smallint not null,
  day_type      text not null,
  n_passages    int not null,       -- toate trecerile
  n_eligible    int not null,       -- cele care intră în punctualitate (gps_gap_s ≤ max_gap_s)
  n_inferred    int not null,       -- treceri pe curse potrivite de noi
  hist          smallint[] not null,
  hw_pairs      int not null default 0,
  hw_regular    int not null default 0,
  hw_sum_act    bigint not null default 0,
  hw_sum_act2   bigint not null default 0,
  hw_sum_sch    bigint not null default 0,
  hw_sum_sch2   bigint not null default 0,
  is_final      boolean not null default false,
  primary key (service_date, route_id, direction_id, hour)
);
create index if not exists rpt_route_hour_day_route_idx on public.rpt_route_hour_day (route_id, service_date);
alter table public.rpt_route_hour_day enable row level security;

create table if not exists public.rpt_stop_day (
  service_date  date not null,
  route_id      text not null,
  direction_id  smallint not null,
  stop_id       text not null,
  day_type      text not null,
  n_eligible    int not null,
  hist          smallint[] not null,
  is_final      boolean not null default false,
  primary key (service_date, route_id, direction_id, stop_id)
);
alter table public.rpt_stop_day enable row level security;

create table if not exists public.rpt_day_quality (
  service_date  date primary key,
  day_type      text not null,
  metrics       jsonb not null,
  is_final      boolean not null default false,
  computed_at   timestamptz not null default now()
);
alter table public.rpt_day_quality enable row level security;

-- Atributele stațiilor (UAT pentru filtrul metropolitan). Se completează când avem limitele UAT.
create table if not exists public.rpt_stop_attributes (
  stop_id text primary key,
  uat     text
);
alter table public.rpt_stop_attributes enable row level security;
