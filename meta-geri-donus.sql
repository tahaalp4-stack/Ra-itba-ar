-- ============================================================
--  WHATSAPP: NETGSM'DEN META CLOUD API'YE GERİ DÖNÜŞ
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Idempotent: birden fazla kez çalıştırılabilir.
--
--  Amaç: netgsm-whatsapp.sql ile değiştirilen fonksiyonları
--  tekrar Meta Cloud API'yi kullanacak hâllerine döndürür.
--  Panel (panel.html) de Meta alanlarına (Phone Number ID,
--  erişim anahtarı/token) geri alındığı için bu dosya o sürümle
--  birlikte kullanılmalıdır.
--
--  Veri kaybı olmaz: işletmelerin daha önce panelden girdiği
--  wa_phone_number_id / wa_token değerleri zaten değişmemişti,
--  sadece fonksiyonlar Netgsm'i kullanıyordu. Bu SQL fonksiyonları
--  eski (Meta) haline döndürür. Netgsm alanları (wa_netgsm_user/
--  wa_netgsm_pass) temizlenir (artık kullanılmıyor).
-- ============================================================

-- ------------------------------------------------------------
-- 1) Genel şablon gönderimi (Meta Graph API)
-- ------------------------------------------------------------
create or replace function public.wa_send_template(
  p_phone text, p_tpl text, p_params jsonb, p_business_id uuid default null
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_phone text;
  v_body jsonb;
  v_lang text;
begin
  if p_business_id is not null then
    select * into b from public.businesses where id = p_business_id;
  end if;
  if b.id is null then
    b := public._biz(null);
  end if;
  if b.id is null or coalesce(b.wa_token, '') = '' then
    return 'kapali: token yok';
  end if;
  v_lang := coalesce(nullif(b.template_lang, ''), 'tr');
  v_phone := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
  v_body := jsonb_build_object(
    'messaging_product', 'whatsapp',
    'to', v_phone,
    'type', 'template',
    'template', jsonb_build_object(
      'name', p_tpl,
      'language', jsonb_build_object('code', v_lang),
      'components', jsonb_build_array(
        jsonb_build_object('type', 'body', 'parameters', p_params)
      )
    )
  );
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || b.wa_phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization', 'Bearer ' || b.wa_token, 'Content-Type', 'application/json')
  );
  return 'gonderildi: ' || v_phone;
end;
$$;

-- ------------------------------------------------------------
-- 2) Gelen mesaj kaydı (Meta webhook'undan çağrılır)
-- ------------------------------------------------------------
create or replace function public.wa_inbound(
  p_phone text, p_name text, p_text text, p_business_id uuid default null
)
returns void language plpgsql security definer set search_path = public as $$
declare v_bid uuid;
begin
  if p_business_id is not null and exists (select 1 from public.businesses where id = p_business_id) then
    v_bid := p_business_id;
  else
    v_bid := public.default_business_id();
  end if;
  insert into public.wa_messages (business_id, phone, name, text, direction)
  values (v_bid, p_phone, coalesce(p_name, ''), coalesce(p_text, ''), 'in');
end;
$$;

-- ------------------------------------------------------------
-- 3) Zamanlı hatırlatmalar (pg_cron her 5 dakika, Meta)
-- ------------------------------------------------------------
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

-- ------------------------------------------------------------
-- 4) Kayıt / onay / iptal mesajları (Meta, imzalar korunur)
-- ------------------------------------------------------------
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

-- ------------------------------------------------------------
-- 5) Panel RPC'leri (Meta alanları: wa_phone_number_id / wa_token)
-- ------------------------------------------------------------
create or replace function public.owner_wa_reply(p_key text, p_phone text, p_text text, p_slug text default null)
returns text language plpgsql security definer set search_path = public as $$
declare b public.businesses; v_phone text; v_body jsonb;
begin
  b := public._assert_owner(p_key, p_slug);
  if coalesce(b.wa_token, '') = '' then return 'kapali'; end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
  v_body := jsonb_build_object('messaging_product', 'whatsapp', 'to', v_phone, 'type', 'text', 'text', coalesce(p_text, ''));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || b.wa_phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization', 'Bearer ' || b.wa_token, 'Content-Type', 'application/json'));
  insert into public.wa_messages (business_id, phone, name, text, direction)
  values (b.id, p_phone, '', p_text, 'out');
  return 'gonderildi';
end;
$$;

create or replace function public.owner_wa_get(p_key text, p_slug text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  return jsonb_build_object(
    'enabled', coalesce(b.wa_enabled, false),
    'phone_number_id', coalesce(b.wa_phone_number_id, ''),
    'token', coalesce(b.wa_token, ''),
    'template_name', coalesce(nullif(b.reminder_template, ''), 'randevu_hatirlatmaa'),
    'template_lang', coalesce(nullif(b.template_lang, ''), 'tr'),
    'minutes_before', coalesce(b.reminder_minutes, 60),
    'booking_template_name', coalesce(nullif(b.booking_template, ''), 'randevu_olusturuldu'),
    'booking_enabled', coalesce(b.booking_enabled, true),
    'confirm_template_name', coalesce(nullif(b.confirm_template, ''), 'randevu_onaylandi'),
    'cancel_template_name', coalesce(nullif(b.cancel_template, ''), 'randevu_iptal'),
    'verified_name', coalesce(b.wa_verified_name, '')
  );
end;
$$;

create or replace function public.owner_wa_set(p_key text, p_data jsonb, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  update public.businesses set
    wa_enabled = coalesce(
      (p_data->>'enabled')::boolean,
      (p_data->>'wa_enabled')::boolean,
      wa_enabled
    ),
    wa_phone_number_id = coalesce(
      p_data->>'phone_number_id',
      p_data->>'wa_phone_number_id',
      wa_phone_number_id
    ),
    wa_token = coalesce(p_data->>'token', p_data->>'wa_token', wa_token),
    reminder_template = coalesce(
      nullif(p_data->>'template_name', ''),
      nullif(p_data->>'reminder_template', ''),
      reminder_template
    ),
    template_lang = coalesce(nullif(p_data->>'template_lang', ''), template_lang),
    reminder_minutes = coalesce(
      (p_data->>'minutes_before')::int,
      (p_data->>'reminder_minutes')::int,
      reminder_minutes
    ),
    booking_template = coalesce(
      nullif(p_data->>'booking_template_name', ''),
      nullif(p_data->>'booking_template', ''),
      booking_template
    ),
    booking_enabled = coalesce(
      (p_data->>'booking_enabled')::boolean,
      booking_enabled
    ),
    confirm_template = coalesce(
      nullif(p_data->>'confirm_template_name', ''),
      nullif(p_data->>'confirm_template', ''),
      confirm_template
    ),
    cancel_template = coalesce(
      nullif(p_data->>'cancel_template_name', ''),
      nullif(p_data->>'cancel_template', ''),
      cancel_template
    ),
    wa_verified_name = coalesce(
      nullif(p_data->>'verified_name', ''),
      nullif(p_data->>'wa_verified_name', ''),
      wa_verified_name
    )
  where id = b.id;
  return found;
end;
$$;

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

-- ------------------------------------------------------------
-- 6) Netgsm yardımcı fonksiyonlarını temizle (artık kullanılmıyor)
-- ------------------------------------------------------------
drop function if exists public.wa_netgsm_send_template(text, text, text, text, jsonb, text);
drop function if exists public.wa_netgsm_send_text(text, text, text, text);

-- Netgsm kimlik bilgilerini temizle (artık kullanılmıyor, güvenlik için sıfırla)
update public.businesses set wa_netgsm_user = '', wa_netgsm_pass = '';

-- ------------------------------------------------------------
-- 7) Yetkiler (eski Meta düzenine uygun)
-- ------------------------------------------------------------
revoke all on function public.wa_send_template(text, text, jsonb, uuid) from public, anon, authenticated;
revoke all on function public.send_wa_reminders() from public, anon, authenticated;

grant execute on function public.wa_inbound(text, text, text, uuid) to anon, authenticated;
grant execute on function public.owner_wa_reply(text, text, text, text) to anon, authenticated;
grant execute on function public.owner_wa_get(text, text) to anon, authenticated;
grant execute on function public.owner_wa_set(text, jsonb, text) to anon, authenticated;
grant execute on function public.wa_test(text, text, text) to anon, authenticated;
grant execute on function public.send_wa_booking(text, text, text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.send_wa_booking_public(text, text, date, text, text, text, text, text) to anon, authenticated;
grant execute on function public.send_wa_confirmed(text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.send_wa_cancelled(text, text, text, text, text, text) to anon, authenticated;

notify pgrst, 'reload schema';

select 'META CLOUD API GERI DONUSU TAMAMLANDI' as sonuc;
select slug, wa_enabled,
       (coalesce(wa_token,'') <> '') as meta_token_var,
       (coalesce(wa_phone_number_id,'') <> '') as meta_pnid_var
  from public.businesses order by created_at;
