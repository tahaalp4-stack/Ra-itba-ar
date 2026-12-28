-- ============================================================
--  RAŞİT BAŞAR RANDEVU SİSTEMİ — SÜPER YÖNETİCİ PANELİ (admin_*)
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Idempotent: birden fazla kez çalıştırılabilir.
--  Mevcut site, panel ve canlı veriler korunur.
-- ============================================================

-- ------------------------------------------------------------
-- 0) Yönetici anahtarı (config)
-- ------------------------------------------------------------
create table if not exists public.config (
  k text primary key,
  v text not null
);
alter table public.config enable row level security;

insert into public.config (k, v)
values ('admin_key', 'RB-ADMIN-2026-7K4M')
on conflict (k) do nothing;

-- ------------------------------------------------------------
-- 1) YARDIMCI FONKSİYONLAR
-- ------------------------------------------------------------
-- Yönetici anahtarı doğru mu? (exception fırlatmaz)
create or replace function public._admin_ok(p_key text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(p_key, '') <> ''
     and coalesce(p_key, '') = coalesce((select v from public.config where k = 'admin_key' limit 1), '');
$$;

-- Gizli değeri maskeler: son 4 karakter dışında hiçbir şey döndürmez
create or replace function public._mask_secret(p_val text)
returns text language sql immutable as $$
  select case
    when p_val is null or p_val = '' then ''
    else '••••' || right(p_val, 4)
  end;
$$;

-- Fiyat metnini sayıya çevirir (panel parseMoney ile aynı mantık)
create or replace function public._price_num(p_text text)
returns numeric language sql immutable as $$
  select case
    when nullif(regexp_replace(coalesce(p_text, ''), '[^0-9]', '', 'g'), '') is null then 0::numeric
    else regexp_replace(coalesce(p_text, ''), '[^0-9]', '', 'g')::numeric
  end;
$$;

-- Benzersiz owner_key üretir: RB-XXXX-0000
create or replace function public._gen_owner_key()
returns text language plpgsql security definer set search_path = public as $$
declare
  v_chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_key text;
  v_try int := 0;
begin
  loop
    v_try := v_try + 1;
    v_key := 'RB-'
      || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1)
      || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1)
      || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1)
      || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1)
      || '-'
      || lpad((floor(random() * 10000))::int::text, 4, '0');
    exit when not exists (select 1 from public.businesses where owner_key = v_key);
    if v_try > 200 then
      v_key := 'RB-' || substr(md5(random()::text || clock_timestamp()::text), 1, 8);
      exit when not exists (select 1 from public.businesses where owner_key = v_key);
    end if;
  end loop;
  return v_key;
end;
$$;

-- Slug normalizasyonu (küçük harf, boşluksuz, Türkçe karakterler sadeleşir)
create or replace function public._norm_slug(p_slug text)
returns text language sql immutable as $$
  select trim(both '-' from regexp_replace(
    lower(translate(coalesce(p_slug, ''), 'çğıöşüÇĞİÖŞÜ', 'cgiosuCGIOSU')),
    '[^a-z0-9]+', '-', 'g'
  ));
$$;

-- İşletme istatistikleri (tek işletme için)
create or replace function public._admin_biz_stats(p_biz_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'appointments_count', (select count(*) from public.appointments a where a.business_id = p_biz_id),
    'customers_count',    (select count(*) from public.customers c where c.business_id = p_biz_id),
    'expenses_count',     (select count(*) from public.expenses e where e.business_id = p_biz_id),
    'messages_count',     (select count(*) from public.wa_messages m where m.business_id = p_biz_id),
    'last_appointment',   (select max(a.date)::text from public.appointments a where a.business_id = p_biz_id),
    'month_appointments', (select count(*) from public.appointments a
                            where a.business_id = p_biz_id
                              and a.date >= date_trunc('month', current_date)::date
                              and a.date < (date_trunc('month', current_date) + interval '1 month')::date),
    'month_revenue',      (select coalesce(sum(public._price_num(a.price)), 0)
                            from public.appointments a
                            where a.business_id = p_biz_id
                              and a.status in ('confirmed', 'done')
                              and a.date >= date_trunc('month', current_date)::date
                              and a.date < (date_trunc('month', current_date) + interval '1 month')::date)
  );
$$;

-- ------------------------------------------------------------
-- 2) YÖNETİCİ RPC'LERİ
-- ------------------------------------------------------------
create or replace function public.admin_login(p_key text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if public._admin_ok(p_key) then
    return jsonb_build_object('ok', true);
  end if;
  return jsonb_build_object('ok', false, 'error', 'yetkisiz');
end;
$$;

create or replace function public.admin_overview(p_key text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v jsonb;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  select jsonb_build_object(
    'businesses',          (select count(*) from public.businesses),
    'active_businesses',   (select count(*) from public.businesses where active = true),
    'appointments',        (select count(*) from public.appointments),
    'month_appointments',  (select count(*) from public.appointments a
                             where a.date >= date_trunc('month', current_date)::date
                               and a.date < (date_trunc('month', current_date) + interval '1 month')::date),
    'messages',            (select count(*) from public.wa_messages)
  ) into v;
  return jsonb_build_object('ok', true) || v;
end;
$$;

create or replace function public.admin_businesses(p_key text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_list jsonb;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;

  select coalesce(jsonb_agg(item order by created_at desc), '[]'::jsonb) into v_list
  from (
    select b.created_at,
      jsonb_build_object(
        'id', b.id,
        'slug', b.slug,
        'name', b.name,
        'tagline', b.tagline,
        'phone', b.phone,
        'wa_phone', b.wa_phone,
        'address', b.address,
        'hours', b.hours,
        'services', b.services,
        'logo', b.logo,
        'ntfy_topic', b.ntfy_topic,
        'panel_url', b.panel_url,
        'wa_token_masked', public._mask_secret(b.wa_token),
        'wa_token_has', coalesce(b.wa_token, '') <> '',
        'wa_token_last4', case when coalesce(b.wa_token, '') = '' then '' else right(b.wa_token, 4) end,
        'wa_phone_number_id', b.wa_phone_number_id,
        'wa_verified_name', b.wa_verified_name,
        'reminder_template', b.reminder_template,
        'booking_template', b.booking_template,
        'confirm_template', b.confirm_template,
        'cancel_template', b.cancel_template,
        'reminder_minutes', b.reminder_minutes,
        'wa_enabled', coalesce(b.wa_enabled, false),
        'booking_enabled', coalesce(b.booking_enabled, true),
        'site_open', coalesce(b.site_open, true),
        'active', coalesce(b.active, true),
        'plan', coalesce(b.plan, 'standart'),
        'template_lang', b.template_lang,
        'created_at', b.created_at
      ) || public._admin_biz_stats(b.id) as item
    from public.businesses b
  ) s;

  return jsonb_build_object('ok', true, 'businesses', v_list, 'total', jsonb_array_length(v_list));
end;
$$;

create or replace function public.admin_business_get(p_key text, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  b public.businesses;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  select * into b from public.businesses where id = p_id;
  if b.id is null then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;
  return jsonb_build_object(
    'ok', true,
    'business', jsonb_build_object(
      'id', b.id,
      'slug', b.slug,
      'name', b.name,
      'tagline', b.tagline,
      'phone', b.phone,
      'wa_phone', b.wa_phone,
      'address', b.address,
      'hours', b.hours,
      'services', b.services,
      'logo', b.logo,
      'owner_key', b.owner_key,
      'ntfy_topic', b.ntfy_topic,
      'panel_url', b.panel_url,
      'wa_token', public._mask_secret(b.wa_token),
      'wa_token_masked', public._mask_secret(b.wa_token),
      'wa_token_has', coalesce(b.wa_token, '') <> '',
      'wa_token_last4', case when coalesce(b.wa_token, '') = '' then '' else right(b.wa_token, 4) end,
      'wa_phone_number_id', b.wa_phone_number_id,
      'wa_verified_name', b.wa_verified_name,
      'reminder_template', b.reminder_template,
      'booking_template', b.booking_template,
      'confirm_template', b.confirm_template,
      'cancel_template', b.cancel_template,
      'reminder_minutes', b.reminder_minutes,
      'wa_enabled', coalesce(b.wa_enabled, false),
      'booking_enabled', coalesce(b.booking_enabled, true),
      'site_open', coalesce(b.site_open, true),
      'active', coalesce(b.active, true),
      'plan', coalesce(b.plan, 'standart'),
      'template_lang', b.template_lang,
      'created_at', b.created_at
    )
  );
end;
$$;

create or replace function public.admin_create_business(p_key text, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_slug text;
  v_name text;
  v_owner text;
  v_topic text;
  v_id uuid;
  v_data jsonb := coalesce(p_data, '{}'::jsonb);
  v_hours jsonb;
  v_services jsonb;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;

  v_name := nullif(btrim(coalesce(v_data->>'name', '')), '');
  if v_name is null then
    return jsonb_build_object('ok', false, 'error', 'İşletme adı zorunlu');
  end if;

  v_slug := public._norm_slug(v_data->>'slug');
  if v_slug is null or v_slug = '' then
    return jsonb_build_object('ok', false, 'error', 'İşletme kodu zorunlu');
  end if;
  if exists (select 1 from public.businesses where slug = v_slug) then
    return jsonb_build_object('ok', false, 'error', 'Bu işletme kodu zaten kullanılıyor');
  end if;

  v_owner := nullif(btrim(coalesce(v_data->>'owner_key', '')), '');
  if v_owner is null then
    v_owner := public._gen_owner_key();
  elsif exists (select 1 from public.businesses where owner_key = v_owner) then
    return jsonb_build_object('ok', false, 'error', 'Bu şifre zaten kullanılıyor');
  end if;

  v_topic := nullif(btrim(coalesce(v_data->>'ntfy_topic', '')), '');
  if v_topic is null then
    loop
      v_topic := 'biz-' || substr(md5(random()::text || clock_timestamp()::text), 1, 8);
      exit when not exists (select 1 from public.businesses where ntfy_topic = v_topic);
    end loop;
  end if;

  if v_data ? 'hours' and jsonb_typeof(v_data->'hours') = 'object' and v_data->'hours' <> '{}'::jsonb then
    v_hours := v_data->'hours';
  else
    v_hours := '{"mon_sat":"09:00-22:30","sun":"kapalı"}'::jsonb;
  end if;

  if v_data ? 'services' and jsonb_typeof(v_data->'services') = 'array'
     and jsonb_array_length(v_data->'services') > 0 then
    v_services := v_data->'services';
  else
    v_services := '[
      {"id":"sac-kesimi","name":"Saç Kesimi","dur":30,"price":500,"icon":"scissors"},
      {"id":"sac-sakal-kesimi","name":"Saç ve Sakal Kesimi","dur":30,"price":750,"icon":"scissors"},
      {"id":"sakal-kesimi","name":"Sakal Kesimi","dur":30,"price":250,"icon":"razor"},
      {"id":"sac-boyama","name":"Saç Boyama","dur":60,"price":700,"icon":"brush"},
      {"id":"keratin","name":"Keratin Bakım ve Düzleştirme","dur":60,"price":700,"icon":"sparkle"}
    ]'::jsonb;
  end if;

  insert into public.businesses (
    slug, name, tagline, phone, wa_phone, address, hours, services, logo,
    owner_key, ntfy_topic, panel_url,
    wa_token, wa_phone_number_id, wa_verified_name,
    reminder_template, booking_template, confirm_template, cancel_template,
    reminder_minutes, wa_enabled, booking_enabled, template_lang, site_open,
    active, plan
  ) values (
    v_slug,
    v_name,
    nullif(btrim(coalesce(v_data->>'tagline', '')), ''),
    nullif(btrim(coalesce(v_data->>'phone', '')), ''),
    nullif(btrim(coalesce(v_data->>'wa_phone', '')), ''),
    nullif(btrim(coalesce(v_data->>'address', '')), ''),
    v_hours,
    v_services,
    nullif(btrim(coalesce(v_data->>'logo', '')), ''),
    v_owner,
    v_topic,
    coalesce(nullif(btrim(coalesce(v_data->>'panel_url', '')), ''),
             'https://rasitbasarhairdesigner.netlify.app/panel.html'),
    coalesce(v_data->>'wa_token', ''),
    coalesce(v_data->>'wa_phone_number_id', ''),
    coalesce(v_data->>'wa_verified_name', ''),
    coalesce(nullif(v_data->>'reminder_template', ''), 'randevu_hatirlatmaa'),
    coalesce(nullif(v_data->>'booking_template', ''), 'randevu_olusturuldu'),
    coalesce(nullif(v_data->>'confirm_template', ''), 'randevu_onaylandi'),
    coalesce(nullif(v_data->>'cancel_template', ''), 'randevu_iptal'),
    coalesce(nullif(v_data->>'reminder_minutes', '')::int, 60),
    coalesce((nullif(v_data->>'wa_enabled', ''))::boolean, false),
    coalesce((nullif(v_data->>'booking_enabled', ''))::boolean, true),
    coalesce(nullif(v_data->>'template_lang', ''), 'tr'),
    coalesce((nullif(v_data->>'site_open', ''))::boolean, true),
    coalesce((nullif(v_data->>'active', ''))::boolean, true),
    coalesce(nullif(v_data->>'plan', ''), 'standart')
  )
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id, 'slug', v_slug, 'owner_key', v_owner);
end;
$$;

create or replace function public.admin_update_business(p_key text, p_id uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_data jsonb := coalesce(p_data, '{}'::jsonb);
  v_name text;
  v_owner text;
  v_wa_token text;
  v_ntfy text;
  v_slug text;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  select * into b from public.businesses where id = p_id;
  if b.id is null then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;

  v_name := b.name;
  if v_data ? 'name' and nullif(btrim(coalesce(v_data->>'name', '')), '') is not null then
    v_name := btrim(v_data->>'name');
  end if;

  -- owner_key: yalnızca boş olmayan değerle güncellenir
  v_owner := b.owner_key;
  if v_data ? 'owner_key' and nullif(btrim(coalesce(v_data->>'owner_key', '')), '') is not null then
    v_owner := btrim(v_data->>'owner_key');
    if exists (select 1 from public.businesses where owner_key = v_owner and id <> p_id) then
      return jsonb_build_object('ok', false, 'error', 'Bu şifre zaten kullanılıyor');
    end if;
  end if;

  -- wa_token: maskeli değer veya boş değer yazılmaz; mevcut token korunur
  v_wa_token := b.wa_token;
  if v_data ? 'wa_token' then
    v_wa_token := coalesce(v_data->>'wa_token', '');
    if v_wa_token = '' or v_wa_token like '••••%' then
      v_wa_token := b.wa_token;
    end if;
  end if;

  v_ntfy := b.ntfy_topic;
  if v_data ? 'ntfy_topic' and nullif(btrim(coalesce(v_data->>'ntfy_topic', '')), '') is not null then
    v_ntfy := btrim(v_data->>'ntfy_topic');
  end if;

  -- slug değiştirilmez (linklerin kırılmaması için)
  v_slug := b.slug;

  update public.businesses set
    slug = v_slug,
    name = v_name,
    tagline = case when v_data ? 'tagline' then nullif(btrim(coalesce(v_data->>'tagline', '')), '') else b.tagline end,
    phone = case when v_data ? 'phone' then nullif(btrim(coalesce(v_data->>'phone', '')), '') else b.phone end,
    wa_phone = case when v_data ? 'wa_phone' then nullif(btrim(coalesce(v_data->>'wa_phone', '')), '') else b.wa_phone end,
    address = case when v_data ? 'address' then nullif(btrim(coalesce(v_data->>'address', '')), '') else b.address end,
    hours = case when v_data ? 'hours' and jsonb_typeof(v_data->'hours') = 'object' then v_data->'hours' else b.hours end,
    services = case when v_data ? 'services' and jsonb_typeof(v_data->'services') = 'array' then v_data->'services' else b.services end,
    plan = case when v_data ? 'plan' and nullif(btrim(coalesce(v_data->>'plan', '')), '') is not null then btrim(v_data->>'plan') else b.plan end,
    active = case when v_data ? 'active' then coalesce((v_data->>'active')::boolean, b.active) else b.active end,
    site_open = case when v_data ? 'site_open' then coalesce((v_data->>'site_open')::boolean, b.site_open) else b.site_open end,
    owner_key = v_owner,
    wa_token = v_wa_token,
    wa_phone_number_id = case when v_data ? 'wa_phone_number_id' then coalesce(v_data->>'wa_phone_number_id', '') else b.wa_phone_number_id end,
    wa_verified_name = case when v_data ? 'wa_verified_name' then coalesce(v_data->>'wa_verified_name', '') else b.wa_verified_name end,
    reminder_template = case when v_data ? 'reminder_template' and nullif(btrim(coalesce(v_data->>'reminder_template', '')), '') is not null then btrim(v_data->>'reminder_template') else b.reminder_template end,
    booking_template = case when v_data ? 'booking_template' and nullif(btrim(coalesce(v_data->>'booking_template', '')), '') is not null then btrim(v_data->>'booking_template') else b.booking_template end,
    confirm_template = case when v_data ? 'confirm_template' and nullif(btrim(coalesce(v_data->>'confirm_template', '')), '') is not null then btrim(v_data->>'confirm_template') else b.confirm_template end,
    cancel_template = case when v_data ? 'cancel_template' and nullif(btrim(coalesce(v_data->>'cancel_template', '')), '') is not null then btrim(v_data->>'cancel_template') else b.cancel_template end,
    reminder_minutes = case when v_data ? 'reminder_minutes' and nullif(v_data->>'reminder_minutes', '') is not null then (v_data->>'reminder_minutes')::int else b.reminder_minutes end,
    wa_enabled = case when v_data ? 'wa_enabled' then coalesce((v_data->>'wa_enabled')::boolean, b.wa_enabled) else b.wa_enabled end,
    booking_enabled = case when v_data ? 'booking_enabled' then coalesce((v_data->>'booking_enabled')::boolean, b.booking_enabled) else b.booking_enabled end,
    ntfy_topic = v_ntfy,
    panel_url = case when v_data ? 'panel_url' then nullif(btrim(coalesce(v_data->>'panel_url', '')), '') else b.panel_url end,
    template_lang = case when v_data ? 'template_lang' and nullif(btrim(coalesce(v_data->>'template_lang', '')), '') is not null then btrim(v_data->>'template_lang') else b.template_lang end
  where id = p_id;

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_reset_key(p_key text, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_new text;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  if not exists (select 1 from public.businesses where id = p_id) then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;
  v_new := public._gen_owner_key();
  update public.businesses set owner_key = v_new where id = p_id;
  return jsonb_build_object('ok', true, 'owner_key', v_new);
end;
$$;

create or replace function public.admin_set_active(p_key text, p_id uuid, p_active boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  if not exists (select 1 from public.businesses where id = p_id) then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;
  update public.businesses set active = coalesce(p_active, true) where id = p_id;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_delete_business(p_key text, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_appt int;
  v_cust int;
  v_exp int;
  v_msg int;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  if not exists (select 1 from public.businesses where id = p_id) then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;

  select count(*) into v_appt from public.appointments where business_id = p_id;
  select count(*) into v_cust from public.customers where business_id = p_id;
  select count(*) into v_exp from public.expenses where business_id = p_id;
  select count(*) into v_msg from public.wa_messages where business_id = p_id;

  if (v_appt + v_cust + v_exp + v_msg) > 0 then
    return jsonb_build_object('ok', false, 'error', 'Bu işletmenin kayıtları var; silmek yerine pasife alın');
  end if;

  delete from public.businesses where id = p_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------
-- 3) YETKİLER
-- ------------------------------------------------------------
revoke all on function public._admin_ok(text) from public, anon, authenticated;
revoke all on function public._gen_owner_key() from public, anon, authenticated;
revoke all on function public._admin_biz_stats(uuid) from public, anon, authenticated;

grant execute on function public.admin_login(text) to anon, authenticated;
grant execute on function public.admin_overview(text) to anon, authenticated;
grant execute on function public.admin_businesses(text) to anon, authenticated;
grant execute on function public.admin_business_get(text, uuid) to anon, authenticated;
grant execute on function public.admin_create_business(text, jsonb) to anon, authenticated;
grant execute on function public.admin_update_business(text, uuid, jsonb) to anon, authenticated;
grant execute on function public.admin_reset_key(text, uuid) to anon, authenticated;
grant execute on function public.admin_set_active(text, uuid, boolean) to anon, authenticated;
grant execute on function public.admin_delete_business(text, uuid) to anon, authenticated;

-- ------------------------------------------------------------
-- 4) SCHEMA RELOAD + KONTROL SORGULARI
-- ------------------------------------------------------------
notify pgrst, 'reload schema';
select 'YÖNETİM PANELİ KURULDU' as sonuc;
select 'admin_key' from public.config;
