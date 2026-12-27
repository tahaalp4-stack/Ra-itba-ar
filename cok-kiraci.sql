-- ============================================================
--  RAŞİT BAŞAR RANDEVU SİSTEMİ — ÇOK KİRACILI (MULTI-TENANT) YAPI
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Idempotent: birden fazla kez çalıştırılabilir.
--  Mevcut 'rasit-basar' işletmesi ve canlı veriler korunur.
-- ============================================================

create extension if not exists pg_net;
create extension if not exists pg_cron;

-- ------------------------------------------------------------
-- 0) Gerekli mevcut tablolar / kolonlar (savunmacı eklemeler)
-- ------------------------------------------------------------
create table if not exists public.config (
  k text primary key,
  v text not null
);
alter table public.config enable row level security;

alter table public.wa_settings add column if not exists enabled boolean not null default false;
alter table public.wa_settings add column if not exists phone_number_id text default '';
alter table public.wa_settings add column if not exists token text default '';
alter table public.wa_settings add column if not exists template_name text default 'randevu_hatirlatma';
alter table public.wa_settings add column if not exists template_lang text default 'tr';
alter table public.wa_settings add column if not exists minutes_before int not null default 60;
alter table public.wa_settings add column if not exists booking_template_name text default 'randevu_olusturuldu';
alter table public.wa_settings add column if not exists booking_enabled boolean not null default true;
alter table public.wa_settings add column if not exists confirm_template_name text default 'randevu_onaylandi';
alter table public.wa_settings add column if not exists cancel_template_name text default 'randevu_iptal';
alter table public.wa_settings add column if not exists verified_name text default '';

-- SMS ayarları tablosu (mevcut değilse; varsa dokunulmaz)
create table if not exists public.sms_settings (
  id             int primary key default 1,
  enabled        boolean not null default false,
  provider       text    not null default 'netgsm',
  username       text    default '',
  password       text    default '',
  msgheader      text    default '',
  im_key         text    default '',
  im_hash        text    default '',
  sender         text    default '',
  minutes_before int     not null default 60,
  template       text    not null default 'Sayin {ad}, {tarih} saat {saat} randevunuzu hatirlatiriz.',
  constraint sms_settings_single check (id = 1)
);
alter table public.sms_settings enable row level security;
insert into public.sms_settings (id) values (1) on conflict (id) do nothing;

-- Telefon normalizasyonu (mevcut tanım varsa aynen korunur)
create or replace function public.norm_phone(t text)
returns text language sql immutable as $$
  with x as (
    select regexp_replace(coalesce(t,''), '\D', '', 'g') as v
  )
  select case
    when v like '0090%' then '0' || substr(v, 5)
    when v like '90%'   and length(v) = 12 then '0' || substr(v, 3)
    when length(v) = 10 and left(v,1) = '5' then '0' || v
    else v
  end
  from x;
$$;

create or replace function public.urlenc(t text)
returns text language sql immutable as $$
  select replace(replace(replace(replace(replace(replace(replace(
         coalesce(t,''),
         '%','%25'), ' ','%20'), '&','%26'), '+','%2B'), '#','%23'), '?','%3F'), '=','%3D');
$$;

-- ------------------------------------------------------------
-- 1) İŞLETMELER TABLOSU
-- ------------------------------------------------------------
create table if not exists public.businesses (
  id uuid primary key default gen_random_uuid(),
  slug text unique not null,
  name text,
  tagline text,
  phone text,
  wa_phone text,
  address text,
  hours jsonb,
  services jsonb,
  logo text,
  owner_key text not null,
  ntfy_topic text,
  panel_url text,
  wa_token text,
  wa_phone_number_id text,
  wa_verified_name text,
  reminder_template text default 'randevu_hatirlatmaa',
  booking_template text default 'randevu_olusturuldu',
  confirm_template text default 'randevu_onaylandi',
  cancel_template text default 'randevu_iptal',
  reminder_minutes int default 60,
  wa_enabled boolean default true,
  booking_enabled boolean default true,
  active boolean default true,
  plan text default 'standart',
  created_at timestamptz default now()
);

-- Panelin kullandığı ek alanlar (geriye dönük uyumlu)
alter table public.businesses add column if not exists template_lang text default 'tr';
alter table public.businesses add column if not exists site_open boolean not null default true;

alter table public.businesses enable row level security;

-- Mevcut 'rasit-basar' işletmesini seed et.
-- wa_settings hâlâ canlıysa token / phone_number_id / verified_name oradan kopyalanır.
insert into public.businesses as b (
  slug, name, tagline, phone, wa_phone, address, hours, services, logo,
  owner_key, ntfy_topic, panel_url,
  wa_token, wa_phone_number_id, wa_verified_name,
  reminder_template, booking_template, confirm_template, cancel_template,
  reminder_minutes, wa_enabled, booking_enabled, template_lang, site_open,
  active, plan
)
select
  'rasit-basar',
  'Raşit Başar',
  'Hair Designer',
  '0546 610 02 97',
  '905386273964',
  'Yazır, Şht. Ali Vasfi Güney Cd. 10a D:e, 42250 Selçuklu / Konya',
  '{"mon_sat":"09:00-22:30","sun":"kapalı"}'::jsonb,
  '[
    {"id":"sac-sekillendirme","name":"Saç Şekillendirme","dur":30,"price":200,"icon":"brush"},
    {"id":"sac-kesimi","name":"Saç Kesimi","dur":30,"price":500,"icon":"scissors"},
    {"id":"sac-sakal-kesimi","name":"Saç ve Sakal Kesimi","dur":30,"price":750,"icon":"scissors"},
    {"id":"sakal-kesimi","name":"Sakal Kesimi","dur":30,"price":250,"icon":"razor"},
    {"id":"sac-boyama","name":"Saç Boyama","dur":30,"price":700,"icon":"brush"},
    {"id":"keratin","name":"Keratin Bakım ve Düzleştirme","dur":30,"price":700,"icon":"sparkle"},
    {"id":"perma","name":"Perma","dur":60,"price":2000,"icon":"sparkle"},
    {"id":"rofle","name":"Röfle","dur":60,"price":2000,"icon":"brush"}
  ]'::jsonb,
  null,
  'RB-2026-6318',
  coalesce((select v from public.config where k = 'ntfy_topic'), 'rasitbasar-642518e4'),
  coalesce((select v from public.config where k = 'panel_url'), 'https://rasitbasarhairdesigner.netlify.app/panel.html'),
  coalesce(ws.token, ''),
  coalesce(ws.phone_number_id, ''),
  coalesce(ws.verified_name, ''),
  coalesce(nullif(ws.template_name, ''), 'randevu_hatirlatmaa'),
  coalesce(nullif(ws.booking_template_name, ''), 'randevu_olusturuldu'),
  coalesce(nullif(ws.confirm_template_name, ''), 'randevu_onaylandi'),
  coalesce(nullif(ws.cancel_template_name, ''), 'randevu_iptal'),
  coalesce(ws.minutes_before, 60),
  coalesce(ws.enabled, true),
  coalesce(ws.booking_enabled, true),
  coalesce(nullif(ws.template_lang, ''), 'tr'),
  coalesce((select v from public.config where k = 'site_open') = 'true', true),
  true,
  'standart'
from (select 1) as _x
left join public.wa_settings ws on ws.id = 1
on conflict (slug) do update set
  name = coalesce(b.name, excluded.name),
  tagline = coalesce(b.tagline, excluded.tagline),
  phone = coalesce(b.phone, excluded.phone),
  wa_phone = coalesce(b.wa_phone, excluded.wa_phone),
  address = coalesce(b.address, excluded.address),
  hours = coalesce(b.hours, excluded.hours),
  services = coalesce(b.services, excluded.services),
  ntfy_topic = coalesce(nullif(b.ntfy_topic, ''), excluded.ntfy_topic),
  panel_url = coalesce(nullif(b.panel_url, ''), excluded.panel_url),
  wa_token = coalesce(b.wa_token, excluded.wa_token),
  wa_phone_number_id = coalesce(b.wa_phone_number_id, excluded.wa_phone_number_id),
  wa_verified_name = coalesce(b.wa_verified_name, excluded.wa_verified_name),
  reminder_template = coalesce(b.reminder_template, excluded.reminder_template),
  booking_template = coalesce(b.booking_template, excluded.booking_template),
  confirm_template = coalesce(b.confirm_template, excluded.confirm_template),
  cancel_template = coalesce(b.cancel_template, excluded.cancel_template),
  reminder_minutes = coalesce(b.reminder_minutes, excluded.reminder_minutes),
  wa_enabled = coalesce(b.wa_enabled, excluded.wa_enabled),
  booking_enabled = coalesce(b.booking_enabled, excluded.booking_enabled),
  template_lang = coalesce(b.template_lang, excluded.template_lang);

-- ------------------------------------------------------------
-- 2) YARDIMCI FONKSİYONLAR (slug çözümleme + varsayılan işletme)
-- ------------------------------------------------------------
create or replace function public.default_business_id()
returns uuid language sql stable security definer set search_path = public as $$
  select id from public.businesses where slug = 'rasit-basar' limit 1;
$$;

create or replace function public.business_is_active(p_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.businesses where id = p_id and active = true);
$$;

create or replace function public._biz(p_slug text)
returns public.businesses language sql stable security definer set search_path = public as $$
  select b.* from public.businesses b
  where b.slug = coalesce(nullif(lower(btrim(coalesce(p_slug, ''))), ''), 'rasit-basar')
  limit 1;
$$;

create or replace function public._biz_id(p_slug text)
returns uuid language sql stable security definer set search_path = public as $$
  select id from public.businesses
  where slug = coalesce(nullif(lower(btrim(coalesce(p_slug, ''))), ''), 'rasit-basar')
  limit 1;
$$;

create or replace function public._assert_owner(p_key text, p_slug text)
returns public.businesses language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._biz(p_slug);
  if b.id is null or p_key is null or p_key <> b.owner_key then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  return b;
end;
$$;

-- ------------------------------------------------------------
-- 3) VERİ TABLOLARINA business_id + BACKFILL + INDEX
-- ------------------------------------------------------------
alter table public.appointments add column if not exists business_id uuid default public.default_business_id();
alter table public.customers    add column if not exists business_id uuid default public.default_business_id();
alter table public.expenses     add column if not exists business_id uuid default public.default_business_id();
alter table public.wa_messages  add column if not exists business_id uuid default public.default_business_id();
alter table public.wa_messages  add column if not exists read_at timestamptz;

update public.appointments set business_id = public.default_business_id() where business_id is null;
update public.customers    set business_id = public.default_business_id() where business_id is null;
update public.expenses     set business_id = public.default_business_id() where business_id is null;
update public.wa_messages  set business_id = public.default_business_id() where business_id is null;

-- customers: telefon artık işletme içinde benzersiz (business_id, phone)
do $$
declare r record;
begin
  if not exists (
    select 1
    from pg_constraint c
    join pg_class t on t.oid = c.conrelid
    join pg_namespace n on n.oid = t.relnamespace
    where n.nspname = 'public' and t.relname = 'customers'
      and c.contype = 'p'
      and pg_get_constraintdef(c.oid) like '%business_id%'
  ) then
    for r in
      select c.conname
      from pg_constraint c
      join pg_class t on t.oid = c.conrelid
      join pg_namespace n on n.oid = t.relnamespace
      where n.nspname = 'public' and t.relname = 'customers' and c.contype = 'p'
    loop
      execute format('alter table public.customers drop constraint %I', r.conname);
    end loop;
    alter table public.customers add constraint customers_pkey primary key (business_id, phone);
  end if;
end $$;

-- Yabancı anahtarlar (varsa tekrar eklenmez)
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'appointments_business_id_fkey') then
    alter table public.appointments add constraint appointments_business_id_fkey
      foreign key (business_id) references public.businesses(id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'customers_business_id_fkey') then
    alter table public.customers add constraint customers_business_id_fkey
      foreign key (business_id) references public.businesses(id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'expenses_business_id_fkey') then
    alter table public.expenses add constraint expenses_business_id_fkey
      foreign key (business_id) references public.businesses(id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'wa_messages_business_id_fkey') then
    alter table public.wa_messages add constraint wa_messages_business_id_fkey
      foreign key (business_id) references public.businesses(id);
  end if;
end $$;

create index if not exists appointments_business_idx on public.appointments (business_id);
create index if not exists appointments_business_date_idx on public.appointments (business_id, date);
create index if not exists customers_business_idx on public.customers (business_id);
create index if not exists expenses_business_idx on public.expenses (business_id);
create index if not exists expenses_business_date_idx on public.expenses (business_id, expense_date desc);
create index if not exists wa_messages_business_idx on public.wa_messages (business_id);
create index if not exists wa_messages_business_created_idx on public.wa_messages (business_id, created_at desc);
create index if not exists businesses_slug_idx on public.businesses (slug);
create index if not exists businesses_pnid_idx on public.businesses (wa_phone_number_id);

-- ------------------------------------------------------------
-- 4) ESKİ RPC İMZALARINI DROP ET (PostgREST overload karmaşasını önle)
-- ------------------------------------------------------------
drop function if exists public.save_customer(text, text);
drop function if exists public.owner_list(text);
drop function if exists public.owner_set_status(text, uuid, text);
drop function if exists public.owner_delete(text, uuid);
drop function if exists public.owner_customers(text);
drop function if exists public.owner_delete_customer(text, text);
drop function if exists public.owner_expenses(text);
drop function if exists public.owner_add_expense(text, date, text, numeric, text, text);
drop function if exists public.owner_add_expense(text, date, text, numeric, text, text, text);
drop function if exists public.owner_update_expense(text, uuid, date, text, numeric, text, text, text);
drop function if exists public.owner_delete_expense(text, uuid);
drop function if exists public.wa_inbound(text, text, text);
drop function if exists public.owner_messages(text);
drop function if exists public.owner_messages_read(text, text);
drop function if exists public.owner_wa_reply(text, text, text);
drop function if exists public.owner_wa_get(text);
drop function if exists public.owner_wa_set(text, jsonb);
drop function if exists public.wa_test(text);
drop function if exists public.wa_send_template(text, text, jsonb);
drop function if exists public.send_wa_booking(text, text, text, text, text, text, text);
drop function if exists public.send_wa_booking_public(text, text, date, text, text, text, text);
drop function if exists public.send_wa_confirmed(text, text, text, text, text);
drop function if exists public.send_wa_cancelled(text, text, text, text, text);
drop function if exists public.notify_booking(text, text, date, text, text, text);
drop function if exists public.site_status();
drop function if exists public.owner_site_set(text, boolean);
drop function if exists public.owner_sms_get(text);
drop function if exists public.owner_sms_set(text, jsonb);
drop function if exists public.sms_test(text);

-- ------------------------------------------------------------
-- 5) HERKESE AÇIK RPC'LER
-- ------------------------------------------------------------
create or replace function public.public_business(p_slug text default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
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
    'site_open', coalesce(b.site_open, true)
  )
  from public.businesses b
  where b.slug = coalesce(nullif(lower(btrim(coalesce(p_slug, ''))), ''), 'rasit-basar')
    and b.active = true
  limit 1;
$$;

create or replace function public.owner_login(p_slug text, p_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._biz(p_slug);
  if b.id is null or not coalesce(b.active, true) or p_key is null or p_key <> b.owner_key then
    return jsonb_build_object('ok', false);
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
      'site_open', coalesce(b.site_open, true)
    )
  );
end;
$$;

create or replace function public.wa_business_by_pnid(p_pnid text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'slug', b.slug, 'name', b.name)
  from public.businesses b
  where b.wa_phone_number_id = btrim(coalesce(p_pnid, ''))
    and b.active = true
  limit 1;
$$;

-- Yeni imza: işletme slug'ı ile
create or replace function public.busy_for(p_slug text, p_date date)
returns table (slot_time text, minutes int, staff text)
language sql stable security definer set search_path = public as $$
  select a.time::text, greatest(5, least(600, a.minutes)), a.staff
  from public.appointments a
  where a.business_id = public._biz_id(p_slug)
    and a.date = p_date
    and a.status <> 'cancelled';
$$;

-- Eski imza korunur (p_slug verilmezse 'rasit-basar') — plpgsql: tanım sırası önemli değil
create or replace function public.busy_for(p_date date)
returns table (slot_time text, minutes int, staff text)
language plpgsql stable security definer set search_path = public as $$
begin
  return query select * from public.busy_for(null::text, p_date);
end;
$$;

create or replace function public.site_status(p_slug text default null)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(
    (select b.site_open from public.businesses b
      where b.slug = coalesce(nullif(lower(btrim(coalesce(p_slug, ''))), ''), 'rasit-basar')
      limit 1),
    (select v from public.config where k = 'site_open') = 'true',
    true
  );
$$;

-- ------------------------------------------------------------
-- 6) MÜŞTERİ REHBERİ
-- ------------------------------------------------------------
create or replace function public.save_customer(p_name text, p_phone text, p_slug text default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_phone text := public.norm_phone(p_phone);
  v_name  text := btrim(coalesce(p_name, ''));
  v_bid   uuid := public._biz_id(p_slug);
begin
  if v_bid is null then return; end if;
  if length(v_phone) < 10 or length(v_name) < 2 then return; end if;

  insert into public.customers as c (business_id, phone, name, visits, updated_at)
  values (v_bid, v_phone, v_name, 1, now())
  on conflict (business_id, phone) do update
    set name = case when length(excluded.name) >= length(c.name) then excluded.name else c.name end,
        visits = c.visits + 1,
        updated_at = now();
end;
$$;

create or replace function public.owner_customers(p_key text, p_slug text default null)
returns setof public.customers language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  return query select c.* from public.customers c where c.business_id = b.id order by c.updated_at desc;
end;
$$;

create or replace function public.owner_delete_customer(p_key text, p_phone text, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  delete from public.customers where business_id = b.id and phone = public.norm_phone(p_phone);
  return found;
end;
$$;

-- ------------------------------------------------------------
-- 7) RANDEVULAR
-- ------------------------------------------------------------
create or replace function public.owner_list(p_key text, p_slug text default null)
returns setof public.appointments language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  return query select a.* from public.appointments a
    where a.business_id = b.id order by a.date, a.time;
end;
$$;

create or replace function public.owner_set_status(p_key text, p_id uuid, p_status text, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  update public.appointments set status = p_status
   where id = p_id and business_id = b.id;
  return found;
end;
$$;

create or replace function public.owner_delete(p_key text, p_id uuid, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  delete from public.appointments where id = p_id and business_id = b.id;
  return found;
end;
$$;

-- ------------------------------------------------------------
-- 8) GİDERLER
-- ------------------------------------------------------------
create or replace function public.owner_expenses(p_key text, p_slug text default null)
returns setof public.expenses language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  return query select e.* from public.expenses e
    where e.business_id = b.id order by e.expense_date desc, e.created_at desc;
end;
$$;

create or replace function public.owner_add_expense(
  p_key text, p_date date, p_title text, p_amount numeric,
  p_category text, p_note text, p_receipt text default null, p_slug text default null
)
returns uuid language plpgsql security definer set search_path = public as $$
declare b public.businesses; v_id uuid;
begin
  b := public._assert_owner(p_key, p_slug);
  insert into public.expenses (business_id, expense_date, title, amount, category, note, receipt)
  values (
    b.id,
    coalesce(p_date, current_date),
    coalesce(nullif(btrim(p_title), ''), 'Gider'),
    coalesce(p_amount, 0),
    coalesce(nullif(p_category, ''), 'Diğer'),
    coalesce(p_note, ''),
    coalesce(p_receipt, '')
  )
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.owner_update_expense(
  p_key text, p_id uuid, p_date date, p_title text, p_amount numeric,
  p_category text, p_note text, p_receipt text default null, p_slug text default null
)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  update public.expenses set
    expense_date = coalesce(p_date, expense_date),
    title        = coalesce(nullif(btrim(p_title), ''), title),
    amount       = coalesce(p_amount, amount),
    category     = coalesce(nullif(p_category, ''), category),
    note         = coalesce(p_note, note),
    receipt      = coalesce(p_receipt, receipt)
  where id = p_id and business_id = b.id;
  return found;
end;
$$;

create or replace function public.owner_delete_expense(p_key text, p_id uuid, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  delete from public.expenses where id = p_id and business_id = b.id;
  return found;
end;
$$;

-- ------------------------------------------------------------
-- 9) WHATSAPP ŞABLON + GELEN/GİDEN MESAJLAR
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

create or replace function public.owner_messages(p_key text, p_slug text default null)
returns setof public.wa_messages language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  return query select m.* from public.wa_messages m
    where m.business_id = b.id order by m.created_at desc limit 500;
end;
$$;

create or replace function public.owner_messages_read(p_key text, p_phone text, p_slug text default null)
returns void language plpgsql security definer set search_path = public as $$
declare b public.businesses; v_last text;
begin
  b := public._assert_owner(p_key, p_slug);
  v_last := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  update public.wa_messages
     set read_at = now()
   where business_id = b.id
     and direction = 'in' and read_at is null
     and right(regexp_replace(phone, '\D', '', 'g'), 10) = v_last;
end;
$$;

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

-- Gelen mesaj → işletmenin ntfy konusuna push
create or replace function public.on_wa_message()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_topic text;
  v_url text;
  v_msg text;
  v_who text;
begin
  if coalesce(NEW.direction, 'in') <> 'in' then return NEW; end if;
  select * into b from public.businesses where id = NEW.business_id;
  v_topic := coalesce(nullif(b.ntfy_topic, ''), (select v from public.config where k = 'ntfy_topic'));
  v_url := coalesce(nullif(b.panel_url, ''), (select v from public.config where k = 'panel_url'));
  if coalesce(v_topic, '') = '' then return NEW; end if;
  v_who := coalesce(nullif(NEW.name, ''), NEW.phone);
  v_msg := 'Kimden: ' || v_who || chr(10) || 'Telefon: ' || NEW.phone || chr(10) || left(coalesce(NEW.text, ''), 200);
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object(
      'topic', v_topic,
      'message', v_msg,
      'title', 'Yeni WhatsApp mesajı',
      'priority', 4,
      'click', coalesce(v_url, 'https://rasitbasarhairdesigner.netlify.app/panel.html')
    ),
    headers := jsonb_build_object('Content-Type', 'application/json')
  );
  return NEW;
end;
$$;

drop trigger if exists trg_wa_message on public.wa_messages;
create trigger trg_wa_message after insert on public.wa_messages
for each row execute function public.on_wa_message();

-- ------------------------------------------------------------
-- 10) WHATSAPP AYARLARI (panel RPC'leri) + TEST
-- ------------------------------------------------------------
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
        jsonb_build_object('type', 'text', 'text', to_char(now(), 'HH24:MI'))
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
-- 11) RANDEVU MESAJLARI + HATIRLATMA + BİLDİRİM
-- ------------------------------------------------------------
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
    jsonb_build_object('type', 'text', 'text', v_not)
  );

  perform public.wa_send_template(NEW.phone, v_tpl, v_params, b.id);
  update public.appointments
     set created_msg_sent_at = now(), last_msg = 'olusturuldu', last_msg_at = now()
   where id = NEW.id;
  return NEW;
end;
$$;

drop trigger if exists trg_appointment_created on public.appointments;
create trigger trg_appointment_created after insert on public.appointments
for each row execute function public.on_appointment_created();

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
            jsonb_build_object('type', 'text', 'text', to_char(v_when, 'HH24:MI'))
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
        jsonb_build_object('type', 'text', 'text', coalesce(nullif(btrim(p_note), ''), '-'))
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
    jsonb_build_object('type', 'text', 'text', coalesce(p_time, ''))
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
    jsonb_build_object('type', 'text', 'text', coalesce(p_time, ''))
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
    jsonb_build_object('type', 'text', 'text', coalesce(nullif(btrim(p_note), ''), '-'))
  );
  update public.appointments set created_msg_sent_at = now()
   where business_id = b.id and phone = p_phone and date = p_date and time = p_time;
  v_tpl := coalesce(nullif(b.booking_template, ''), nullif(b.reminder_template, ''), 'randevu_olusturuldu');
  return public.wa_send_template(p_phone, v_tpl, v_params, b.id);
end;
$$;

create or replace function public.notify_booking(
  p_name text, p_phone text, p_date date, p_time text, p_service text, p_note text,
  p_slug text default null
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_topic text;
  v_msg text;
  v_url text;
begin
  b := public._biz(p_slug);
  v_topic := coalesce(nullif(b.ntfy_topic, ''), (select v from public.config where k = 'ntfy_topic'));
  v_url := coalesce(nullif(b.panel_url, ''), (select v from public.config where k = 'panel_url'));
  if coalesce(v_topic, '') = '' then return 'kapali'; end if;
  v_msg := 'Yeni randevu talebi' || chr(10) || 'Ad Soyad: ' || p_name || chr(10) || 'Telefon: ' || p_phone || chr(10) || 'Tarih: ' || to_char(p_date, 'DD.MM.YYYY') || chr(10) || 'Saat: ' || p_time || chr(10) || 'Hizmet: ' || p_service;
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object(
      'topic', v_topic,
      'message', v_msg,
      'title', 'Yeni randevu talebi',
      'priority', 4,
      'click', coalesce(v_url, 'https://rasitbasarhairdesigner.netlify.app/panel.html')
    ),
    headers := jsonb_build_object('Content-Type', 'application/json')
  );
  return 'gonderildi';
end;
$$;

-- ------------------------------------------------------------
-- 12) SİTE AÇIK/KAPALI + SMS AYARLARI (işletme kapsamlı yetki)
-- ------------------------------------------------------------
create or replace function public.owner_site_set(p_key text, p_open boolean, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare b public.businesses;
begin
  b := public._assert_owner(p_key, p_slug);
  update public.businesses set site_open = p_open where id = b.id;
  if b.slug = 'rasit-basar' then
    insert into public.config (k, v)
    values ('site_open', case when p_open then 'true' else 'false' end)
    on conflict (k) do update set v = excluded.v;
  end if;
  return p_open;
end;
$$;

create or replace function public.owner_sms_get(p_key text, p_slug text default null)
returns public.sms_settings language plpgsql security definer set search_path = public as $$
declare s public.sms_settings;
begin
  perform public._assert_owner(p_key, p_slug);
  select * into s from public.sms_settings where id = 1;
  return s;
end;
$$;

create or replace function public.owner_sms_set(p_key text, p_data jsonb, p_slug text default null)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  perform public._assert_owner(p_key, p_slug);
  update public.sms_settings set
    enabled = coalesce((p_data->>'enabled')::boolean, enabled),
    provider = coalesce(p_data->>'provider', provider),
    username = coalesce(p_data->>'username', username),
    password = coalesce(p_data->>'password', password),
    msgheader = coalesce(p_data->>'msgheader', msgheader),
    im_key = coalesce(p_data->>'im_key', im_key),
    im_hash = coalesce(p_data->>'im_hash', im_hash),
    sender = coalesce(p_data->>'sender', sender),
    minutes_before = coalesce((p_data->>'minutes_before')::int, minutes_before),
    template = coalesce(p_data->>'template', template)
  where id = 1;
  return found;
end;
$$;

create or replace function public.sms_test(p_phone text, p_key text default null, p_slug text default null)
returns text language plpgsql security definer set search_path = public as $$
declare s public.sms_settings; v_phone text; v_msg text; v_body text;
begin
  perform public._assert_owner(p_key, p_slug);
  select * into s from public.sms_settings where id = 1;
  v_phone := regexp_replace(p_phone, '\D', '', 'g');
  if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
  v_msg := 'Test: randevu hatirlatma mesaji. Rasit Basar Hair Designer';
  if s.provider = 'netgsm' then
    v_body := 'usercode=' || public.urlenc(s.username) || '&password=' || public.urlenc(s.password) ||
              '&gsmno=' || v_phone || '&message=' || public.urlenc(v_msg) ||
              '&msgheader=' || public.urlenc(s.msgheader) || '&dil=TR';
    perform net.http_post(url := 'https://api.netgsm.com.tr/sms/send/get', body := v_body,
      headers := jsonb_build_object('Content-Type', 'application/x-www-form-urlencoded'));
    return 'Netgsm test istegi gonderildi: ' || v_phone;
  elsif s.provider = 'iletimerkezi' then
    perform net.http_post(url := 'https://api.iletimerkezi.com/v1/send-sms/json',
      body := jsonb_build_object('request', jsonb_build_object(
        'authentication', jsonb_build_object('key', s.im_key, 'hash', s.im_hash),
        'order', jsonb_build_object('sender', s.sender,
          'message', jsonb_build_object('text', v_msg,
            'receivers', jsonb_build_object('number', jsonb_build_array(v_phone))))))::text,
      headers := jsonb_build_object('Content-Type', 'application/json'));
    return 'Iletimerkezi test istegi gonderildi: ' || v_phone;
  end if;
  return 'Saglayici secili degil';
end;
$$;

-- ------------------------------------------------------------
-- 13) RLS + YETKİLER
-- ------------------------------------------------------------
alter table public.appointments enable row level security;
alter table public.customers enable row level security;
alter table public.expenses enable row level security;
alter table public.wa_messages enable row level security;
alter table public.businesses enable row level security;
alter table public.config enable row level security;
alter table public.wa_settings enable row level security;

-- Bu tablolardaki eski doğrudan politikaları temizle; yalnız gerekli anon insert kalacak.
do $$
declare r record;
begin
  for r in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('appointments', 'customers', 'expenses', 'wa_messages', 'businesses', 'config', 'wa_settings')
  loop
    execute format('drop policy if exists %I on %I.%I', r.policyname, r.schemaname, r.tablename);
  end loop;
end $$;

drop policy if exists "anon_insert_appointments" on public.appointments;
create policy "anon_insert_appointments"
  on public.appointments
  for insert
  to anon, authenticated
  with check (status = 'pending' and public.business_is_active(business_id));

-- Doğrudan tablo izinlerini daralt; yalnız siteden randevu ekleme (INSERT) açık kalsın.
revoke all on table public.businesses, public.appointments, public.customers,
  public.expenses, public.wa_messages, public.wa_settings, public.config
  from anon, authenticated;
grant insert on table public.appointments to anon, authenticated;

-- Fonksiyon yetkileri
grant execute on function public.norm_phone(text) to anon, authenticated;
grant execute on function public.business_is_active(uuid) to anon, authenticated;
grant execute on function public.public_business(text) to anon, authenticated;
grant execute on function public.owner_login(text, text) to anon, authenticated;
grant execute on function public.wa_business_by_pnid(text) to anon, authenticated;
grant execute on function public.busy_for(date) to anon, authenticated;
grant execute on function public.busy_for(text, date) to anon, authenticated;
grant execute on function public.site_status(text) to anon, authenticated;

grant execute on function public.save_customer(text, text, text) to anon, authenticated;
grant execute on function public.owner_customers(text, text) to anon, authenticated;
grant execute on function public.owner_delete_customer(text, text, text) to anon, authenticated;

grant execute on function public.owner_list(text, text) to anon, authenticated;
grant execute on function public.owner_set_status(text, uuid, text, text) to anon, authenticated;
grant execute on function public.owner_delete(text, uuid, text) to anon, authenticated;

grant execute on function public.owner_expenses(text, text) to anon, authenticated;
grant execute on function public.owner_add_expense(text, date, text, numeric, text, text, text, text) to anon, authenticated;
grant execute on function public.owner_update_expense(text, uuid, date, text, numeric, text, text, text, text) to anon, authenticated;
grant execute on function public.owner_delete_expense(text, uuid, text) to anon, authenticated;

grant execute on function public.wa_inbound(text, text, text, uuid) to anon, authenticated;
grant execute on function public.owner_messages(text, text) to anon, authenticated;
grant execute on function public.owner_messages_read(text, text, text) to anon, authenticated;
grant execute on function public.owner_wa_reply(text, text, text, text) to anon, authenticated;

grant execute on function public.owner_wa_get(text, text) to anon, authenticated;
grant execute on function public.owner_wa_set(text, jsonb, text) to anon, authenticated;
grant execute on function public.wa_test(text, text, text) to anon, authenticated;

grant execute on function public.send_wa_booking(text, text, text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.send_wa_booking_public(text, text, date, text, text, text, text, text) to anon, authenticated;
grant execute on function public.send_wa_confirmed(text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.send_wa_cancelled(text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.notify_booking(text, text, date, text, text, text, text) to anon, authenticated;
grant execute on function public.owner_site_set(text, boolean, text) to anon, authenticated;

grant execute on function public.owner_sms_get(text, text) to anon, authenticated;
grant execute on function public.owner_sms_set(text, jsonb, text) to anon, authenticated;
grant execute on function public.sms_test(text, text, text) to anon, authenticated;

-- İç yardımcılar / cron fonksiyonu dışarıdan doğrudan çağrılmasın
revoke all on function public.wa_send_template(text, text, jsonb, uuid) from public, anon, authenticated;
revoke all on function public.send_wa_reminders() from public, anon, authenticated;
revoke all on function public._biz(text) from public, anon, authenticated;
revoke all on function public._biz_id(text) from public, anon, authenticated;
revoke all on function public._assert_owner(text, text) from public, anon, authenticated;
-- default_business_id kolon varsayılanında anon INSERT tarafından çağrılabilmeli
grant execute on function public.default_business_id() to anon, authenticated;

-- Zamanlayıcı: her 5 dakikada bir tüm aktif işletmeler için hatırlatma
select cron.unschedule('randevu-wa-hatirlatma')
where exists (select 1 from cron.job where jobname = 'randevu-wa-hatirlatma');
select cron.schedule('randevu-wa-hatirlatma', '*/5 * * * *', $cr$select public.send_wa_reminders();$cr$);

-- ------------------------------------------------------------
-- 14) SCHEMA RELOAD + KONTROL SORGULARI
-- ------------------------------------------------------------
notify pgrst, 'reload schema';
select 'reload schema' as adim;
select 'ÇOK KİRACILI YAPI KURULDU' as sonuc;

select id, slug, name, phone, wa_phone, owner_key, active,
       (wa_token is not null and wa_token <> '') as wa_token_var,
       wa_phone_number_id, reminder_template, booking_template
from public.businesses
order by created_at;

select 'appointments' as tablo, business_id, count(*) as adet from public.appointments group by business_id
union all
select 'customers', business_id, count(*) from public.customers group by business_id
union all
select 'expenses', business_id, count(*) from public.expenses group by business_id
union all
select 'wa_messages', business_id, count(*) from public.wa_messages group by business_id
order by tablo, adet desc;
