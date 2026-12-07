-- Ordinea stațiilor pe trasee + verificarea poziției față de drum (aplicat deja pe proiect)
create table public.gtfs_shape_stops (
  shape_id text not null,
  stop_sequence int not null,
  stop_id text not null,
  along_m real not null,          -- distanța de la începutul traseului
  offset_m real not null,         -- distanța față de traseu: + dreapta, − stânga (sensul de mers)
  primary key (shape_id, stop_sequence)
);
alter table public.gtfs_shape_stops enable row level security;
create policy "gtfs_shape_stops citire publica" on public.gtfs_shape_stops for select to anon, authenticated using (true);

-- Poziția de afișare; coordonatele originale GTFS rămân în lat/lon
alter table public.gtfs_stops
  add column display_lat double precision,
  add column display_lon double precision,
  add column side_status text;   -- ok | inversat_cu_perechea | fara_pereche | neclar | fara_traseu
