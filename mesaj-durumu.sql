-- ============================================================
--  SON GÖNDERİLEN WHATSAPP MESAJI ETİKETİ
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
alter table public.appointments add column if not exists last_msg text;
alter table public.appointments add column if not exists last_msg_at timestamptz;

-- 1) Randevu oluşturuldu → "olusturuldu"
create or replace function public.on_appointment_created()
returns trigger language plpgsql security definer set search_path = public as $fn$
declare
  s public.wa_settings; v_phone text; v_tarih text; v_gun text;
  v_hizmet text; v_not text; v_params jsonb; v_tpl text;
begin
  select * into s from public.wa_settings where id = 1;
  if s is null or not s.enabled or not coalesce(s.booking_enabled, true) then return new; end if;
  if not coalesce(new.sms, false) then return new; end if;
  v_phone := regexp_replace(coalesce(new.phone,''), '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  if length(v_phone) < 11 then return new; end if;

  v_gun := case extract(dow from new.date)
             when 0 then 'Pazar' when 1 then 'Pazartesi' when 2 then 'Salı'
             when 3 then 'Çarşamba' when 4 then 'Perşembe' when 5 then 'Cuma'
             else 'Cumartesi' end;
  v_tarih  := to_char(new.date, 'DD.MM.YYYY') || ' ' || v_gun;
  v_hizmet := coalesce(new.service,'') || case when coalesce(new.price,'') <> '' then ' (' || new.price || ')' else '' end;
  v_not    := coalesce(nullif(btrim(coalesce(new.note,'')), ''), '-');
  v_tpl    := coalesce(nullif(s.booking_template_name,''), s.template_name);
  v_params := jsonb_build_array(
    jsonb_build_object('type','text','text', coalesce(new.name,'')),
    jsonb_build_object('type','text','text', v_tarih),
    jsonb_build_object('type','text','text', coalesce(new.time,'')),
    jsonb_build_object('type','text','text', v_hizmet),
    jsonb_build_object('type','text','text', v_not));

  perform public.wa_send_template(new.phone, v_tpl, v_params);
  update public.appointments
     set created_msg_sent_at = now(), last_msg = 'olusturuldu', last_msg_at = now()
   where id = new.id;
  return new;
end;
$fn$;

-- 2) Hatırlatma → "hatirlatma"
create or replace function public.send_wa_reminders()
returns int language plpgsql security definer set search_path = public as $fn$
declare
  s public.wa_settings; r record; v_when timestamptz; v_phone text; v_body jsonb; v_sent int := 0;
begin
  select * into s from public.wa_settings where id = 1;
  if s is null or not s.enabled or coalesce(s.token,'') = '' then return 0; end if;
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
      headers := jsonb_build_object('Authorization','Bearer ' || s.token,'Content-Type','application/json'));
    update public.appointments
       set reminder_sent_at = now(), reminder_status = 'wa-gonderildi',
           last_msg = 'hatirlatma', last_msg_at = now()
     where id = r.id;
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$fn$;

-- 3) Onay → "onay"
create or replace function public.send_wa_confirmed(p_key text, p_name text, p_phone text, p_tarih text, p_time text)
returns text language plpgsql security definer set search_path = public as $fn$
declare s public.wa_settings; v_params jsonb; v_tpl text; v_sonuc text;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  select * into s from public.wa_settings where id = 1;
  if s is null or coalesce(s.token,'') = '' then return 'kapali: WhatsApp ayarlari eksik'; end if;
  v_tpl := coalesce(nullif(s.confirm_template_name,''), 'randevu_onaylandi');
  v_params := jsonb_build_array(
    jsonb_build_object('type','text','text', coalesce(p_name,'')),
    jsonb_build_object('type','text','text', coalesce(p_tarih,'')),
    jsonb_build_object('type','text','text', coalesce(p_time,''))
  );
  v_sonuc := public.wa_send_template(p_phone, v_tpl, v_params);
  if v_sonuc like 'gonderildi%' then
    update public.appointments set last_msg = 'onay', last_msg_at = now()
     where phone = p_phone and status = 'confirmed';
  end if;
  return v_sonuc;
end;
$fn$;

-- 4) İptal → "iptal"
create or replace function public.send_wa_cancelled(p_key text, p_name text, p_phone text, p_tarih text, p_time text)
returns text language plpgsql security definer set search_path = public as $fn$
declare s public.wa_settings; v_params jsonb; v_tpl text; v_sonuc text;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  select * into s from public.wa_settings where id = 1;
  if s is null or coalesce(s.token,'') = '' then return 'kapali: WhatsApp ayarlari eksik'; end if;
  v_tpl := coalesce(nullif(s.cancel_template_name,''), 'randevu_iptal');
  v_params := jsonb_build_array(
    jsonb_build_object('type','text','text', coalesce(p_name,'')),
    jsonb_build_object('type','text','text', coalesce(p_tarih,'')),
    jsonb_build_object('type','text','text', coalesce(p_time,''))
  );
  v_sonuc := public.wa_send_template(p_phone, v_tpl, v_params);
  if v_sonuc like 'gonderildi%' then
    update public.appointments set last_msg = 'iptal', last_msg_at = now()
     where phone = p_phone and status = 'cancelled';
  end if;
  return v_sonuc;
end;
$fn$;

-- 5) Geçmiş kayıtlar için etiketleri doldur
update public.appointments set last_msg = 'hatirlatma', last_msg_at = reminder_sent_at
 where reminder_sent_at is not null and last_msg is null;
update public.appointments set last_msg = 'olusturuldu', last_msg_at = created_msg_sent_at
 where created_msg_sent_at is not null and last_msg is null;
update public.appointments set last_msg = 'onay', last_msg_at = coalesce(created_msg_sent_at, now())
 where status = 'confirmed' and last_msg is null;
update public.appointments set last_msg = 'iptal', last_msg_at = now()
 where status = 'cancelled' and last_msg is null;

notify pgrst, 'reload schema';
select 'MESAJ DURUMU KURULDU' as sonuc;
