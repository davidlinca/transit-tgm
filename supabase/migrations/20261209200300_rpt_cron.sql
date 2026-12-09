-- Transit TGM – modulul de raportare, partea 4: programarea.
-- Orele sunt UTC (01:35 UTC = 03:35 ora României iarna, 04:35 vara) – după ultimele curse și după importul GTFS de noapte.
-- Doar noaptea: agregarea unei zile durează ~5–40 s pe instanța actuală; rulată ziua, ar concura cu colectorul de la 10 s.

select cron.unschedule(jobname) from cron.job where jobname in ('rpt-rollup', 'rpt-retention');

select cron.schedule('rpt-rollup', '35 1 * * *',
  $$set statement_timeout = '10min'; select public.rpt_rollup_day(((now() at time zone 'Europe/Bucharest')::date - 1), true);$$);

select cron.schedule('rpt-retention', '58 1 * * 0',
  $$set statement_timeout = '10min'; select public.rpt_retention();$$);
