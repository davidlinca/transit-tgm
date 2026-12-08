-- Alerte pe telefon când datele nu mai vin (punctul 1 din lista de lucru, 8 dec).
--
-- Verificare la fiecare minut, doar în programul autobuzelor (05:00–23:30, ora României):
--   colector – niciun apel reușit al colectorului de 5 min (problema e la noi: cron, funcție, eroare)
--   feed     – colectorul merge, dar nicio poziție GPS nouă de 5 min (feed-ul operatorului tace)
--   flota    – 06:30–21:00: sub 30 de autobuze cu GPS proaspăt, 10 min la rând (feed parțial)
-- Fiecare problemă = un incident: o notificare la început, una la rezolvare (cu durata). Fără repetări.
--
-- Notificările merg prin ntfy.sh (aplicație gratuită, fără cont): David se abonează în aplicația ntfy la
-- subiectul din app_settings('ntfy_topic'). Subiectul e secret (oricine îl știe poate citi notificările);
-- tabelul nu are politici publice, deci nu se vede din API. Mesajele nu conțin date personale.

create table if not exists public.app_settings (
  key text primary key,
  value text not null
);
alter table public.app_settings enable row level security;   -- fără politici: doar serverul îl citește

insert into public.app_settings (key, value) values ('ntfy_topic', 'transit-tgm-425d9377b3801c8a')
on conflict (key) do nothing;

create table if not exists public.collector_incidents (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('colector', 'feed', 'flota')),
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  detail text
);
alter table public.collector_incidents enable row level security;
create unique index if not exists collector_incidents_open on public.collector_incidents (kind) where ended_at is null;

create or replace function public.notify_phone(p_title text, p_message text, p_priority int default 3, p_tags text default 'bus')
 returns void language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_topic text;
begin
  select value into v_topic from app_settings where key = 'ntfy_topic';
  if v_topic is null then return; end if;
  perform net.http_post(
    url := 'https://ntfy.sh/',
    body := jsonb_build_object('topic', v_topic, 'title', p_title, 'message', p_message,
                               'priority', p_priority, 'tags', string_to_array(p_tags, ',')),
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 10000);
end $$;

create or replace function public.check_collector_health()
 returns text language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  local_t time := (now() at time zone 'Europe/Bucharest')::time;
  last_ok timestamptz; last_gps timestamptz; fresh int;
  cond_colector bool; cond_feed bool; cond_flota bool;
  inc record; k text; cond bool; det text; out text := '';
begin
  select max(ran_at) into last_ok from collector_runs where ok and ran_at > now() - interval '1 hour';
  select max(gps_ts) into last_gps from vehicles_latest;
  select count(*) into fresh from vehicles_latest where gps_ts > now() - interval '3 minutes';

  cond_colector := local_t between '05:00' and '23:30' and (last_ok is null or last_ok < now() - interval '5 minutes');
  cond_feed := local_t between '05:00' and '23:30' and not cond_colector and (last_gps is null or last_gps < now() - interval '5 minutes');
  cond_flota := local_t between '06:30' and '21:00' and not cond_colector and not cond_feed and fresh < 30;

  foreach k in array array['colector', 'feed', 'flota'] loop
    cond := case k when 'colector' then cond_colector when 'feed' then cond_feed else cond_flota end;
    select * into inc from collector_incidents where kind = k and ended_at is null;
    if cond and inc.id is null then
      det := case k
        when 'colector' then format('Ultima colectare reușită: %s', coalesce(to_char(last_ok at time zone 'Europe/Bucharest', 'HH24:MI'), 'de peste o oră'))
        when 'feed' then format('Ultima poziție GPS: %s', coalesce(to_char(last_gps at time zone 'Europe/Bucharest', 'HH24:MI'), 'necunoscută'))
        else format('Doar %s autobuze cu GPS proaspăt (de obicei 70–90)', fresh) end;
      -- flota: abia după 10 min la rând (o scădere scurtă e normală la schimbul de ture)
      if k = 'flota' then
        insert into collector_incidents (kind, detail, started_at) values (k, det, now());
      else
        insert into collector_incidents (kind, detail) values (k, det);
        perform notify_phone(
          case k when 'colector' then 'Transit TGM: colectarea s-a oprit' else 'Transit TGM: feed-ul operatorului tace' end,
          det || case k when 'colector' then '. Problema e la noi (cron sau funcția collect).' else '. Harta Transport Local poate fi și ea oprită.' end,
          5, 'warning,bus');
      end if;
      out := out || k || ':nou ';
    elsif cond and inc.id is not null and k = 'flota' and inc.detail not like '%[notificat]%'
          and inc.started_at < now() - interval '10 minutes' then
      update collector_incidents set detail = detail || ' [notificat]' where id = inc.id;
      perform notify_phone('Transit TGM: puține autobuze în feed', inc.detail || ' de 10 minute.', 4, 'warning,bus');
      out := out || k || ':notificat ';
    elsif not cond and inc.id is not null then
      update collector_incidents set ended_at = now() where id = inc.id;
      if k <> 'flota' or inc.detail like '%[notificat]%' then
        perform notify_phone('Transit TGM: datele vin din nou',
          format('%s – rezolvat după %s min.', case k when 'colector' then 'Colectarea' when 'feed' then 'Feed-ul operatorului' else 'Numărul de autobuze' end,
                 ceil(extract(epoch from now() - inc.started_at) / 60)),
          3, 'white_check_mark,bus');
      end if;
      out := out || k || ':rezolvat ';
    end if;
  end loop;
  return coalesce(nullif(out, ''), 'ok');
end $$;

revoke all on function public.check_collector_health() from public, anon, authenticated;
revoke all on function public.notify_phone(text, text, int, text) from public, anon, authenticated;

select cron.schedule('tgm-health', '* * * * *', 'select public.check_collector_health()');

-- ntfy.sh public refuză mesajele de pe IP-ul comun Supabase ("daily message quota reached", 8 dec) →
-- canalul principal devine un bot Telegram (gratuit, sigur). ntfy rămâne rezervă dacă Telegram nu e configurat.
-- Configurare (o singură dată, în SQL editor-ul Supabase, ca tokenul să nu treacă prin chat):
--   insert into app_settings values ('telegram_token', '<tokenul de la @BotFather>');
--   -- trimite /start botului din Telegram, apoi: select telegram_link_chat();  → răspunsul din net._http_response
--   insert into app_settings values ('telegram_chat_id', '<chat.id din răspuns>');
create or replace function public.notify_phone(p_title text, p_message text, p_priority int default 3, p_tags text default 'bus')
 returns void language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_tg_token text; v_tg_chat text; v_topic text;
begin
  select value into v_tg_token from app_settings where key = 'telegram_token';
  select value into v_tg_chat from app_settings where key = 'telegram_chat_id';
  if v_tg_token is not null and v_tg_chat is not null then
    perform net.http_post(
      url := 'https://api.telegram.org/bot' || v_tg_token || '/sendMessage',
      body := jsonb_build_object('chat_id', v_tg_chat, 'text', p_title || E'\n' || p_message,
                                 'disable_notification', p_priority < 4),
      headers := '{"content-type":"application/json"}'::jsonb,
      timeout_milliseconds := 10000);
    return;
  end if;
  select value into v_topic from app_settings where key = 'ntfy_topic';
  if v_topic is null then return; end if;
  perform net.http_post(
    url := 'https://ntfy.sh/',
    body := jsonb_build_object('topic', v_topic, 'title', p_title, 'message', p_message,
                               'priority', p_priority, 'tags', string_to_array(p_tags, ',')),
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 10000);
end $$;
revoke all on function public.notify_phone(text, text, int, text) from public, anon, authenticated;

create or replace function public.telegram_link_chat()
 returns bigint language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_token text;
begin
  select value into v_token from app_settings where key = 'telegram_token';
  if v_token is null then raise exception 'lipsește telegram_token în app_settings'; end if;
  return net.http_get(url := 'https://api.telegram.org/bot' || v_token || '/getUpdates', timeout_milliseconds := 10000);
end $$;
revoke all on function public.telegram_link_chat() from public, anon, authenticated;

-- WhatsApp (8 dec, la cererea lui David): prin CallMeBot – gratuit, doar pentru uz personal, fără cont Meta.
-- Configurare (o singură dată): adaugă în contacte numărul botului CallMeBot din https://www.callmebot.com/blog/free-api-whatsapp-messages/,
-- trimite-i pe WhatsApp „I allow callmebot to send me messages", primești un apikey; apoi în SQL Editor:
--   insert into app_settings values ('whatsapp_phone', '+40…'), ('callmebot_apikey', '…');
-- Notificările merg pe toate canalele configurate (WhatsApp și/sau Telegram); ntfy doar dacă niciunul nu e configurat.
-- Pentru alerte către utilizatori (produs public) varianta corectă e WhatsApp Business Cloud API (Meta, plătit per mesaj).
create or replace function public.notify_phone(p_title text, p_message text, p_priority int default 3, p_tags text default 'bus')
 returns void language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_tg_token text; v_tg_chat text; v_wa_phone text; v_wa_key text; v_topic text; sent bool := false;
begin
  select value into v_wa_phone from app_settings where key = 'whatsapp_phone';
  select value into v_wa_key from app_settings where key = 'callmebot_apikey';
  if v_wa_phone is not null and v_wa_key is not null then
    perform net.http_get(url := 'https://api.callmebot.com/whatsapp.php',
      -- un singur rând: CallMeBot afișează literal „%0A” pentru rândul nou trimis prin parametrii pg_net
      params := jsonb_build_object('phone', v_wa_phone, 'apikey', v_wa_key, 'text', '*' || p_title || '* – ' || p_message),
      timeout_milliseconds := 15000);
    sent := true;
  end if;

  select value into v_tg_token from app_settings where key = 'telegram_token';
  select value into v_tg_chat from app_settings where key = 'telegram_chat_id';
  if v_tg_token is not null and v_tg_chat is not null then
    perform net.http_post(
      url := 'https://api.telegram.org/bot' || v_tg_token || '/sendMessage',
      body := jsonb_build_object('chat_id', v_tg_chat, 'text', p_title || E'\n' || p_message,
                                 'disable_notification', p_priority < 4),
      headers := '{"content-type":"application/json"}'::jsonb,
      timeout_milliseconds := 10000);
    sent := true;
  end if;
  if sent then return; end if;

  select value into v_topic from app_settings where key = 'ntfy_topic';
  if v_topic is null then return; end if;
  perform net.http_post(
    url := 'https://ntfy.sh/',
    body := jsonb_build_object('topic', v_topic, 'title', p_title, 'message', p_message,
                               'priority', p_priority, 'tags', string_to_array(p_tags, ',')),
    headers := '{"content-type":"application/json"}'::jsonb,
    timeout_milliseconds := 10000);
end $$;
revoke all on function public.notify_phone(text, text, int, text) from public, anon, authenticated;
