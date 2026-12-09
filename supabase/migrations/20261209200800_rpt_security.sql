-- Transit TGM – modulul de raportare, partea 9: securitate.
-- Registrul de reclamații: scrierea doar prin rolul de serviciu până există conturi cu roluri (operator / dispecer).
revoke execute on function public.rpt_complaint_register(text, text, text, text, text, timestamptz, jsonb, timestamptz) from authenticated;
revoke execute on function public.rpt_complaint_answer(bigint, text, timestamptz) from authenticated;
alter function public.rpt_prev_period(date, date) set search_path = public;
alter function public.rpt_hist_pct(int[], numeric) set search_path = public;
alter function public.rpt_hist_split(int[], int, int) set search_path = public;
alter function public.rpt_bin(int) set search_path = public;
