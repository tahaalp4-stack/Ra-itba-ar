-- ============================================================
--  MÜŞTERİ REHBERİ (isim + telefon) — Supabase kurulumu
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Birden fazla kez çalıştırılabilir.
-- ============================================================

create table if not exists public.customers (
  phone text primary key,                    -- 11 hane, normalize
  name  text not null,
  visits int not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.customers enable row level security;
-- Anon için hiçbir doğrudan izin yok: yazma/okuma yalnızca aşağıdaki
-- fonksiyonlardan (security definer) yapılır.

-- 1) Randevu oluşunca müşteriyi kaydet / güncelle (site + panel çağırır)
create or replace function public.save_customer(p_name text, p_phone text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_phone text;
  v_name  text;
begin
  v_phone := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
  if length(v_phone) = 10 and left(v_phone,1) = '5' then
    v_phone := '0' || v_phone;
  end if;
  v_name := btrim(coalesce(p_name,''));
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
  delete from public.customers where phone = p_phone;
  return found;
end;
$$;

grant execute on function public.save_customer(text, text) to anon, authenticated;
grant execute on function public.owner_customers(text) to anon, authenticated;
grant execute on function public.owner_delete_customer(text, text) to anon, authenticated;

-- 4) Geçmiş randevulardan rehberi doldur (mevcut kayıtlar kaybolmasın)
insert into public.customers (phone, name, visits, updated_at)
select regexp_replace(a.phone, '\D', '', 'g') as phone,
       min(a.name) as name,
       count(*)    as visits,
       max(a.created_at) as updated_at
from public.appointments a
where length(regexp_replace(a.phone, '\D', '', 'g')) = 11
group by 1
on conflict (phone) do nothing;

select 'REHBER KURULUM TAMAM' as sonuc, count(*) as musteri_sayisi from public.customers;
