-- Datele publice de transport se citesc prin RLS (doar citire), iar funcțiile/view-ul rulează cu drepturile apelantului.
create policy "citire publica" on public.gtfs_stop_times for select to anon, authenticated using (true);
create policy "citire publica" on public.gtfs_calendar for select to anon, authenticated using (true);
create policy "citire publica" on public.gtfs_calendar_dates for select to anon, authenticated using (true);
create policy "citire publica" on public.vehicle_progress for select to anon, authenticated using (true);

alter function public.stop_arrivals(text, text, integer, integer) security invoker;
alter function public.list_platforms(text[]) security invoker;
alter function public.nearby_platforms(double precision, double precision, integer, integer) security invoker;
grant execute on function public.active_service_days(timestamptz) to anon, authenticated;
grant execute on function public.platform_for(text, text, text) to anon, authenticated;
alter view public.vehicles_live set (security_invoker = on);
