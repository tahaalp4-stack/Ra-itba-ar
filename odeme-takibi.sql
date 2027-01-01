-- ============================================================
--  ÖDEME / ABONELİK TAKİBİ (işletme bazlı)
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Idempotent: birden fazla kez çalıştırılabilir.
--  Mevcut site, panel ve canlı veriler korunur.
-- ============================================================

-- ------------------------------------------------------------
-- 0) YENİ KOLONLAR (public.businesses)
-- ------------------------------------------------------------
-- payment_status: tabloda sadece 'odendi' | 'bekliyor' tutulur.
-- 'gecikti' durumu next_payment_date geçmişse admin_businesses /
-- admin_business_get RPC'lerinde hesaplanarak döner (bkz. aşağıdaki
-- public._calc_payment_status).
alter table public.businesses add column if not exists payment_status text not null default 'bekliyor';
alter table public.businesses add column if not exists next_payment_date date;
alter table public.businesses add column if not exists payment_amount numeric;
alter table public.businesses add column if not exists payment_note text;
alter table public.businesses add column if not exists billing_cycle text default 'aylik';

-- ------------------------------------------------------------
-- 1) YARDIMCI FONKSİYON: ekrana yansıyan ödeme durumunu hesaplar
--    ('odendi' | 'bekliyor' | 'gecikti')
-- ------------------------------------------------------------
create or replace function public._calc_payment_status(p_status text, p_next_date date)
returns text language sql immutable as $$
  select case
    when coalesce(p_status, 'bekliyor') = 'odendi' then 'odendi'
    when p_next_date is not null and p_next_date < current_date then 'gecikti'
    else coalesce(p_status, 'bekliyor')
  end;
$$;

-- ------------------------------------------------------------
-- 2) admin_businesses / admin_business_get — ödeme alanlarını ekle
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
        'billing_cycle', coalesce(b.billing_cycle, 'aylik')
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
      'billing_cycle', coalesce(b.billing_cycle, 'aylik')
    )
  );
end;
$$;

-- ------------------------------------------------------------
-- 3) admin_overview — gecikmis_odeme sayacı
-- ------------------------------------------------------------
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
    'messages',            (select count(*) from public.wa_messages),
    'gecikmis_odeme',      (select count(*) from public.businesses b
                             where coalesce(b.active, true) = true
                               and b.next_payment_date is not null
                               and b.next_payment_date < current_date
                               and coalesce(b.payment_status, 'bekliyor') <> 'odendi')
  ) into v;
  return jsonb_build_object('ok', true) || v;
end;
$$;

-- ------------------------------------------------------------
-- 4) YENİ RPC: admin_update_payment
--    Ödeme/abonelik bilgisini günceller.
--    p_status 'odendi' olup p_next_date boş bırakılırsa ve bir
--    fatura dönemi (billing_cycle) varsa sonraki ödeme tarihi
--    otomatik +1 ay / +1 yıl ileri alınır (kolaylık; zorunlu değil,
--    p_next_date doluysa her zaman elle girilen tarih esas alınır).
-- ------------------------------------------------------------
create or replace function public.admin_update_payment(
  p_key text, p_id uuid, p_status text, p_next_date date,
  p_amount numeric, p_note text, p_cycle text default null
)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_status text;
  v_cycle text;
  v_next date;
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
    -- elle tarih girilmediyse, ödendi işaretlenince bir sonraki dönemi otomatik hesapla
    v_next := case
      when v_cycle = 'yillik'
        then (greatest(coalesce(b.next_payment_date, current_date), current_date) + interval '1 year')::date
      else (greatest(coalesce(b.next_payment_date, current_date), current_date) + interval '1 month')::date
    end;
  end if;

  -- bu RPC her kaydette tüm ödeme alanlarını birlikte gönderir (admin_update_business'taki
  -- kısmi güncelleme deseninin aksine), bu yüzden tutar ve not doğrudan atanır
  -- (boş/null gönderilirse temizlenir).
  update public.businesses set
    payment_status = v_status,
    next_payment_date = v_next,
    payment_amount = p_amount,
    payment_note = nullif(btrim(coalesce(p_note, '')), ''),
    billing_cycle = v_cycle
  where id = p_id;

  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------
-- 5) YETKİLER
-- ------------------------------------------------------------
revoke all on function public._calc_payment_status(text, date) from public, anon, authenticated;
grant execute on function public.admin_update_payment(text, uuid, text, date, numeric, text, text) to anon, authenticated;

-- ------------------------------------------------------------
-- 6) SCHEMA RELOAD + KONTROL SORGUSU
-- ------------------------------------------------------------
notify pgrst, 'reload schema';
select 'ODEME TAKIBI KURULDU' as sonuc;
select slug, payment_status, next_payment_date, billing_cycle from public.businesses limit 5;
