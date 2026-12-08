-- ============================================================
--  MÜŞTERİ REHBERİ (isim + telefon) — Supabase kurulumu / onarımı
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Birden fazla kez çalıştırılabilir.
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

create table if not exists public.customers (
  phone text primary key,                    -- her zaman 05XXXXXXXXX
  name  text not null,
  visits int not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.customers enable row level security;

-- 1) Randevu oluşunca müşteriyi kaydet / güncelle (aynı numara = tek kayıt)
create or replace function public.save_customer(p_name text, p_phone text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_phone text := public.norm_phone(p_phone);
  v_name  text := btrim(coalesce(p_name,''));
begin
  if length(v_phone) < 10 or length(v_name) < 2 then
    return;
  end if;

  insert into public.customers as c (phone, name, visits, updated_at)
  values (v_phone, v_name, 1, now())
  on conflict (phone) do update
    set name       = case when length(excluded.name) >= length(c.name) then excluded.name else c.name end,
        visits     = c.visits + 1,
        updated_at = now();
end;
$$;

-- 2) Panel: rehberi oku (owner_key şart)
create or replace function public.owner_customers(p_key text)
returns setof public.customers
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  return query select * from public.customers order by updated_at desc;
end;
$$;

-- 3) Sahip: müşteri kaydını sil
create or replace function public.owner_delete_customer(p_key text, p_phone text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  delete from public.customers where phone = public.norm_phone(p_phone);
  return found;
end;
$$;

grant execute on function public.norm_phone(text) to anon, authenticated;
grant execute on function public.save_customer(text, text) to anon, authenticated;
grant execute on function public.owner_customers(text) to anon, authenticated;
grant execute on function public.owner_delete_customer(text, text) to anon, authenticated;

-- 4) MEVCUT MÜKERRERLERİ BİRLEŞTİR (90..., +90..., boşluklu kayıtlar)
do $$
declare r record; v_fixed text;
begin
  for r in select * from public.customers loop
    v_fixed := public.norm_phone(r.phone);
    if v_fixed is distinct from r.phone then
      insert into public.customers (phone, name, visits, updated_at)
      values (v_fixed, r.name, r.visits, r.updated_at)
      on conflict (phone) do update
        set visits = public.customers.visits + excluded.visits,
            updated_at = greatest(public.customers.updated_at, excluded.updated_at);
      delete from public.customers where phone = r.phone;
    end if;
  end loop;
end $$;

-- 5) Geçmiş randevulardan rehberi doldur (tekrar kayıt açmadan)
insert into public.customers (phone, name, visits, updated_at)
select public.norm_phone(a.phone) as phone,
       min(a.name)  as name,
       count(*)     as visits,
       max(a.created_at) as updated_at
from public.appointments a
where length(public.norm_phone(a.phone)) = 11
group by 1
on conflict (phone) do nothing;

select 'REHBER KURULUM TAMAM' as sonuc,
       count(*) as musteri_sayisi,
       count(*) filter (where length(phone) <> 11) as hatali_numara
from public.customers;
