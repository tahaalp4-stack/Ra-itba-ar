-- ============================================================
--  OTOMATİK WHATSAPP (sade sürüm, $fn$ blokları)
-- ============================================================

-- ---- 1) TABLO VE AYARLAR ----
create extension if not exists pg_cron;
create extension if not exists pg_net;

alter table public.appointments add column if not exists reminder_sent_at timestamptz;
alter table public.appointments add column if not exists reminder_status text;
alter table public.appointments add column if not exists created_msg_sent_at timestamptz;

create table if not exists public.wa_settings (
  id int primary key default 1,
  enabled boolean not null default false,
  phone_number_id text default '',
  token text default '',
  template_name text default 'randevu_hatirlatma',
  template_lang text default 'tr',
  minutes_before int not null default 60,
  booking_template_name text default 'randevu_olusturuldu',
  booking_enabled boolean not null default true,
  constraint wa_settings_single check (id = 1)
);
alter table public.wa_settings enable row level security;
insert into public.wa_settings (id) values (1) on conflict (id) do nothing;

select '1) TABLO TAMAM' as sonuc;

-- ---- 2) HATIRLATMA GÖNDERİMİ ----
create or replace function public.send_wa_reminders()
returns int language plpgsql security definer set search_path = public as $fn$
declare
  s public.wa_settings;
  r record;
  v_when timestamptz;
  v_phone text;
  v_body jsonb;
  v_sent int := 0;
begin
  select * into s from public.wa_settings where id = 1;
  if s is null or not s.enabled or coalesce(s.token,'') = '' then
    return 0;
  end if;
  for r in
    select a.* from public.appointments a
    where a.reminder_sent_at is null
      and a.status in ('pending','confirmed')
      and a.date is not null and a.time <> ''
      and ((a.date::text || ' ' || a.time)::timestamp at time zone 'Europe/Istanbul')
            between now() + make_interval(mins => s.minutes_before - 6)
                and now() + make_interval(mins => s.minutes_before + 6)
    order by a.date, a.time limit 50
  loop
    v_when := ((r.date::text || ' ' || r.time)::timestamp at time zone 'Europe/Istanbul');
    v_phone := regexp_replace(coalesce(r.phone,''), '\D', '', 'g');
    if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
    v_body := jsonb_build_object(
      'messaging_product','whatsapp','to',v_phone,'type','template',
      'template', jsonb_build_object(
        'name', s.template_name,
        'language', jsonb_build_object('code', s.template_lang),
        'components', jsonb_build_array(jsonb_build_object('type','body','parameters', jsonb_build_array(
          jsonb_build_object('type','text','text', coalesce(r.name,'')),
          jsonb_build_object('type','text','text', to_char(v_when,'DD.MM.YYYY')),
          jsonb_build_object('type','text','text', to_char(v_when,'HH24:MI'))
        )))));
    perform net.http_post(
      url := 'https://graph.facebook.com/v21.0/' || s.phone_number_id || '/messages',
      body := v_body,
      headers := jsonb_build_object('Authorization','Bearer ' || s.token,'Content-Type','application/json')
    );
    update public.appointments set reminder_sent_at = now(), reminder_status = 'wa-gonderildi' where id = r.id;
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$fn$;

select '2) HATIRLATMA FONKSIYONU TAMAM' as sonuc;

-- ---- 3) AYAR OKUMA / YAZMA + TEST ----
create or replace function public.owner_wa_get(p_key text)
returns public.wa_settings language plpgsql security definer set search_path = public as $fn$
declare s public.wa_settings;
begin
  if p_key is null or p_key <> (select v from public.config where k='owner_key') then
    raise exception 'yetkisiz' using errcode='28000';
  end if;
  select * into s from public.wa_settings where id = 1;
  return s;
end;
$fn$;

create or replace function public.owner_wa_set(p_key text, p_data jsonb)
returns boolean language plpgsql security definer set search_path = public as $fn$
begin
  if p_key is null or p_key <> (select v from public.config where k='owner_key') then
    raise exception 'yetkisiz' using errcode='28000';
  end if;
  update public.wa_settings set
    enabled = coalesce((p_data->>'enabled')::boolean, enabled),
    phone_number_id = coalesce(p_data->>'phone_number_id', phone_number_id),
    token = coalesce(p_data->>'token', token),
    template_name = coalesce(p_data->>'template_name', template_name),
    template_lang = coalesce(p_data->>'template_lang', template_lang),
    minutes_before = coalesce((p_data->>'minutes_before')::int, minutes_before),
    booking_template_name = coalesce(p_data->>'booking_template_name', booking_template_name),
    booking_enabled = coalesce((p_data->>'booking_enabled')::boolean, booking_enabled)
  where id = 1;
  return found;
end;
$fn$;

create or replace function public.wa_test(p_phone text)
returns text language plpgsql security definer set search_path = public as $fn$
declare s public.wa_settings; v_phone text; v_body jsonb;
begin
  select * into s from public.wa_settings where id = 1;
  if coalesce(s.token,'') = '' then return 'Once token girin'; end if;
  v_phone := regexp_replace(p_phone, '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  v_body := jsonb_build_object(
    'messaging_product','whatsapp','to',v_phone,'type','template',
    'template', jsonb_build_object(
      'name', s.template_name,
      'language', jsonb_build_object('code', s.template_lang),
      'components', jsonb_build_array(jsonb_build_object('type','body','parameters', jsonb_build_array(
        jsonb_build_object('type','text','text','Test'),
        jsonb_build_object('type','text','text', to_char(now(),'DD.MM.YYYY')),
        jsonb_build_object('type','text','text', to_char(now(),'HH24:MI'))
      )))));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || s.phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization','Bearer ' || s.token,'Content-Type','application/json')
  );
  return 'Test istegi gonderildi: ' || v_phone;
end;
$fn$;

grant execute on function public.owner_wa_get(text) to anon, authenticated;
grant execute on function public.owner_wa_set(text, jsonb) to anon, authenticated;
grant execute on function public.wa_test(text) to anon, authenticated;

select '3) AYAR VE TEST FONKSIYONLARI TAMAM' as sonuc;

-- ---- 4) KAYIT MESAJI + ZAMANLAYICI ----
drop function if exists public.send_wa_booking(text, text, text, date, text);
drop function if exists public.send_wa_booking(text, text, text, date, text, text, text);

create or replace function public.send_wa_booking(p_key text, p_name text, p_phone text, p_tarih text, p_time text, p_service text, p_note text)
returns text language plpgsql security definer set search_path = public as $fn$
declare
  s public.wa_settings;
  v_phone text;
  v_tpl text;
  v_body jsonb;
begin
  if p_key is null or p_key <> (select v from public.config where k='owner_key') then
    raise exception 'yetkisiz' using errcode='28000';
  end if;
  select * into s from public.wa_settings where id = 1;
  if s is null or not s.enabled or coalesce(s.token,'') = '' then
    return 'kapali: WhatsApp ayarlari eksik';
  end if;
  if not coalesce(s.booking_enabled, true) then
    return 'kapali: kayit mesaji kapali';
  end if;
  v_phone := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  if length(v_phone) < 11 then return 'hata: telefon gecersiz'; end if;
  v_tpl := coalesce(nullif(s.booking_template_name,''), s.template_name);
  v_body := jsonb_build_object(
    'messaging_product','whatsapp','to',v_phone,'type','template',
    'template', jsonb_build_object(
      'name', v_tpl,
      'language', jsonb_build_object('code', s.template_lang),
      'components', jsonb_build_array(jsonb_build_object('type','body','parameters', jsonb_build_array(
        jsonb_build_object('type','text','text', coalesce(p_name,'')),
        jsonb_build_object('type','text','text', coalesce(p_tarih,'')),
        jsonb_build_object('type','text','text', coalesce(p_time,'')),
        jsonb_build_object('type','text','text', coalesce(p_service,'')),
        jsonb_build_object('type','text','text', coalesce(nullif(btrim(p_note),''), '-'))
      )))));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || s.phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization','Bearer ' || s.token,'Content-Type','application/json')
  );
  return 'gonderildi: ' || v_phone || ' (sablon: ' || v_tpl || ')';
end;
$fn$;

grant execute on function public.send_wa_booking(text, text, text, text, text, text, text) to anon, authenticated;

select cron.unschedule('randevu-wa-hatirlatma')
where exists (select 1 from cron.job where jobname = 'randevu-wa-hatirlatma');

select cron.schedule('randevu-wa-hatirlatma', '*/5 * * * *', $cr$select public.send_wa_reminders();$cr$);

select '4) KURULUM TAMAM' as sonuc,
       (select count(*) from cron.job where jobname='randevu-wa-hatirlatma') as zamanlayici;
