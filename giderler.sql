-- ============================================================
--  DÜKKAN GİDERLERİ
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
create table if not exists public.expenses (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  expense_date date not null default current_date,
  title text not null,
  amount numeric(12,2) not null default 0,
  category text not null default 'Diğer',
  note text default ''
);
alter table public.expenses enable row level security;

create or replace function public.owner_expenses(p_key text)
returns setof public.expenses language plpgsql security definer set search_path = public as $fn$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  return query select * from public.expenses order by expense_date desc, created_at desc;
end;
$fn$;

create or replace function public.owner_add_expense(p_key text, p_date date, p_title text, p_amount numeric, p_category text, p_note text)
returns uuid language plpgsql security definer set search_path = public as $fn$
declare v_id uuid;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  insert into public.expenses (expense_date, title, amount, category, note)
  values (coalesce(p_date, current_date), coalesce(nullif(btrim(p_title),''),'Gider'), coalesce(p_amount,0), coalesce(nullif(p_category,''),'Diğer'), coalesce(p_note,''))
  returning id into v_id;
  return v_id;
end;
$fn$;

create or replace function public.owner_delete_expense(p_key text, p_id uuid)
returns boolean language plpgsql security definer set search_path = public as $fn$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  delete from public.expenses where id = p_id;
  return found;
end;
$fn$;

grant execute on function public.owner_expenses(text) to anon, authenticated;
grant execute on function public.owner_add_expense(text, date, text, numeric, text, text) to anon, authenticated;
grant execute on function public.owner_delete_expense(text, uuid) to anon, authenticated;
notify pgrst, 'reload schema';

select 'GIDERLER KURULDU' as sonuc;
