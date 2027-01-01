-- ============================================================
--  OTOMATİK PASİFLEŞTİRME (ödeme gecikince işletmeyi kapat)
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Idempotent: birden fazla kez çalıştırılabilir.
--  Mevcut site, panel ve canlı veriler korunur.
--  NOT: Bu dosya canlı DB'ye otomatik uygulanmaz; SQL Editor'den
--  elle çalıştırılması gerekir.
-- ============================================================

-- ------------------------------------------------------------
-- 0) YENİ KOLONLAR (public.businesses)
-- ------------------------------------------------------------
-- auto_suspend   : işletme bazlı otomatik pasifleştirme açık/kapalı
-- auto_suspended : işletme otomatik mi pasifleştirildi (ödeme gelince
--                  otomatik geri açmak için kullanılır)
-- suspended_at   : pasifleştirilme zamanı
alter table public.businesses add column if not exists auto_suspend boolean not null default true;
alter table public.businesses add column if not exists auto_suspended boolean not null default false;
alter table public.businesses add column if not exists suspended_at timestamptz;

-- ------------------------------------------------------------
-- 1) GLOBAL AYAR (public.config)
--    payment_grace_days: ödeme tarihinden kaç gün sonra pasifleşsin.
--    Varsayılan '3'. Mevcut değer varsa EZİLMEZ.
-- ------------------------------------------------------------
create table if not exists public.config (
  k text primary key,
  v text not null
);
insert into public.config (k, v)
values ('payment_grace_days', '3')
on conflict (k) do nothing;

-- ------------------------------------------------------------
-- 2) suspend_overdue_businesses()
--    Aktif, otomatik pasifi açık, ödemesi 'odendi' olmayan ve sonraki
--    ödeme tarihi (current_date - grace_days)'ten önce kalan işletmeleri
--    pasifleştirir. Kaç işletmenin pasifleştirildiğini döndürür.
-- ------------------------------------------------------------
create or replace function public.suspend_overdue_businesses()
returns int language plpgsql security definer set search_path = public as $$
declare
  v_grace int;
  v_count int;
begin
  begin
    select coalesce(nullif(btrim(v), '')::int, 3)
      into v_grace
      from public.config where k = 'payment_grace_days' limit 1;
  exception when others then
    v_grace := 3;
  end;
  if v_grace is null or v_grace < 0 then
    v_grace := 3;
  end if;

  update public.businesses
     set active = false,
         auto_suspended = true,
         suspended_at = now()
   where coalesce(active, true) = true
     and auto_suspend = true
     and coalesce(payment_status, 'bekliyor') <> 'odendi'
     and next_payment_date is not null
     and next_payment_date < (current_date - v_grace);

  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- ------------------------------------------------------------
-- 3) admin_businesses / admin_business_get — yeni alanları ekle
-- ------------------------------------------------------------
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
        'created_at', b.created_at,
        'payment_status', public._calc_payment_status(b.payment_status, b.next_payment_date),
        'next_payment_date', b.next_payment_date,
        'payment_amount', b.payment_amount,
        'payment_note', b.payment_note,
        'billing_cycle', coalesce(b.billing_cycle, 'aylik'),
        'auto_suspend', coalesce(b.auto_suspend, true),
        'auto_suspended', coalesce(b.auto_suspended, false),
        'suspended_at', b.suspended_at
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
      'created_at', b.created_at,
      'payment_status', public._calc_payment_status(b.payment_status, b.next_payment_date),
      'next_payment_date', b.next_payment_date,
      'payment_amount', b.payment_amount,
      'payment_note', b.payment_note,
      'billing_cycle', coalesce(b.billing_cycle, 'aylik'),
      'auto_suspend', coalesce(b.auto_suspend, true),
      'auto_suspended', coalesce(b.auto_suspended, false),
      'suspended_at', b.suspended_at
    )
  );
end;
$$;

-- ------------------------------------------------------------
-- 4) admin_update_payment — p_auto_suspend desteği + otomatik geri açma
--    p_status = 'odendi' yapıldığında işletme OTOMATİK pasifleştirilmişse
--    (auto_suspended = true) tekrar aktif edilir. Elle pasifleştirilmiş
--    işletmeler (auto_suspended = false) etkilenmez.
--    p_auto_suspend null ise mevcut değer korunur.
--    (Eski 7 parametreli imza kaldırılıp 8 parametreli yeni imza kurulur.)
-- ------------------------------------------------------------
drop function if exists public.admin_update_payment(text, uuid, text, date, numeric, text, text);

create or replace function public.admin_update_payment(
  p_key text, p_id uuid, p_status text, p_next_date date,
  p_amount numeric, p_note text, p_cycle text default null,
  p_auto_suspend boolean default null
)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_status text;
  v_cycle text;
  v_next date;
  v_auto_suspend boolean;
  v_auto_suspended boolean;
  v_active boolean;
  v_suspended_at timestamptz;
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;

  select * into b from public.businesses where id = p_id;
  if b.id is null then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;

  v_status := nullif(btrim(coalesce(p_status, '')), '');
  if v_status is null then
    v_status := b.payment_status;
  end if;
  if v_status not in ('odendi', 'bekliyor') then
    return jsonb_build_object('ok', false, 'error', 'Geçersiz ödeme durumu');
  end if;

  v_cycle := nullif(btrim(coalesce(p_cycle, '')), '');
  if v_cycle is null then
    v_cycle := coalesce(b.billing_cycle, 'aylik');
  end if;
  if v_cycle not in ('aylik', 'yillik', 'tek_seferlik') then
    return jsonb_build_object('ok', false, 'error', 'Geçersiz fatura dönemi');
  end if;

  v_next := p_next_date;
  if v_next is null and v_status = 'odendi' and v_cycle <> 'tek_seferlik' then
    v_next := case
      when v_cycle = 'yillik'
        then (greatest(coalesce(b.next_payment_date, current_date), current_date) + interval '1 year')::date
      else (greatest(coalesce(b.next_payment_date, current_date), current_date) + interval '1 month')::date
    end;
  end if;

  v_auto_suspend := coalesce(p_auto_suspend, coalesce(b.auto_suspend, true));

  v_active := coalesce(b.active, true);
  v_auto_suspended := coalesce(b.auto_suspended, false);
  v_suspended_at := b.suspended_at;

  -- Ödendi işaretlenince, otomatik pasifleştirilmiş işletmeyi geri aç
  if v_status = 'odendi' and v_auto_suspended = true then
    v_active := true;
    v_auto_suspended := false;
    v_suspended_at := null;
  end if;

  update public.businesses set
    payment_status = v_status,
    next_payment_date = v_next,
    payment_amount = p_amount,
    payment_note = nullif(btrim(coalesce(p_note, '')), ''),
    billing_cycle = v_cycle,
    auto_suspend = v_auto_suspend,
    active = v_active,
    auto_suspended = v_auto_suspended,
    suspended_at = v_suspended_at
  where id = p_id;

  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------
-- 5) admin_update_business — auto_suspend alanını güncelle
-- ------------------------------------------------------------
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

  v_owner := b.owner_key;
  if v_data ? 'owner_key' and nullif(btrim(coalesce(v_data->>'owner_key', '')), '') is not null then
    v_owner := btrim(v_data->>'owner_key');
    if exists (select 1 from public.businesses where owner_key = v_owner and id <> p_id) then
      return jsonb_build_object('ok', false, 'error', 'Bu şifre zaten kullanılıyor');
    end if;
  end if;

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
    template_lang = case when v_data ? 'template_lang' and nullif(btrim(coalesce(v_data->>'template_lang', '')), '') is not null then btrim(v_data->>'template_lang') else b.template_lang end,
    auto_suspend = case when v_data ? 'auto_suspend' then coalesce((v_data->>'auto_suspend')::boolean, b.auto_suspend) else b.auto_suspend end
  where id = p_id;

  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------
-- 6) admin_set_active — elle açılınca otomatik pasif işaretini temizle
-- ------------------------------------------------------------
create or replace function public.admin_set_active(p_key text, p_id uuid, p_active boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public._admin_ok(p_key) then
    return jsonb_build_object('ok', false, 'error', 'yetkisiz');
  end if;
  if not exists (select 1 from public.businesses where id = p_id) then
    return jsonb_build_object('ok', false, 'error', 'İşletme bulunamadı');
  end if;
  update public.businesses
     set active = coalesce(p_active, true),
         auto_suspended = case when coalesce(p_active, true) = true then false else coalesce(auto_suspended, false) end,
         suspended_at = case when coalesce(p_active, true) = true then null else suspended_at end
   where id = p_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------
-- 7) pg_cron — günlük çalıştırma
--    Cron UTC çalışır: '0 3 * * *' = UTC 03:00 (Türkiye saati UTC+3 ile 06:00).
--    Günlük bir kontrol için yeterlidir; Türkiye saatiyle 03:00 civarı
--    istenirse '0 0 * * *' kullanılabilir (UTC 00:00 = TR 03:00).
-- ------------------------------------------------------------
select cron.unschedule('odeme-otomatik-pasif')
where exists (select 1 from cron.job where jobname = 'odeme-otomatik-pasif');
select cron.schedule('odeme-otomatik-pasif', '0 3 * * *', $cr$select public.suspend_overdue_businesses();$cr$);

-- ------------------------------------------------------------
-- 8) YETKİLER
-- ------------------------------------------------------------
revoke all on function public.suspend_overdue_businesses() from public, anon, authenticated;
grant execute on function public.admin_update_payment(text, uuid, text, date, numeric, text, text, boolean) to anon, authenticated;

-- ------------------------------------------------------------
-- 9) SCHEMA RELOAD + KONTROL SORGUSU
-- ------------------------------------------------------------
notify pgrst, 'reload schema';
select 'OTOMATIK PASIF KURULDU' as sonuc;
select jobname, schedule, active from cron.job where jobname = 'odeme-otomatik-pasif';
select slug, active, auto_suspend, auto_suspended, suspended_at from public.businesses limit 5;
