-- Întreținere (8 dec): indexul pe (trip_id, gps_ts) din positions nu e folosit de nicio interogare (0 citiri),
-- dar costă la fiecare inserare (~25 de poziții la 10 s) și ~9 MB.
drop index if exists public.positions_trip_ts_idx;
