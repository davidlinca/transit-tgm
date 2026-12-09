-- Transit TGM – modulul de raportare, partea 5: stratul lunar + agregare sigură a histogramelor.
--
-- De ce: agregatul rpt_hist_sum (funcție SQL care întorcea un tablou nou la fiecare rând) ținea în memorie o copie pe rând;
-- pe un trimestru (~100k rânduri) a umplut memoria instanței și Postgres s-a repornit (9 dec 2026, 21:45, ~2 min fără colectare).
-- Acum:
--   * histogramele se adună cu unnest + sum (nativ, în flux, fără copii);
--   * lunile încheiate au agregări lunare (rpt_*_month) → un trimestru citește ~3k rânduri în loc de ~100k;
--   * sursele rpt_*_src(p_from, p_to) folosesc lunile complete din stratul lunar și zilele rămase din cel zilnic.

drop aggregate if exists public.rpt_hist_sum(smallint[]);
drop function if exists public.rpt_hist_add(int[], smallint[]);

create table if not exists public.rpt_route_hour_month (
  month         date not null,
  route_id      text not null,
  direction_id  smallint not null,
  hour          smallint not null,
  day_type      text not null,
  n_passages    bigint not null,
  n_eligible    bigint not null,
  n_inferred    bigint not null,
  hist          int[] not null,
  hw_pairs      bigint not null,
  hw_regular    bigint not null,
  hw_sum_act    bigint not null,
  hw_sum_act2   bigint not null,
  hw_sum_sch    bigint not null,
  hw_sum_sch2   bigint not null,
  primary key (month, route_id, direction_id, hour, day_type)
);
alter table public.rpt_route_hour_month enable row level security;

create table if not exists public.rpt_stop_month (
  month         date not null,
  route_id      text not null,
  direction_id  smallint not null,
  stop_id       text not null,
  day_type      text not null,
  n_eligible    bigint not null,
  hist          int[] not null,
  primary key (month, route_id, direction_id, stop_id, day_type)
);
alter table public.rpt_stop_month enable row level security;

create table if not exists public.rpt_trip_month (
  month         date not null,
  route_id      text not null,
  direction_id  smallint not null,
  day_type      text not null,
  sched         bigint not null,
  realized      bigint not null,
  partial       bigint not null,
  unobserved    bigint not null,
  suspect       bigint not null,
  observed      bigint not null,
  extra         bigint not null,
  multi         bigint not null,
  km_sched      numeric not null,
  km_real       numeric not null,
  km_obs        numeric not null,
  dep_hist      int[] not null,
  primary key (month, route_id, direction_id, day_type)
);
alter table public.rpt_trip_month enable row level security;

-- Starea unei luni: câte zile conține agregarea lunară. O lună se folosește doar dacă are toate zilele cu date.
create table if not exists public.rpt_month_status (
  month     date primary key,
  days      int not null,
  is_final  boolean not null,
  built_at  timestamptz not null default now()
);
alter table public.rpt_month_status enable row level security;

create or replace function public.rpt_rollup_month(p_day date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  m     date := date_trunc('month', p_day)::date;
  m_end date := (date_trunc('month', p_day) + interval '1 month - 1 day')::date;
  today date := (now() at time zone 'Europe/Bucharest')::date;
  v_days int; v_final boolean; a int; b int; c int;
begin
  delete from rpt_route_hour_month where month = m;
  delete from rpt_stop_month       where month = m;
  delete from rpt_trip_month       where month = m;

  insert into rpt_route_hour_month
  with d as (select * from rpt_route_hour_day where service_date between m and m_end),
  s as (
    select route_id, direction_id, hour, day_type,
           sum(n_passages) np, sum(n_eligible) ne, sum(n_inferred) ni, sum(hw_pairs) hp, sum(hw_regular) hr,
           sum(hw_sum_act) sa, sum(hw_sum_act2) sa2, sum(hw_sum_sch) ss, sum(hw_sum_sch2) ss2
      from d group by 1, 2, 3, 4
  ),
  h as (
    select route_id, direction_id, hour, day_type, array_agg(sv order by i) as hist
      from (select route_id, direction_id, hour, day_type, u.i, sum(u.v)::int as sv
              from d, unnest(d.hist) with ordinality u(v, i) group by 1, 2, 3, 4, 5) z
     group by 1, 2, 3, 4
  )
  select m, s.route_id, s.direction_id, s.hour, s.day_type, s.np, s.ne, s.ni, h.hist,
         s.hp, s.hr, s.sa, s.sa2, s.ss, s.ss2
    from s join h using (route_id, direction_id, hour, day_type);
  get diagnostics a = row_count;

  insert into rpt_stop_month
  with d as (select * from rpt_stop_day where service_date between m and m_end)
  select m, route_id, direction_id, stop_id, day_type, sum(sv)::bigint, array_agg(sv order by i)
    from (select route_id, direction_id, stop_id, day_type, u.i, sum(u.v)::int as sv
            from d, unnest(d.hist) with ordinality u(v, i) group by 1, 2, 3, 4, 5) z
   group by 1, 2, 3, 4, 5;
  get diagnostics b = row_count;

  insert into rpt_trip_month
  select m, x.route_id, x.direction_id, x.day_type, x.sched, x.realized, x.partial, x.unobserved, x.suspect, x.observed,
         x.extra, x.multi, x.km_sched, x.km_real, x.km_obs, x.dep_hist
    from rpt_trip_src(m, m_end, true) x;
  get diagnostics c = row_count;

  select count(*) into v_days from rpt_day_quality where service_date between m and m_end;
  v_final := m_end < today
             and not exists (select 1 from rpt_day_quality where service_date between m and m_end and not is_final);
  insert into rpt_month_status (month, days, is_final, built_at) values (m, v_days, v_final, now())
  on conflict (month) do update set days = excluded.days, is_final = excluded.is_final, built_at = excluded.built_at;

  return jsonb_build_object('month', m, 'days', v_days, 'final', v_final, 'route_hours', a, 'stops', b, 'trip_groups', c);
end $$;

-- Lunile complete din intervalul cerut, care au agregarea lunară la zi.
create or replace function public.rpt_full_months(p_from date, p_to date) returns setof date
language sql stable set search_path = public as $$
  select ms.month
    from rpt_month_status ms
   where ms.month >= p_from
     and (ms.month + interval '1 month - 1 day')::date <= p_to
     and ms.days = (select count(*) from rpt_day_quality q
                     where q.service_date >= ms.month and q.service_date < ms.month + interval '1 month')
$$;

create or replace function public.rpt_rh_src(p_from date, p_to date)
returns table (route_id text, direction_id smallint, hour smallint, day_type text,
               n_passages bigint, n_eligible bigint, n_inferred bigint, hist int[],
               hw_pairs bigint, hw_regular bigint, hw_sum_act bigint, hw_sum_act2 bigint, hw_sum_sch bigint, hw_sum_sch2 bigint)
language sql stable set search_path = public as $$
  with fm as (select rpt_full_months(p_from, p_to) as month)
  select route_id, direction_id, hour, day_type, n_passages, n_eligible, n_inferred, hist,
         hw_pairs, hw_regular, hw_sum_act, hw_sum_act2, hw_sum_sch, hw_sum_sch2
    from rpt_route_hour_month where month in (select month from fm)
  union all
  select route_id, direction_id, hour, day_type, n_passages, n_eligible, n_inferred, hist::int[],
         hw_pairs, hw_regular, hw_sum_act, hw_sum_act2, hw_sum_sch, hw_sum_sch2
    from rpt_route_hour_day d
   where d.service_date between p_from and p_to
     and date_trunc('month', d.service_date)::date not in (select month from fm)
$$;

create or replace function public.rpt_stop_src(p_from date, p_to date)
returns table (route_id text, direction_id smallint, stop_id text, day_type text, n_eligible bigint, hist int[])
language sql stable set search_path = public as $$
  with fm as (select rpt_full_months(p_from, p_to) as month)
  select route_id, direction_id, stop_id, day_type, n_eligible, hist
    from rpt_stop_month where month in (select month from fm)
  union all
  select route_id, direction_id, stop_id, day_type, n_eligible, hist::int[]
    from rpt_stop_day d
   where d.service_date between p_from and p_to
     and date_trunc('month', d.service_date)::date not in (select month from fm)
$$;

-- Curse agregate pe linie × sens × tip zi. p_daily_only = true: doar din stratul zilnic (folosit la construirea lunii).
create or replace function public.rpt_trip_src(p_from date, p_to date, p_daily_only boolean default false)
returns table (route_id text, direction_id smallint, day_type text,
               sched bigint, realized bigint, partial bigint, unobserved bigint, suspect bigint, observed bigint,
               extra bigint, multi bigint, km_sched numeric, km_real numeric, km_obs numeric, dep_hist int[])
language sql stable set search_path = public as $$
  with fm as (select month from rpt_full_months(p_from, p_to) month where not p_daily_only),
  d as (
    select * from rpt_trip_day t
     where t.service_date between p_from and p_to
       and date_trunc('month', t.service_date)::date not in (select month from fm)
  ),
  agg as (
    select d.route_id, d.direction_id, d.day_type,
           count(*) filter (where status <> 'extra')                   as sched,
           count(*) filter (where status = 'realizata')                as realized,
           count(*) filter (where status = 'partiala')                 as partial,
           count(*) filter (where status = 'neobservata')              as unobserved,
           count(*) filter (where suspect)                             as suspect,
           count(*) filter (where status in ('realizata', 'partiala')) as observed,
           count(*) filter (where status = 'extra')                    as extra,
           count(*) filter (where vehicles > 1)                        as multi,
           coalesce(sum(km_sched) filter (where status <> 'extra'), 0) as km_sched,
           coalesce(sum(km_realized), 0)                               as km_real,
           coalesce(sum(km_observed), 0)                               as km_obs
      from d group by 1, 2, 3
  ),
  dep as (
    select d.route_id, d.direction_id, d.day_type, rpt_bin(d.first_dep_delay_s) as b, count(*)::int as c
      from d where d.first_dep_delay_s is not null group by 1, 2, 3, 4
  ),
  deph as (
    select a.route_id, a.direction_id, a.day_type, array_agg(coalesce(dep.c, 0) order by i) as dep_hist
      from agg a cross join generate_series(1, 83) i
      left join dep on dep.route_id = a.route_id and dep.direction_id = a.direction_id and dep.day_type = a.day_type and dep.b = i
     group by 1, 2, 3
  )
  select route_id, direction_id, day_type, sched, realized, partial, unobserved, suspect, observed, extra, multi,
         km_sched, km_real, km_obs, dep_hist
    from rpt_trip_month where month in (select month from fm)
  union all
  select a.route_id, a.direction_id, a.day_type, a.sched, a.realized, a.partial, a.unobserved, a.suspect, a.observed,
         a.extra, a.multi, a.km_sched, a.km_real, a.km_obs, h.dep_hist
    from agg a join deph h using (route_id, direction_id, day_type)
$$;
