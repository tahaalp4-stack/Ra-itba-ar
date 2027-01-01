-- ============================================================
--  MÜŞTERİ REHBERİ (isim + telefon) — Supabase kurulumu / onarımı
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Birden fazla kez çalıştırılabilir.
--
--  DÜZELTME (29.12.2026):
--  42P10 "no unique or exclusion constraint matching the ON CONFLICT
--  specification" hatası, tablo çok işletmeli şemada (business_id, phone)
--  birincil anahtarlıyken tek başına "on conflict (phone)" kullanılmasından
--  kaynaklanıyordu. Bu sürüm hem tek işletmeli hem çok işletmeli şemayı
--  otomatik algılar, mükerrerleri ON CONFLICT'e ihtiyaç duymadan birleştirir
--  ve doğru unique indeksi oluşturur.
-- ============================================================

-- 0) Telefon normalizasyonu: +90 / 0090 / boşluk / parantez → 05XXXXXXXXX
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

-- 1) Tablo yoksa oluştur (tek işletmeli varsayılan)
create table if not exists public.customers (
  phone text primary key,                    -- her zaman 05XXXXXXXXX
  name  text not null,
  visits int not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Eksik kolonlar (eski/yarım kalmış kurulumlar için)
alter table public.customers add column if not exists name text;
alter table public.customers add column if not exists visits int not null default 1;
alter table public.customers add column if not exists created_at timestamptz not null default now();
alter table public.customers add column if not exists updated_at timestamptz not null default now();

update public.customers set name = coalesce(nullif(btrim(name), ''), 'Müşteri') where name is null;
update public.customers set visits = 1 where visits is null;
update public.customers set created_at = now() where created_at is null;
update public.customers set updated_at = coalesce(updated_at, created_at, now()) where updated_at is null;

alter table public.customers enable row level security;

-- 2) Çok işletmeli şemada business_id boş kalanları doldur
do $fix$
declare
  v_bid uuid;
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'customers' and column_name = 'business_id'
  ) then
    if to_regprocedure('public.default_business_id()') is not null then
      execute 'update public.customers set business_id = public.default_business_id() where business_id is null';
    else
      select id into v_bid from public.businesses order by created_at limit 1;
      if v_bid is not null then
        execute format('update public.customers set business_id = %L where business_id is null', v_bid);
      end if;
    end if;
  end if;
end
$fix$;

-- 3) Telefonları normalize et ve mükerrerleri birleştir
--    (ON CONFLICT kullanmadan; unique kısıt henüz olmasa da çalışır)
do $merge$
declare
  v_multi boolean;
  v_rows jsonb;
  r record;
  v_fixed text;
  t record;
begin
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'customers' and column_name = 'business_id'
  ) into v_multi;

  select jsonb_agg(to_jsonb(c)) into v_rows from public.customers c;

  if v_multi then
    for r in
      select * from jsonb_to_recordset(coalesce(v_rows, '[]'::jsonb))
        as x(phone text, business_id uuid, name text, visits int, created_at timestamptz, updated_at timestamptz)
    loop
      v_fixed := public.norm_phone(r.phone);
      continue when v_fixed is not distinct from r.phone or length(v_fixed) < 10;

      select * into t from public.customers
        where business_id is not distinct from r.business_id and phone = v_fixed limit 1;

      if found then
        update public.customers
           set visits = coalesce(t.visits, 1) + coalesce(r.visits, 1),
               name = case when length(coalesce(r.name, '')) >= length(coalesce(t.name, '')) then r.name else t.name end,
               updated_at = greatest(coalesce(t.updated_at, now()), coalesce(r.updated_at, now()))
         where business_id is not distinct from r.business_id and phone = v_fixed;
        delete from public.customers
         where business_id is not distinct from r.business_id and phone = r.phone;
      else
        update public.customers set phone = v_fixed
         where business_id is not distinct from r.business_id and phone = r.phone;
      end if;
    end loop;
  else
    for r in
      select * from jsonb_to_recordset(coalesce(v_rows, '[]'::jsonb))
        as x(phone text, name text, visits int, created_at timestamptz, updated_at timestamptz)
    loop
      v_fixed := public.norm_phone(r.phone);
      continue when v_fixed is not distinct from r.phone or length(v_fixed) < 10;

      select * into t from public.customers where phone = v_fixed limit 1;

      if found then
        update public.customers
           set visits = coalesce(t.visits, 1) + coalesce(r.visits, 1),
               name = case when length(coalesce(r.name, '')) >= length(coalesce(t.name, '')) then r.name else t.name end,
               updated_at = greatest(coalesce(t.updated_at, now()), coalesce(r.updated_at, now()))
         where phone = v_fixed;
        delete from public.customers where phone = r.phone;
      else
        update public.customers set phone = v_fixed where phone = r.phone;
      end if;
    end loop;
  end if;
end
$merge$;

-- 4) ON CONFLICT'in eşleşeceği unique indeksi garanti et
--    (çok işletmeli: business_id + phone, tek işletmeli: phone)
do $idx$
declare
  v_multi boolean;
begin
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'customers' and column_name = 'business_id'
  ) into v_multi;

  if v_multi then
    execute 'create unique index if not exists customers_business_phone_uidx on public.customers (business_id, phone)';
  else
    execute 'create unique index if not exists customers_phone_uidx on public.customers (phone)';
  end if;
end
$idx$;

-- 5) Fonksiyonlar: şemaya uygun imzalar
--    (eski 2 argümanlı kopyalar PostgREST'te "ambiguous function" hatası
--     yaratmasın diye çok işletmeli şemada temizlenir)
do $fn$
declare
  v_multi boolean;
begin
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'customers' and column_name = 'business_id'
  ) into v_multi;

  if v_multi then
    execute 'drop function if exists public.save_customer(text, text)';
    execute 'drop function if exists public.owner_customers(text)';
    execute 'drop function if exists public.owner_delete_customer(text, text)';

    execute $f1$
      create or replace function public.save_customer(p_name text, p_phone text, p_slug text default null)
      returns void language plpgsql security definer set search_path = public as $b$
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
          set name       = case when length(excluded.name) >= length(c.name) then excluded.name else c.name end,
              visits     = c.visits + 1,
              updated_at = now();
      end;
      $b$;
    $f1$;

    execute $f2$
      create or replace function public.owner_customers(p_key text, p_slug text default null)
      returns setof public.customers language plpgsql security definer set search_path = public as $b$
      declare b public.businesses;
      begin
        b := public._assert_owner(p_key, p_slug);
        return query select c.* from public.customers c where c.business_id = b.id order by c.updated_at desc;
      end;
      $b$;
    $f2$;

    execute $f3$
      create or replace function public.owner_delete_customer(p_key text, p_phone text, p_slug text default null)
      returns boolean language plpgsql security definer set search_path = public as $b$
      declare b public.businesses;
      begin
        b := public._assert_owner(p_key, p_slug);
        delete from public.customers where business_id = b.id and phone = public.norm_phone(p_phone);
        return found;
      end;
      $b$;
    $f3$;

    execute 'grant execute on function public.save_customer(text, text, text) to anon, authenticated';
    execute 'grant execute on function public.owner_customers(text, text) to anon, authenticated';
    execute 'grant execute on function public.owner_delete_customer(text, text, text) to anon, authenticated';
  else
    execute $f1$
      create or replace function public.save_customer(p_name text, p_phone text)
      returns void language plpgsql security definer set search_path = public as $b$
      declare
        v_phone text := public.norm_phone(p_phone);
        v_name  text := btrim(coalesce(p_name, ''));
      begin
        if length(v_phone) < 10 or length(v_name) < 2 then return; end if;

        insert into public.customers as c (phone, name, visits, updated_at)
        values (v_phone, v_name, 1, now())
        on conflict (phone) do update
          set name       = case when length(excluded.name) >= length(c.name) then excluded.name else c.name end,
              visits     = c.visits + 1,
              updated_at = now();
      end;
      $b$;
    $f1$;

    execute $f2$
      create or replace function public.owner_customers(p_key text)
      returns setof public.customers language plpgsql security definer set search_path = public as $b$
      begin
        if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
          raise exception 'yetkisiz' using errcode = '28000';
        end if;
        return query select * from public.customers order by updated_at desc;
      end;
      $b$;
    $f2$;

    execute $f3$
      create or replace function public.owner_delete_customer(p_key text, p_phone text)
      returns boolean language plpgsql security definer set search_path = public as $b$
      begin
        if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
          raise exception 'yetkisiz' using errcode = '28000';
        end if;
        delete from public.customers where phone = public.norm_phone(p_phone);
        return found;
      end;
      $b$;
    $f3$;

    execute 'grant execute on function public.save_customer(text, text) to anon, authenticated';
    execute 'grant execute on function public.owner_customers(text) to anon, authenticated';
    execute 'grant execute on function public.owner_delete_customer(text, text) to anon, authenticated';
  end if;
end
$fn$;

grant execute on function public.norm_phone(text) to anon, authenticated;

-- 6) Geçmiş randevulardan rehberi doldur (tekrar kayıt açmadan)
do $fill$
declare
  v_multi boolean;
begin
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'customers' and column_name = 'business_id'
  ) into v_multi;

  if v_multi then
    if to_regprocedure('public.default_business_id()') is not null then
      execute 'update public.appointments set business_id = public.default_business_id() where business_id is null';
    end if;

    execute $q$
      insert into public.customers (business_id, phone, name, visits, updated_at)
      select a.business_id,
             public.norm_phone(a.phone) as phone,
             min(a.name)               as name,
             count(*)                  as visits,
             max(a.created_at)         as updated_at
      from public.appointments a
      where a.business_id is not null
        and length(public.norm_phone(a.phone)) = 11
      group by a.business_id, public.norm_phone(a.phone)
      on conflict (business_id, phone) do nothing
    $q$;
  else
    execute $q$
      insert into public.customers (phone, name, visits, updated_at)
      select public.norm_phone(a.phone) as phone,
             min(a.name)               as name,
             count(*)                  as visits,
             max(a.created_at)         as updated_at
      from public.appointments a
      where length(public.norm_phone(a.phone)) = 11
      group by public.norm_phone(a.phone)
      on conflict (phone) do nothing
    $q$;
  end if;
end
$fill$;

select 'REHBER KURULUM TAMAM' as sonuc,
       count(*) as musteri_sayisi,
       count(*) filter (where length(phone) <> 11) as hatali_numara
from public.customers;
