-- ============================================================
--  ŞABLONLARA İŞLETME ADI EKLEME (çok kiracılı)
--  Supabase → SQL Editor → New query → yapıştır → Run
--  ÖNEMLİ: ÖNCE Meta'da 4 şablonu güncelle (aşağıdaki metinler),
--  onay geldikten SONRA bu SQL'i çalıştır.
-- ============================================================

create or replace function public.wa_test(p_phone text, p_key text default null, p_slug text default null)
returns text language plpgsql security definer set search_path = public as $$
declare b public.businesses; v_phone text; v_body jsonb; v_tpl text; v_lang text;
begin
  b := public._assert_owner(p_key, p_slug);
  if coalesce(b.wa_token, '') = '' then return 'Once token girin'; end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
  v_tpl := coalesce(nullif(b.reminder_template, ''), 'randevu_hatirlatmaa');
  v_lang := coalesce(nullif(b.template_lang, ''), 'tr');
  v_body := jsonb_build_object(
    'messaging_product', 'whatsapp', 'to', v_phone, 'type', 'template',
    'template', jsonb_build_object(
      'name', v_tpl,
      'language', jsonb_build_object('code', v_lang),
      'components', jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', 'Test'),
        jsonb_build_object('type', 'text', 'text', to_char(now(), 'DD.MM.YYYY')),
        jsonb_build_object('type', 'text', 'text', to_char(now(), 'HH24:MI')),
        jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
      )))));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || b.wa_phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization', 'Bearer ' || b.wa_token, 'Content-Type', 'application/json')
  );
  return 'Test istegi gonderildi: ' || v_phone;
end;
$$;

create or replace function public.on_appointment_created()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_phone text;
  v_tarih text;
  v_gun text;
  v_hizmet text;
  v_not text;
  v_params jsonb;
  v_tpl text;
begin
  select * into b from public.businesses where id = NEW.business_id;
  if b.id is null then
    b := public._biz(null);
  end if;
  if b.id is null or not coalesce(b.wa_enabled, false) or not coalesce(b.booking_enabled, true) then
    return NEW;
  end if;
  if not coalesce(NEW.sms, false) then return NEW; end if;

  v_phone := regexp_replace(coalesce(NEW.phone, ''), '\D', '', 'g');
  if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
  if length(v_phone) < 11 then return NEW; end if;

  v_gun := case extract(dow from NEW.date)
             when 0 then 'Pazar' when 1 then 'Pazartesi' when 2 then 'Salı'
             when 3 then 'Çarşamba' when 4 then 'Perşembe' when 5 then 'Cuma'
             else 'Cumartesi' end;
  v_tarih  := to_char(NEW.date, 'DD.MM.YYYY') || ' ' || v_gun;
  v_hizmet := coalesce(NEW.service, '') || case when coalesce(NEW.price, '') <> '' then ' (' || NEW.price || ')' else '' end;
  v_not    := coalesce(nullif(btrim(coalesce(NEW.note, '')), ''), '-');
  v_tpl    := coalesce(nullif(b.booking_template, ''), nullif(b.reminder_template, ''), 'randevu_olusturuldu');
  v_params := jsonb_build_array(
    jsonb_build_object('type', 'text', 'text', coalesce(NEW.name, '')),
    jsonb_build_object('type', 'text', 'text', v_tarih),
    jsonb_build_object('type', 'text', 'text', coalesce(NEW.time, '')),
    jsonb_build_object('type', 'text', 'text', v_hizmet),
    jsonb_build_object('type', 'text', 'text', v_not),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.address, ''), '-')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.phone, ''), '-')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
  );

  perform public.wa_send_template(NEW.phone, v_tpl, v_params, b.id);
  update public.appointments
     set created_msg_sent_at = now(), last_msg = 'olusturuldu', last_msg_at = now()
   where id = NEW.id;
  return NEW;
end;
$$;

create or replace function public.send_wa_reminders()
returns int language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  r record;
  v_when timestamptz;
  v_phone text;
  v_body jsonb;
  v_sent int := 0;
  v_lang text;
begin
  for b in
    select * from public.businesses
    where coalesce(active, true) = true
      and coalesce(wa_enabled, false) = true
      and coalesce(wa_token, '') <> ''
      and coalesce(wa_phone_number_id, '') <> ''
  loop
    v_lang := coalesce(nullif(b.template_lang, ''), 'tr');
    for r in
      select a.* from public.appointments a
      where a.business_id = b.id
        and a.reminder_sent_at is null
        and a.status in ('pending', 'confirmed')
        and a.date is not null and a.time <> ''
        and ((a.date::text || ' ' || a.time)::timestamp at time zone 'Europe/Istanbul')
              between now() + make_interval(mins => coalesce(b.reminder_minutes, 60) - 6)
                  and now() + make_interval(mins => coalesce(b.reminder_minutes, 60) + 6)
      order by a.date, a.time limit 50
    loop
      v_when := ((r.date::text || ' ' || r.time)::timestamp at time zone 'Europe/Istanbul');
      v_phone := regexp_replace(coalesce(r.phone, ''), '\D', '', 'g');
      if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
      v_body := jsonb_build_object(
        'messaging_product', 'whatsapp', 'to', v_phone, 'type', 'template',
        'template', jsonb_build_object(
          'name', coalesce(nullif(b.reminder_template, ''), 'randevu_hatirlatmaa'),
          'language', jsonb_build_object('code', v_lang),
          'components', jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
            jsonb_build_object('type', 'text', 'text', coalesce(r.name, '')),
            jsonb_build_object('type', 'text', 'text', to_char(v_when, 'DD.MM.YYYY')),
            jsonb_build_object('type', 'text', 'text', to_char(v_when, 'HH24:MI')),
            jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
          )))));
      perform net.http_post(
        url := 'https://graph.facebook.com/v21.0/' || b.wa_phone_number_id || '/messages',
        body := v_body,
        headers := jsonb_build_object('Authorization', 'Bearer ' || b.wa_token, 'Content-Type', 'application/json'));
      update public.appointments
         set reminder_sent_at = now(), reminder_status = 'wa-gonderildi',
             last_msg = 'hatirlatma', last_msg_at = now()
       where id = r.id;
      v_sent := v_sent + 1;
    end loop;
  end loop;
  return v_sent;
end;
$$;

create or replace function public.send_wa_booking(
  p_key text, p_name text, p_phone text, p_tarih text, p_time text,
  p_service text, p_note text, p_slug text default null
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_phone text;
  v_tpl text;
  v_body jsonb;
  v_lang text;
begin
  b := public._assert_owner(p_key, p_slug);
  if not coalesce(b.wa_enabled, false) or coalesce(b.wa_token, '') = '' then
    return 'kapali: WhatsApp ayarlari eksik';
  end if;
  if not coalesce(b.booking_enabled, true) then
    return 'kapali: kayit mesaji kapali';
  end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
  if length(v_phone) < 11 then return 'hata: telefon gecersiz'; end if;
  v_tpl := coalesce(nullif(b.booking_template, ''), nullif(b.reminder_template, ''), 'randevu_olusturuldu');
  v_lang := coalesce(nullif(b.template_lang, ''), 'tr');
  v_body := jsonb_build_object(
    'messaging_product', 'whatsapp', 'to', v_phone, 'type', 'template',
    'template', jsonb_build_object(
      'name', v_tpl,
      'language', jsonb_build_object('code', v_lang),
      'components', jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', coalesce(p_name, '')),
        jsonb_build_object('type', 'text', 'text', coalesce(p_tarih, '')),
        jsonb_build_object('type', 'text', 'text', coalesce(p_time, '')),
        jsonb_build_object('type', 'text', 'text', coalesce(p_service, '')),
        jsonb_build_object('type', 'text', 'text', coalesce(nullif(btrim(p_note), ''), '-')),
        jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.address, ''), '-')),
        jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.phone, ''), '-')),
        jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
      )))));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || b.wa_phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization', 'Bearer ' || b.wa_token, 'Content-Type', 'application/json')
  );
  return 'gonderildi: ' || v_phone || ' (sablon: ' || v_tpl || ')';
end;
$$;

create or replace function public.send_wa_confirmed(
  p_key text, p_name text, p_phone text, p_tarih text, p_time text, p_slug text default null
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_params jsonb;
  v_tpl text;
  v_sonuc text;
begin
  b := public._assert_owner(p_key, p_slug);
  if coalesce(b.wa_token, '') = '' then return 'kapali: WhatsApp ayarlari eksik'; end if;
  v_tpl := coalesce(nullif(b.confirm_template, ''), 'randevu_onaylandi');
  v_params := jsonb_build_array(
    jsonb_build_object('type', 'text', 'text', coalesce(p_name, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_tarih, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_time, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
  );
  v_sonuc := public.wa_send_template(p_phone, v_tpl, v_params, b.id);
  if v_sonuc like 'gonderildi%' then
    update public.appointments set last_msg = 'onay', last_msg_at = now()
     where business_id = b.id and phone = p_phone and status = 'confirmed';
  end if;
  return v_sonuc;
end;
$$;

create or replace function public.send_wa_cancelled(
  p_key text, p_name text, p_phone text, p_tarih text, p_time text, p_slug text default null
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_params jsonb;
  v_tpl text;
  v_sonuc text;
begin
  b := public._assert_owner(p_key, p_slug);
  if coalesce(b.wa_token, '') = '' then return 'kapali: WhatsApp ayarlari eksik'; end if;
  v_tpl := coalesce(nullif(b.cancel_template, ''), 'randevu_iptal');
  v_params := jsonb_build_array(
    jsonb_build_object('type', 'text', 'text', coalesce(p_name, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_tarih, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_time, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.phone, ''), '-')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
  );
  v_sonuc := public.wa_send_template(p_phone, v_tpl, v_params, b.id);
  if v_sonuc like 'gonderildi%' then
    update public.appointments set last_msg = 'iptal', last_msg_at = now()
     where business_id = b.id and phone = p_phone and status = 'cancelled';
  end if;
  return v_sonuc;
end;
$$;

create or replace function public.send_wa_booking_public(
  p_name text, p_phone text, p_date date, p_tarih text, p_time text,
  p_service text, p_note text, p_slug text default null
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_izin boolean;
  v_params jsonb;
  v_tpl text;
begin
  b := public._biz(p_slug);
  if b.id is null or not coalesce(b.active, true)
     or not coalesce(b.wa_enabled, false)
     or not coalesce(b.booking_enabled, true)
     or coalesce(b.wa_token, '') = '' then
    return 'kapali';
  end if;
  select a.sms into v_izin from public.appointments a
   where a.business_id = b.id and a.phone = p_phone and a.date = p_date and a.time = p_time
   limit 1;
  if v_izin is null then return 'hata: kayit yok'; end if;
  if not v_izin then return 'kapali: izin yok'; end if;
  if exists (
    select 1 from public.appointments a
     where a.business_id = b.id and a.phone = p_phone and a.date = p_date and a.time = p_time
       and a.created_msg_sent_at is not null
  ) then
    return 'zaten gonderildi';
  end if;
  v_params := jsonb_build_array(
    jsonb_build_object('type', 'text', 'text', coalesce(p_name, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_tarih, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_time, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(p_service, '')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(btrim(p_note), ''), '-')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.address, ''), '-')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.phone, ''), '-')),
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(b.name, ''), 'RandevumPro'))
  );
  update public.appointments set created_msg_sent_at = now()
   where business_id = b.id and phone = p_phone and date = p_date and time = p_time;
  v_tpl := coalesce(nullif(b.booking_template, ''), nullif(b.reminder_template, ''), 'randevu_olusturuldu');
  return public.wa_send_template(p_phone, v_tpl, v_params, b.id);
end;
$$;

notify pgrst, 'reload schema';
select 'ŞABLONLARA İŞLETME ADI EKLENDİ' as sonuc;
